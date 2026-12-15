// Command argosd is Argos's server-side daemon: an MCP server that lets Claude
// Duet turn Claude Code remote control on and off per Argos project.
//
//	argosd serve            run the MCP server (systemd: argosd.service)
//	argosd rc-exec <id>     exec `claude remote-control` for a project (systemd: argos-rc@.service)
//	argosd passphrase       create a new access passphrase (printed to a 0600 file)
//	argosd rpc              answer one JSON request on stdin (SSH forced command on other servers)
//	argosd reaper           only stop idle remote controls (servers reached through rpc)
package main

import (
	"context"
	"crypto/rand"
	"encoding/base32"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/modelcontextprotocol/go-sdk/auth"
	"github.com/modelcontextprotocol/go-sdk/mcp"

	"argosd/internal/agents"
	"argosd/internal/backend"
	"argosd/internal/mcpserver"
	"argosd/internal/oauth"
	"argosd/internal/projects"
	"argosd/internal/rc"
)

var version = "dev"

type config struct {
	addr, issuer, projectsFile, claudeConfig, stateDir, claudeBin, permissionMode string
	name, remotes                                                                 string
	idle                                                                          time.Duration
}

func env(key, def string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return def
}

func loadConfig() config {
	home, _ := os.UserHomeDir()
	idle, err := time.ParseDuration(env("ARGOSD_IDLE", "30m"))
	if err != nil {
		idle = 30 * time.Minute
	}
	return config{
		addr:           env("ARGOSD_ADDR", "127.0.0.1:8787"),
		issuer:         strings.TrimRight(env("ARGOSD_ISSUER", "http://127.0.0.1:8787"), "/"),
		projectsFile:   env("ARGOSD_PROJECTS", filepath.Join(home, ".config/argos/projects.json")),
		claudeConfig:   env("ARGOSD_CLAUDE_CONFIG", filepath.Join(home, ".claude.json")),
		stateDir:       env("ARGOSD_STATE", filepath.Join(home, ".config/argos/argosd")),
		claudeBin:      env("ARGOSD_CLAUDE", filepath.Join(home, ".local/bin/claude")),
		permissionMode: env("ARGOSD_PERMISSION_MODE", "bypassPermissions"),
		idle:           idle,
		name:           env("ARGOSD_NAME", hostname()),
		remotes:        env("ARGOSD_REMOTES", ""),
	}
}

func hostname() string {
	h, _ := os.Hostname()
	return h
}

func (c config) manager(log *slog.Logger) *rc.Manager {
	return &rc.Manager{
		Runner:       rc.SystemdRunner{},
		Count:        rc.ProcSessionCounter,
		Projects:     c.loadProjects,
		ClaudeConfig: c.claudeConfig,
		IdleAfter:    c.idle,
		Log:          func(msg string, args ...any) { log.Info(msg, args...) },
	}
}

func (c config) local(log *slog.Logger) *backend.Local {
	home, _ := os.UserHomeDir()
	return &backend.Local{
		RC:     c.manager(log),
		Agents: &agents.Store{Root: filepath.Join(home, ".config/argos/agents"), ClaudeBin: c.claudeBin},
	}
}

// servers is this machine followed by ARGOSD_REMOTES ("name=user@host,…"),
// reached over SSH with argosd's own key and pinned host keys.
func (c config) servers(log *slog.Logger) ([]mcpserver.Server, error) {
	out := []mcpserver.Server{{Name: c.name, Backend: c.local(log)}}
	for _, item := range strings.Split(c.remotes, ",") {
		item = strings.TrimSpace(item)
		if item == "" {
			continue
		}
		name, target, ok := strings.Cut(item, "=")
		if !ok || name == "" || !strings.Contains(target, "@") {
			return nil, fmt.Errorf("ARGOSD_REMOTES: bad entry %q (want name=user@host)", item)
		}
		out = append(out, mcpserver.Server{Name: name, Backend: &backend.Remote{
			Target:     target,
			KeyFile:    filepath.Join(c.stateDir, "ssh_ed25519"),
			KnownHosts: filepath.Join(c.stateDir, "known_hosts"),
		}})
	}
	return out, nil
}

func main() {
	log := slog.New(slog.NewTextHandler(os.Stderr, nil))
	cfg := loadConfig()
	cmd := "serve"
	if len(os.Args) > 1 {
		cmd = os.Args[1]
	}
	var err error
	switch cmd {
	case "serve":
		err = serve(cfg, log)
	case "rc-exec":
		if len(os.Args) != 3 {
			err = fmt.Errorf("usage: argosd rc-exec <project-id>")
			break
		}
		err = rcExec(cfg, os.Args[2])
	case "rpc":
		err = rpc(cfg, log)
	case "reaper":
		err = reaper(cfg, log)
	case "passphrase":
		err = newPassphrase(cfg)
	case "version":
		fmt.Println(version)
	default:
		err = fmt.Errorf("unknown command %q", cmd)
	}
	if err != nil {
		log.Error("argosd", "err", err)
		os.Exit(1)
	}
}

func (c config) loadProjects() ([]projects.Project, error) { return projects.Load(c.projectsFile) }

// rcExec replaces itself with claude remote-control in the project's folder.
// The id is re-resolved against projects.json, so the unit can only ever run
// in a folder that is an Argos project.
func rcExec(cfg config, id string) error {
	list, err := cfg.loadProjects()
	if err != nil {
		return err
	}
	p, err := projects.Find(list, id)
	if err != nil {
		return err
	}
	if p.ID != id {
		return fmt.Errorf("rc-exec needs a project id, got %q", id)
	}
	if err := rc.CheckTrust(cfg.claudeConfig, p.Path); err != nil {
		return err
	}
	if err := os.Chdir(p.Path); err != nil {
		return err
	}
	bin, err := exec.LookPath(cfg.claudeBin)
	if err != nil {
		return err
	}
	args := append([]string{bin}, rc.ExecArgs(p, cfg.permissionMode, false)...)
	return syscall.Exec(bin, args, os.Environ())
}

func passphrasePaths(cfg config) (hash, plain string) {
	return filepath.Join(cfg.stateDir, "passphrase.sha256"), filepath.Join(cfg.stateDir, "passphrase")
}

func newPassphrase(cfg config) error {
	b := make([]byte, 15)
	if _, err := rand.Read(b); err != nil {
		return err
	}
	pass := strings.ToLower(base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(b))
	pass = pass[0:6] + "-" + pass[6:12] + "-" + pass[12:18] + "-" + pass[18:24]
	if err := os.MkdirAll(cfg.stateDir, 0o700); err != nil {
		return err
	}
	hashPath, plainPath := passphrasePaths(cfg)
	if err := os.WriteFile(plainPath, []byte(pass+"\n"), 0o600); err != nil {
		return err
	}
	if err := os.WriteFile(hashPath, []byte(oauth.HashSecret(pass)+"\n"), 0o600); err != nil {
		return err
	}
	fmt.Printf("New passphrase written to %s (read it once, then you may delete that file).\n", plainPath)
	return nil
}

// allowedHosts are the Host headers /mcp accepts: the public hostname and loopback.
func allowedHosts(issuer string) []string {
	hosts := []string{"127.0.0.1", "localhost", "::1"}
	if u, err := url.Parse(issuer); err == nil && u.Hostname() != "" {
		hosts = append(hosts, u.Hostname())
	}
	return hosts
}

func serve(cfg config, log *slog.Logger) error {
	hashPath, _ := passphrasePaths(cfg)
	hash, err := os.ReadFile(hashPath)
	if err != nil {
		return fmt.Errorf("no passphrase yet: run `argosd passphrase` (%w)", err)
	}

	servers, err := cfg.servers(log)
	if err != nil {
		return err
	}
	mgr := servers[0].Backend.(*backend.Local).RC
	az := &oauth.Server{
		Issuer:          cfg.issuer,
		PassphraseHash:  strings.TrimSpace(string(hash)),
		StatePath:       filepath.Join(cfg.stateDir, "oauth.json"),
		AllowedRedirect: []string{"https://claude.ai/", "https://claude.com/", "http://localhost:", "http://127.0.0.1:"},
	}

	mcpSrv := mcpserver.New(servers, version)
	mcpHandler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return mcpSrv },
		&mcp.StreamableHTTPOptions{DisableLocalhostProtection: true}) // HostGuard below
	verifier := func(_ context.Context, tok string, _ *http.Request) (*auth.TokenInfo, error) {
		client, exp, ok := az.Verify(tok)
		if !ok {
			return nil, auth.ErrInvalidToken
		}
		return &auth.TokenInfo{UserID: "owner", Scopes: []string{oauth.Scope}, Expiration: exp, Extra: map[string]any{"client": client}}, nil
	}
	protected := auth.RequireBearerToken(verifier, &auth.RequireBearerTokenOptions{
		ResourceMetadataURL: cfg.issuer + "/.well-known/oauth-protected-resource/mcp",
		Scopes:              []string{oauth.Scope},
	})(mcpHandler)

	mux := http.NewServeMux()
	az.Register(mux, cfg.issuer+"/mcp")
	mux.Handle("/mcp", mcpserver.HostGuard(allowedHosts(cfg.issuer), protected))
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { fmt.Fprintln(w, "ok") })

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	go mgr.RunReaper(ctx, time.Minute)

	srv := &http.Server{Addr: cfg.addr, Handler: mux, ReadHeaderTimeout: 10 * time.Second}
	go func() {
		<-ctx.Done()
		shut, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(shut)
	}()
	log.Info("argosd listening", "addr", cfg.addr, "issuer", cfg.issuer, "version", version, "servers", len(servers))
	if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		return err
	}
	return nil
}

// rpc answers one request from another argosd. It is the only thing the
// caller's SSH key may run (forced command), so it reads nothing but stdin.
func rpc(cfg config, log *slog.Logger) error {
	in, err := io.ReadAll(io.LimitReader(os.Stdin, 1<<20))
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 110*time.Second)
	defer cancel()
	_, err = os.Stdout.Write(backend.Serve(ctx, cfg.local(log), in))
	return err
}

// reaper stops idle remote controls on a server that has no MCP endpoint.
func reaper(cfg config, log *slog.Logger) error {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	log.Info("argosd reaper", "idle", cfg.idle, "version", version)
	cfg.manager(log).RunReaper(ctx, time.Minute)
	return nil
}
