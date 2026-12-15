// Package rc runs one `claude remote-control` per Argos project as a systemd
// user unit (argos-rc@<project-id>.service), so Claude Duet can reach the
// project's folder, and stops the ones that sit idle.
package rc

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"argosd/internal/projects"
)

// Runner runs systemctl --user. It is an interface so tests can fake systemd.
type Runner interface {
	Systemctl(ctx context.Context, args ...string) (string, error)
}

// SystemdRunner is the real Runner.
type SystemdRunner struct{}

func (SystemdRunner) Systemctl(ctx context.Context, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "systemctl", append([]string{"--user"}, args...)...).CombinedOutput()
	if err != nil {
		return string(out), fmt.Errorf("systemctl %s: %w: %s", strings.Join(args, " "), err, strings.TrimSpace(string(out)))
	}
	return string(out), nil
}

// SessionCounter counts the live Claude Code sessions a remote-control process
// has spawned. The real one walks /proc.
type SessionCounter func(mainPID int) int

// Unit returns the systemd unit name for a project id.
func Unit(id string) string { return "argos-rc@" + id + ".service" }

// Status is what argosd reports for one project.
type Status struct {
	Server      string `json:"server,omitempty"`
	Project     string `json:"project"`
	ID          string `json:"id"`
	Path        string `json:"path"`
	Running     bool   `json:"running"`
	Sessions    int    `json:"sessions"`
	IdleMinutes int    `json:"idle_minutes,omitempty"`
}

// Manager starts, stops and reaps remote-control units.
type Manager struct {
	Runner       Runner
	Count        SessionCounter
	Projects     func() ([]projects.Project, error)
	ClaudeConfig string        // ~/.claude.json, read to check folder trust
	IdleAfter    time.Duration // stop a unit with no sessions for this long
	Now          func() time.Time
	Log          func(msg string, args ...any)

	mu       sync.Mutex
	lastBusy map[string]time.Time
}

func (m *Manager) now() time.Time {
	if m.Now != nil {
		return m.Now()
	}
	return time.Now()
}

func (m *Manager) log(msg string, args ...any) {
	if m.Log != nil {
		m.Log(msg, args...)
	}
}

// Find resolves a project reference against the current project list.
func (m *Manager) Find(ref string) (projects.Project, error) { return m.resolve(ref) }

func (m *Manager) resolve(ref string) (projects.Project, error) {
	list, err := m.Projects()
	if err != nil {
		return projects.Project{}, err
	}
	return projects.Find(list, ref)
}

// ErrUntrusted means Claude Code has never been told to trust the folder;
// remote-control would wait for an answer nobody can give.
var ErrUntrusted = errors.New("Claude Code does not trust this folder yet")

// CheckTrust reads ~/.claude.json (read-only) and reports whether the folder,
// or a folder above it, was accepted in Claude Code's trust dialog: Claude
// Code itself inherits trust from a trusted parent.
func CheckTrust(claudeConfig, dir string) error {
	data, err := os.ReadFile(claudeConfig)
	if err != nil {
		return fmt.Errorf("reading %s: %w", claudeConfig, err)
	}
	var cfg struct {
		Projects map[string]struct {
			HasTrustDialogAccepted bool `json:"hasTrustDialogAccepted"`
		} `json:"projects"`
	}
	if err := json.Unmarshal(data, &cfg); err != nil {
		return fmt.Errorf("reading %s: %w", claudeConfig, err)
	}
	for d := filepath.Clean(dir); ; d = filepath.Dir(d) {
		if cfg.Projects[d].HasTrustDialogAccepted {
			return nil
		}
		if d == filepath.Dir(d) {
			break
		}
	}
	return fmt.Errorf("%w: run `claude` once in %s and accept the prompt", ErrUntrusted, dir)
}

// Start starts the project's remote-control unit (a no-op if it is running).
func (m *Manager) Start(ctx context.Context, ref string) (Status, error) {
	p, err := m.resolve(ref)
	if err != nil {
		return Status{}, err
	}
	if fi, err := os.Stat(p.Path); err != nil || !fi.IsDir() {
		return Status{}, fmt.Errorf("project folder %s is missing", p.Path)
	}
	if m.ClaudeConfig != "" {
		if err := CheckTrust(m.ClaudeConfig, p.Path); err != nil {
			return Status{}, err
		}
	}
	if _, err := m.Runner.Systemctl(ctx, "start", Unit(p.ID)); err != nil {
		return Status{}, err
	}
	m.mu.Lock()
	m.busy()[p.ID] = m.now()
	m.mu.Unlock()
	m.log("rc started", "project", p.Name, "id", p.ID, "path", p.Path)
	return m.status(ctx, p)
}

// Stop stops the project's unit. Sessions running under it end too.
func (m *Manager) Stop(ctx context.Context, ref string) (Status, error) {
	p, err := m.resolve(ref)
	if err != nil {
		return Status{}, err
	}
	if _, err := m.Runner.Systemctl(ctx, "stop", Unit(p.ID)); err != nil {
		return Status{}, err
	}
	m.mu.Lock()
	delete(m.busy(), p.ID)
	m.mu.Unlock()
	m.log("rc stopped", "project", p.Name, "id", p.ID)
	return Status{Project: p.Name, ID: p.ID, Path: p.Path}, nil
}

func (m *Manager) busy() map[string]time.Time {
	if m.lastBusy == nil {
		m.lastBusy = map[string]time.Time{}
	}
	return m.lastBusy
}

func (m *Manager) mainPID(ctx context.Context, id string) (int, bool) {
	out, err := m.Runner.Systemctl(ctx, "show", "-p", "ActiveState", "-p", "MainPID", Unit(id))
	if err != nil {
		return 0, false
	}
	var active bool
	var pid int
	for _, line := range strings.Split(out, "\n") {
		k, v, _ := strings.Cut(strings.TrimSpace(line), "=")
		switch k {
		case "ActiveState":
			active = v == "active" || v == "activating" || v == "reloading"
		case "MainPID":
			pid, _ = strconv.Atoi(v)
		}
	}
	return pid, active
}

func (m *Manager) status(ctx context.Context, p projects.Project) (Status, error) {
	st := Status{Project: p.Name, ID: p.ID, Path: p.Path}
	pid, active := m.mainPID(ctx, p.ID)
	st.Running = active
	if active && pid > 0 && m.Count != nil {
		st.Sessions = m.Count(pid)
	}
	if active && st.Sessions == 0 {
		m.mu.Lock()
		if t, ok := m.busy()[p.ID]; ok {
			st.IdleMinutes = int(m.now().Sub(t).Minutes())
		}
		m.mu.Unlock()
	}
	return st, nil
}

// List reports every project, running or not.
func (m *Manager) List(ctx context.Context) ([]Status, error) {
	list, err := m.Projects()
	if err != nil {
		return nil, err
	}
	running, err := m.runningIDs(ctx)
	if err != nil {
		return nil, err
	}
	out := make([]Status, 0, len(list))
	for _, p := range list {
		if !running[p.ID] {
			out = append(out, Status{Project: p.Name, ID: p.ID, Path: p.Path})
			continue
		}
		st, _ := m.status(ctx, p)
		out = append(out, st)
	}
	return out, nil
}

// runningIDs returns the ids of active argos-rc units, with one systemctl call.
func (m *Manager) runningIDs(ctx context.Context) (map[string]bool, error) {
	out, err := m.Runner.Systemctl(ctx, "list-units", "argos-rc@*", "--state=active,activating", "--no-legend", "--plain")
	if err != nil {
		return nil, err
	}
	ids := map[string]bool{}
	for _, line := range strings.Split(out, "\n") {
		f := strings.Fields(line)
		if len(f) == 0 {
			continue
		}
		name := strings.TrimSuffix(strings.TrimPrefix(f[0], "argos-rc@"), ".service")
		if name != f[0] {
			ids[name] = true
		}
	}
	return ids, nil
}

// Reap stops units that have had no session for IdleAfter. A unit argosd has
// not seen before (e.g. after argosd restarted) starts its idle clock now.
func (m *Manager) Reap(ctx context.Context) {
	if m.IdleAfter <= 0 {
		return
	}
	running, err := m.runningIDs(ctx)
	if err != nil {
		m.log("reaper: list failed", "err", err)
		return
	}
	now := m.now()
	for id := range running {
		pid, active := m.mainPID(ctx, id)
		if !active {
			continue
		}
		sessions := 0
		if pid > 0 && m.Count != nil {
			sessions = m.Count(pid)
		}
		m.mu.Lock()
		last, seen := m.busy()[id]
		if sessions > 0 || !seen {
			m.busy()[id] = now
			m.mu.Unlock()
			continue
		}
		m.mu.Unlock()
		if now.Sub(last) < m.IdleAfter {
			continue
		}
		if _, err := m.Runner.Systemctl(ctx, "stop", Unit(id)); err != nil {
			m.log("reaper: stop failed", "id", id, "err", err)
			continue
		}
		m.mu.Lock()
		delete(m.busy(), id)
		m.mu.Unlock()
		m.log("rc stopped (idle)", "id", id, "idle", now.Sub(last).Round(time.Minute).String())
	}
}

// RunReaper calls Reap every interval until ctx ends.
func (m *Manager) RunReaper(ctx context.Context, interval time.Duration) {
	t := time.NewTicker(interval)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			m.Reap(ctx)
		}
	}
}

// SpawnMode picks worktree isolation when the folder is a git repository;
// remote-control refuses worktree mode elsewhere.
func SpawnMode(dir string) string {
	if _, err := os.Stat(filepath.Join(dir, ".git")); err == nil {
		return "worktree"
	}
	return "same-dir"
}

// ExecArgs is the remote-control command line for a project.
func ExecArgs(p projects.Project, permissionMode string, precreate bool) []string {
	args := []string{"remote-control",
		"--spawn", SpawnMode(p.Path),
		"--permission-mode", permissionMode,
		"--name", p.Name,
	}
	if !precreate {
		args = append(args, "--no-create-session-in-dir")
	}
	return args
}
