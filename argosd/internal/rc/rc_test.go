package rc

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"argosd/internal/projects"
)

// fakeSystemd keeps a set of active units and records every call.
type fakeSystemd struct {
	mu     sync.Mutex
	active map[string]bool
	calls  []string
}

func (f *fakeSystemd) Systemctl(_ context.Context, args ...string) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls = append(f.calls, strings.Join(args, " "))
	switch args[0] {
	case "start":
		f.active[args[1]] = true
	case "stop":
		delete(f.active, args[1])
	case "show":
		unit := args[len(args)-1]
		if f.active[unit] {
			return "ActiveState=active\nMainPID=4242\n", nil
		}
		return "ActiveState=inactive\nMainPID=0\n", nil
	case "list-units":
		var b strings.Builder
		for u := range f.active {
			b.WriteString(u + " loaded active running argos rc\n")
		}
		return b.String(), nil
	}
	return "", nil
}

func setup(t *testing.T) (*Manager, *fakeSystemd, *time.Time, *int, projects.Project) {
	t.Helper()
	dir := t.TempDir()
	proj := projects.Project{ID: "aaaaaaaa-1111", Name: "Pamela", Path: dir}
	cfg := filepath.Join(t.TempDir(), "claude.json")
	os.WriteFile(cfg, []byte(`{"projects":{"`+dir+`":{"hasTrustDialogAccepted":true}}}`), 0o600)
	sd := &fakeSystemd{active: map[string]bool{}}
	now := time.Date(2026, 12, 14, 10, 0, 0, 0, time.UTC)
	sessions := 0
	m := &Manager{
		Runner:       sd,
		Count:        func(int) int { return sessions },
		Projects:     func() ([]projects.Project, error) { return []projects.Project{proj}, nil },
		ClaudeConfig: cfg,
		IdleAfter:    30 * time.Minute,
		Now:          func() time.Time { return now },
	}
	return m, sd, &now, &sessions, proj
}

func TestStartStopAndList(t *testing.T) {
	m, sd, _, _, proj := setup(t)
	ctx := context.Background()
	st, err := m.Start(ctx, "pamela")
	if err != nil {
		t.Fatal(err)
	}
	if !st.Running || st.ID != proj.ID {
		t.Fatalf("status after start: %+v", st)
	}
	if !sd.active[Unit(proj.ID)] {
		t.Fatal("unit not started")
	}
	list, err := m.List(ctx)
	if err != nil || len(list) != 1 || !list[0].Running {
		t.Fatalf("list: %+v %v", list, err)
	}
	if _, err := m.Stop(ctx, proj.ID); err != nil {
		t.Fatal(err)
	}
	if sd.active[Unit(proj.ID)] {
		t.Fatal("unit still active")
	}
}

func TestStartRefusesUnknownProject(t *testing.T) {
	m, sd, _, _, _ := setup(t)
	if _, err := m.Start(context.Background(), "/etc"); !errors.Is(err, projects.ErrNotFound) {
		t.Fatalf("want not found, got %v", err)
	}
	if len(sd.calls) != 0 {
		t.Fatalf("systemctl must not run: %v", sd.calls)
	}
}

func TestStartRefusesUntrustedFolder(t *testing.T) {
	m, sd, _, _, _ := setup(t)
	os.WriteFile(m.ClaudeConfig, []byte(`{"projects":{}}`), 0o600)
	if _, err := m.Start(context.Background(), "pamela"); !errors.Is(err, ErrUntrusted) {
		t.Fatalf("want untrusted, got %v", err)
	}
	if len(sd.calls) != 0 {
		t.Fatalf("systemctl must not run: %v", sd.calls)
	}
}

func TestReaperStopsOnlyIdleUnits(t *testing.T) {
	m, sd, now, sessions, proj := setup(t)
	ctx := context.Background()
	if _, err := m.Start(ctx, "pamela"); err != nil {
		t.Fatal(err)
	}
	unit := Unit(proj.ID)

	*now = now.Add(20 * time.Minute)
	m.Reap(ctx)
	if !sd.active[unit] {
		t.Fatal("stopped before the idle limit")
	}

	*sessions = 1 // a session keeps it busy past the limit
	*now = now.Add(20 * time.Minute)
	m.Reap(ctx)
	if !sd.active[unit] {
		t.Fatal("stopped while a session was running")
	}

	*sessions = 0
	*now = now.Add(29 * time.Minute)
	m.Reap(ctx)
	if !sd.active[unit] {
		t.Fatal("stopped 29 minutes after the last session")
	}
	*now = now.Add(2 * time.Minute)
	m.Reap(ctx)
	if sd.active[unit] {
		t.Fatal("idle unit was not stopped")
	}
}

func TestReaperGivesUnknownUnitsAFullWindow(t *testing.T) {
	m, sd, now, _, proj := setup(t)
	unit := Unit(proj.ID)
	sd.active[unit] = true // running before argosd started
	m.Reap(context.Background())
	*now = now.Add(31 * time.Minute)
	m.Reap(context.Background())
	if sd.active[unit] {
		t.Fatal("should stop after a full idle window")
	}
}

func TestExecArgs(t *testing.T) {
	dir := t.TempDir()
	p := projects.Project{ID: "x", Name: "Mi Proyecto", Path: dir}
	got := strings.Join(ExecArgs(p, "bypassPermissions", false), " ")
	want := "remote-control --spawn same-dir --permission-mode bypassPermissions --name Mi Proyecto --no-create-session-in-dir"
	if got != want {
		t.Fatalf("got %q\nwant %q", got, want)
	}
	os.Mkdir(filepath.Join(dir, ".git"), 0o755)
	if SpawnMode(dir) != "worktree" {
		t.Fatal("git folder should use worktrees")
	}
}

func TestCheckTrustInheritsFromParent(t *testing.T) {
	cfg := filepath.Join(t.TempDir(), "claude.json")
	os.WriteFile(cfg, []byte(`{"projects":{"/home/u/dev":{"hasTrustDialogAccepted":true},"/home/u/dev/app":{"hasTrustDialogAccepted":false}}}`), 0o600)
	if err := CheckTrust(cfg, "/home/u/dev/app"); err != nil {
		t.Fatalf("child of trusted folder: %v", err)
	}
	if err := CheckTrust(cfg, "/home/u/other"); !errors.Is(err, ErrUntrusted) {
		t.Fatalf("unrelated folder: %v", err)
	}
	if err := CheckTrust(cfg, "/home/u/development"); !errors.Is(err, ErrUntrusted) {
		t.Fatalf("name prefix is not a parent: %v", err)
	}
}
