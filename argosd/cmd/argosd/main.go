// Command argosd is Argos's server-side daemon: an MCP server that lets Claude
// Duet turn Claude Code remote control on and off per Argos project.
//
//	argosd serve            run the MCP server (systemd: argosd.service)
//	argosd rc-exec <id>     exec `claude remote-control` for a project (systemd: argos-rc@.service)
//	argosd passphrase       create a new access passphrase (printed to a 0600 file)
package main

import (
	"context"
	"crypto/rand"
	"encoding/base32"
	"fmt"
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
	"argosd/internal/mcpserver"
	"argosd/internal/oauth"
	"argosd/internal/projects"
	"argosd/internal/rc"
)

var version = "dev"

type config struct {
	addr, issuer, projectsFile, claudeConfig, stateDir, claudeBin, permissionMode string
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
	}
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

	mgr := &rc.Manager{
		Runner:       rc.SystemdRunner{},
		Count:        rc.ProcSessionCounter,
		Projects:     cfg.loadProjects,
		ClaudeConfig: cfg.claudeConfig,
		IdleAfter:    cfg.idle,
		Log:          func(msg string, args ...any) { log.Info(msg, args...) },
	}
	az := &oauth.Server{
		Issuer:          cfg.issuer,
		PassphraseHash:  strings.TrimSpace(string(hash)),
		StatePath:       filepath.Join(cfg.stateDir, "oauth.json"),
		AllowedRedirect: []string{"https://claude.ai/", "https://claude.com/", "http://localhost:", "http://127.0.0.1:"},
	}

	home, _ := os.UserHomeDir()
	ag := &agents.Store{Root: filepath.Join(home, ".config/argos/agents"), ClaudeBin: cfg.claudeBin}
	mcpSrv := mcpserver.New(mgr, ag, version)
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
	log.Info("argosd listening", "addr", cfg.addr, "issuer", cfg.issuer, "version", version)
	if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		return err
	}
	return nil
}
