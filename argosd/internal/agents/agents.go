// Package agents runs Argos persistent agents: Claude Code in stream-json mode,
// detached from any connection, in ~/.config/argos/agents/<id>/ (FIFO `in`,
// log `out.ndjson`, `pid`, `meta.json`). The layout and the launch script are
// the ones the Mac, iPhone/iPad and Android apps use, so they list and follow
// agents started here like their own.
//
// The launch script is NOT written here: launch.tmpl is a verbatim copy of the
// Swift golden (android/core/src/test/resources/swift-golden/launch.txt) and a
// test keeps it identical; only the golden's sample values are substituted.
package agents

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	_ "embed"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"
)

//go:embed launch.tmpl
var launchTemplate string

// Sample values baked into the golden, replaced at render time.
const (
	goldenID      = "6a55640d-ac70-41ab-8426-6eb72d4fb5eb"
	goldenMetaB64 = "ewogICJjcmVhdGVkQXQiIDogIjIwMjctMDEtMTVUMDg6MDA6MDBaIiwKICAidGl0bGUiIDogInRpZW5kYSBcIsOxXCIgYS9iIiwKICAid29ya2luZ0RpcmVjdG9yeSIgOiAifi9wcm95ZWN0b3MvdGllbmRhIgp9"
	goldenCd      = `"$HOME"/'\''proyectos/tienda'\''`
	goldenClaude  = `'\''/usr/bin/claude'\''`
	goldenMode    = "--permission-mode default"
	goldenNew     = "--session-id " + goldenID
	// Same expression the apps use for bypass: never bypass as root.
	bypassMode = `--permission-mode "$([ "$(id -u)" = 0 ] && echo default || echo bypassPermissions)"`

	// MaxPrompt keeps a prompt line under the FIFO buffer (64 KiB on Linux), so
	// writing it never blocks even if claude is slow to read.
	MaxPrompt = 48 * 1024
)

var idPattern = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)

// ValidID reports whether id is a lowercase UUID (the only ids that reach paths).
func ValidID(id string) bool { return idPattern.MatchString(id) }

// Meta is meta.json. Unknown keys written by the apps are not preserved, but
// argosd only writes meta.json when it (re)launches its own agents.
type Meta struct {
	CreatedAt        string `json:"createdAt"`
	PermissionMode   string `json:"permissionMode,omitempty"`
	Source           string `json:"source,omitempty"`
	Title            string `json:"title"`
	WorkingDirectory string `json:"workingDirectory"`
	HibernatedAt     string `json:"hibernatedAt,omitempty"`
}

// Agent is what the tools report.
type Agent struct {
	Server     string `json:"server,omitempty"`
	ID         string `json:"id"`
	Title      string `json:"title"`
	Directory  string `json:"directory"`
	Source     string `json:"source,omitempty"`
	CreatedAt  string `json:"created_at"`
	State      string `json:"state"` // working | idle | hibernated | stopped
	LastResult string `json:"last_result,omitempty"`
}

// Store manages agents under Root.
type Store struct {
	Root      string // ~/.config/argos/agents
	ClaudeBin string // absolute path to claude
	Now       func() time.Time
	// Run executes the launch script (stdin = first line: OAuth token, empty).
	// The default runs it in its own systemd scope so agents outlive argosd.
	Run func(ctx context.Context, script string) (string, error)
}

func (s *Store) now() time.Time {
	if s.Now != nil {
		return s.Now()
	}
	return time.Now()
}

func (s *Store) dir(id string) string { return filepath.Join(s.Root, id) }

// NewID returns a random lowercase UUID v4.
func NewID() string {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	h := hex.EncodeToString(b)
	return h[0:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:]
}

func shellQuote(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

// inner applies the second level of quoting the golden uses (its claude
// command is itself inside sh -c '...').
func inner(s string) string { return strings.ReplaceAll(s, "'", `'\''`) }

// encodeMeta matches the apps' encoder closely enough for every reader:
// pretty-printed, sorted keys, no trailing newline.
func encodeMeta(m Meta) ([]byte, error) {
	return json.MarshalIndent(m, "", "  ")
}

// LaunchScript renders the apps' launch script for an agent.
func (s *Store) LaunchScript(id string, m Meta, resume bool) (string, error) {
	if !ValidID(id) {
		return "", fmt.Errorf("invalid agent id %q", id)
	}
	if !filepath.IsAbs(m.WorkingDirectory) {
		return "", fmt.Errorf("working directory must be absolute")
	}
	meta, err := encodeMeta(m)
	if err != nil {
		return "", err
	}
	mode := goldenMode
	if m.PermissionMode == "bypassPermissions" {
		mode = bypassMode
	}
	r := strings.NewReplacer(
		goldenNew, map[bool]string{false: "--session-id ", true: "--resume "}[resume]+id,
		goldenMetaB64, base64.StdEncoding.EncodeToString(meta),
		goldenCd, inner(shellQuote(m.WorkingDirectory)),
		goldenClaude, inner(shellQuote(s.ClaudeBin)),
		goldenMode, mode,
		goldenID, id,
	)
	return r.Replace(launchTemplate), nil
}

func systemdRun(ctx context.Context, script string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "systemd-run", "--user", "--scope", "--quiet", "--collect", "/bin/sh", "-c", script)
	cmd.Stdin = strings.NewReader("\n")
	out, err := cmd.CombinedOutput()
	return string(out), err
}

func (s *Store) run(ctx context.Context, script string) (string, error) {
	if s.Run != nil {
		return s.Run(ctx, script)
	}
	return systemdRun(ctx, script)
}

// launch runs the script and interprets the apps' replies.
func (s *Store) launch(ctx context.Context, id string, m Meta, resume bool) error {
	script, err := s.LaunchScript(id, m, resume)
	if err != nil {
		return err
	}
	out, err := s.run(ctx, script)
	last := lastLine(out)
	switch {
	case strings.HasPrefix(last, "ARGOS_AGENT_FAILED"):
		msg, _ := base64.StdEncoding.DecodeString(strings.TrimSpace(strings.TrimPrefix(last, "ARGOS_AGENT_FAILED")))
		return fmt.Errorf("claude did not start: %s", strings.TrimSpace(string(msg)))
	case last == "ARGOS_AGENT_BUSY":
		return errors.New("the agent is busy (another app is starting it); try again")
	case err != nil:
		return fmt.Errorf("launch failed: %w: %s", err, strings.TrimSpace(out))
	}
	return nil
}

func lastLine(s string) string {
	lines := strings.Split(strings.TrimSpace(s), "\n")
	return strings.TrimSpace(lines[len(lines)-1])
}

// StartOptions describe a new agent.
type StartOptions struct {
	Directory string // absolute; the project folder or a worktree of it
	Title     string
	Prompt    string
	Source    string
}

// Start launches a new agent and sends it the first prompt.
func (s *Store) Start(ctx context.Context, o StartOptions) (Agent, error) {
	if strings.TrimSpace(o.Prompt) == "" {
		return Agent{}, errors.New("prompt is empty")
	}
	if len(o.Prompt) > MaxPrompt {
		return Agent{}, fmt.Errorf("prompt is too long (max %d bytes)", MaxPrompt)
	}
	id := NewID()
	m := Meta{
		CreatedAt:        s.now().UTC().Truncate(time.Second).Format(time.RFC3339),
		PermissionMode:   "bypassPermissions",
		Source:           o.Source,
		Title:            Title(o.Title, o.Prompt),
		WorkingDirectory: o.Directory,
	}
	if err := s.launch(ctx, id, m, false); err != nil {
		return Agent{}, err
	}
	if err := s.write(id, userLine(o.Prompt)); err != nil {
		return Agent{}, err
	}
	return s.justSent(id)
}

// justSent reports an agent that was just given a message: it is working on
// it even if claude has not written anything yet.
func (s *Store) justSent(id string) (Agent, error) {
	a, err := s.Get(id)
	if err == nil {
		a.State = "working"
	}
	return a, err
}

// Title is the explicit title or the prompt's first line, shortened like the apps.
func Title(explicit, prompt string) string {
	t := strings.TrimSpace(explicit)
	if t == "" {
		for _, l := range strings.Split(prompt, "\n") {
			if l = strings.TrimSpace(l); l != "" {
				t = l
				break
			}
		}
	}
	if r := []rune(t); len(r) > 72 {
		t = string(r[:71]) + "…"
	}
	return t
}

func userLine(text string) []byte {
	b, _ := json.Marshal(map[string]any{
		"type":    "user",
		"message": map[string]any{"role": "user", "content": text},
	})
	return append(b, '\n')
}

// Send delivers a message to an agent, resuming it first if it is hibernated
// or stopped (as the apps do when you write to one).
func (s *Store) Send(ctx context.Context, id, text string) (Agent, error) {
	if !ValidID(id) {
		return Agent{}, fmt.Errorf("invalid agent id %q", id)
	}
	if strings.TrimSpace(text) == "" || len(text) > MaxPrompt {
		return Agent{}, fmt.Errorf("message must be 1..%d bytes", MaxPrompt)
	}
	m, err := s.meta(id)
	if err != nil {
		return Agent{}, err
	}
	if _, alive := s.pid(id); !alive || m.HibernatedAt != "" {
		m.HibernatedAt = ""
		if err := s.launch(ctx, id, m, true); err != nil {
			return Agent{}, err
		}
	}
	if err := s.write(id, userLine(text)); err != nil {
		return Agent{}, err
	}
	return s.justSent(id)
}

// write puts one line in the agent's FIFO under the apps' delivery lock.
func (s *Store) write(id string, line []byte) error {
	unlock, err := s.lock(id, 20*time.Second)
	if err != nil {
		return err
	}
	defer unlock()
	if _, alive := s.pid(id); !alive {
		return errors.New("the agent is not running")
	}
	f, err := os.OpenFile(filepath.Join(s.dir(id), "in"), os.O_RDWR, 0)
	if err != nil {
		return err
	}
	defer f.Close()
	if _, err := f.Write(line); err != nil {
		return err
	}
	now := time.Now()
	return os.Chtimes(filepath.Join(s.dir(id), "out.ndjson"), now, now)
}

// lock takes the apps' per-agent lock (a directory next to the agents).
func (s *Store) lock(id string, wait time.Duration) (func(), error) {
	path := filepath.Join(s.Root, "."+id+".lock")
	if fi, err := os.Stat(path); err == nil && time.Since(fi.ModTime()) > time.Minute {
		_ = os.Remove(path)
	}
	deadline := time.Now().Add(wait)
	for {
		if err := os.Mkdir(path, 0o700); err == nil {
			return func() { _ = os.Remove(path) }, nil
		}
		if time.Now().After(deadline) {
			return nil, errors.New("the agent is busy; try again")
		}
		time.Sleep(time.Second)
	}
}

func (s *Store) meta(id string) (Meta, error) {
	var m Meta
	data, err := os.ReadFile(filepath.Join(s.dir(id), "meta.json"))
	if err != nil {
		return m, fmt.Errorf("no agent %s", id)
	}
	return m, json.Unmarshal(data, &m)
}

// pid returns the agent's pid if it is alive AND really is this agent
// (its command line carries the id), as the apps check.
func (s *Store) pid(id string) (int, bool) {
	data, err := os.ReadFile(filepath.Join(s.dir(id), "pid"))
	if err != nil {
		return 0, false
	}
	p, err := strconv.Atoi(strings.TrimSpace(string(data)))
	if err != nil || p <= 1 {
		return 0, false
	}
	return p, isAgentProcess(p, id)
}

// Stop ends an agent: TERM to its process group, then KILL. Its folder stays,
// so it can be resumed with Send.
func (s *Store) Stop(id string) (Agent, error) {
	if !ValidID(id) {
		return Agent{}, fmt.Errorf("invalid agent id %q", id)
	}
	if _, err := s.meta(id); err != nil {
		return Agent{}, err
	}
	if p, alive := s.pid(id); alive {
		target := p
		if pg, err := syscall.Getpgid(p); err == nil && pg == p {
			target = -p
		}
		_ = syscall.Kill(target, syscall.SIGTERM)
		for i := 0; i < 10 && isAgentProcess(p, id); i++ {
			time.Sleep(time.Second)
		}
		if isAgentProcess(p, id) {
			_ = syscall.Kill(target, syscall.SIGKILL)
			time.Sleep(time.Second)
		}
		if isAgentProcess(p, id) {
			return Agent{}, errors.New("the agent did not stop")
		}
	}
	_ = os.Remove(filepath.Join(s.dir(id), "pid"))
	return s.Get(id)
}

// Get reports one agent.
func (s *Store) Get(id string) (Agent, error) {
	m, err := s.meta(id)
	if err != nil {
		return Agent{}, err
	}
	a := Agent{ID: id, Title: m.Title, Directory: m.WorkingDirectory, Source: m.Source, CreatedAt: m.CreatedAt}
	_, alive := s.pid(id)
	last, result := s.tail(id)
	switch {
	case m.HibernatedAt != "":
		a.State = "hibernated"
	case !alive:
		a.State = "stopped"
	case last == "result":
		a.State = "idle"
	default:
		a.State = "working"
	}
	a.LastResult = result
	return a, nil
}

// List reports every agent, newest first.
func (s *Store) List() ([]Agent, error) {
	entries, err := os.ReadDir(s.Root)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var out []Agent
	for _, e := range entries {
		if !e.IsDir() || !ValidID(e.Name()) {
			continue
		}
		if a, err := s.Get(e.Name()); err == nil {
			out = append(out, a)
		}
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j].CreatedAt > out[j-1].CreatedAt; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out, nil
}

// event is the part of a stream-json line argosd reads.
type event struct {
	Type    string `json:"type"`
	Result  string `json:"result"`
	Message struct {
		Content json.RawMessage `json:"content"`
	} `json:"message"`
}

func (e event) texts() []string {
	var blocks []struct {
		Type string `json:"type"`
		Text string `json:"text"`
		Name string `json:"name"`
	}
	if json.Unmarshal(e.Message.Content, &blocks) != nil {
		var s string
		if json.Unmarshal(e.Message.Content, &s) == nil && s != "" {
			return []string{s}
		}
		return nil
	}
	var out []string
	for _, b := range blocks {
		switch b.Type {
		case "text":
			if strings.TrimSpace(b.Text) != "" {
				out = append(out, b.Text)
			}
		case "tool_use":
			out = append(out, "["+b.Name+"]")
		}
	}
	return out
}

// readTail returns up to max bytes from the end of the log, starting at a line.
func (s *Store) readTail(id string, max int64) []byte {
	f, err := os.Open(filepath.Join(s.dir(id), "out.ndjson"))
	if err != nil {
		return nil
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil {
		return nil
	}
	off := fi.Size() - max
	if off < 0 {
		off = 0
	}
	data, _ := io.ReadAll(io.NewSectionReader(f, off, fi.Size()-off))
	if off > 0 {
		if i := bytes.IndexByte(data, '\n'); i >= 0 {
			data = data[i+1:]
		}
	}
	return data
}

// tail returns the type of the last significant event and the last result text.
func (s *Store) tail(id string) (last, result string) {
	sc := bufio.NewScanner(bytes.NewReader(s.readTail(id, 512*1024)))
	sc.Buffer(make([]byte, 1024*1024), 16*1024*1024)
	for sc.Scan() {
		var e event
		if json.Unmarshal(sc.Bytes(), &e) != nil {
			continue
		}
		switch e.Type {
		case "result":
			last, result = e.Type, e.Result
		case "assistant", "user", "control_request":
			last = e.Type
		}
	}
	return last, result
}

// Transcript is a readable summary of the conversation's last turns.
func (s *Store) Transcript(id string, maxChars int) (string, error) {
	if !ValidID(id) {
		return "", fmt.Errorf("invalid agent id %q", id)
	}
	if _, err := s.meta(id); err != nil {
		return "", err
	}
	var lines []string
	sc := bufio.NewScanner(bytes.NewReader(s.readTail(id, 4*1024*1024)))
	sc.Buffer(make([]byte, 1024*1024), 16*1024*1024)
	for sc.Scan() {
		var e event
		if json.Unmarshal(sc.Bytes(), &e) != nil {
			continue
		}
		switch e.Type {
		case "user":
			for _, t := range e.texts() {
				if !strings.HasPrefix(t, "[") {
					lines = append(lines, "USER: "+t)
				}
			}
		case "assistant":
			for _, t := range e.texts() {
				lines = append(lines, "CLAUDE: "+t)
			}
		case "result":
			lines = append(lines, "— turn finished —")
		}
	}
	out := strings.Join(lines, "\n")
	if maxChars > 0 && len(out) > maxChars {
		out = "…" + out[len(out)-maxChars:]
	}
	return out, nil
}
