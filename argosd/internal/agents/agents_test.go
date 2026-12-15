package agents

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// launch.tmpl must stay a verbatim copy of the Swift golden: when the apps
// change their launch script, regenerating the goldens makes this fail.
func TestTemplateMatchesSwiftGolden(t *testing.T) {
	golden, err := os.ReadFile(filepath.Join("..", "..", "..", "android", "core", "src", "test", "resources", "swift-golden", "launch.txt"))
	if err != nil {
		t.Fatal(err)
	}
	if string(golden) != launchTemplate {
		t.Fatal("launch.tmpl differs from swift-golden/launch.txt: copy it again and check the placeholders in agents.go")
	}
	for _, p := range []string{goldenID, goldenMetaB64, goldenCd, goldenClaude, goldenMode, goldenNew} {
		if !strings.Contains(launchTemplate, p) {
			t.Errorf("placeholder %q not in the golden", p)
		}
	}
}

func TestLaunchScriptSubstitutes(t *testing.T) {
	s := &Store{ClaudeBin: "/home/u/.local/bin/claude"}
	id := NewID()
	script, err := s.LaunchScript(id, Meta{Title: "x", WorkingDirectory: "/srv/it's", PermissionMode: "bypassPermissions", CreatedAt: "2026-12-14T00:00:00Z"}, true)
	if err != nil {
		t.Fatal(err)
	}
	for _, leftover := range []string{goldenID, goldenMetaB64, "proyectos/tienda", "/usr/bin/claude", goldenMode} {
		if strings.Contains(script, leftover) {
			t.Errorf("golden sample %q left in script", leftover)
		}
	}
	for _, want := range []string{"--resume " + id, bypassMode, `'\''/srv/it'\''\'\'''\''s'\''`} {
		if !strings.Contains(script, want) {
			t.Errorf("script lacks %q", want)
		}
	}
	if _, err := s.LaunchScript("../../x", Meta{WorkingDirectory: "/a"}, false); err == nil {
		t.Error("invalid id accepted")
	}
}

const fakeClaude = `#!/bin/sh
while IFS= read -r line; do
  printf '%s\n' "$line"
  printf '{"type":"assistant","message":{"content":[{"type":"text","text":"echo: %s"}]}}\n' "$(printf '%s' "$line" | wc -c | tr -d ' ')"
  printf '{"type":"result","result":"done"}\n'
done
`

// Runs the real launch script with a fake claude: start, talk, stop, resume.
func TestLifecycleWithFakeClaude(t *testing.T) {
	if _, err := exec.LookPath("mkfifo"); err != nil {
		t.Skip("no mkfifo")
	}
	home := t.TempDir()
	bin := filepath.Join(home, "claude")
	if err := os.WriteFile(bin, []byte(fakeClaude), 0o755); err != nil {
		t.Fatal(err)
	}
	work := filepath.Join(home, "proj")
	os.Mkdir(work, 0o755)
	s := &Store{
		Root:      filepath.Join(home, ".config/argos/agents"),
		ClaudeBin: bin,
		Run: func(ctx context.Context, script string) (string, error) {
			cmd := exec.CommandContext(ctx, "/bin/sh", "-c", script)
			cmd.Env = append(os.Environ(), "HOME="+home)
			cmd.Stdin = strings.NewReader("\n")
			out, err := cmd.CombinedOutput()
			return string(out), err
		},
	}
	ctx := context.Background()
	a, err := s.Start(ctx, StartOptions{Directory: work, Prompt: "hola\nmundo", Source: "duet"})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Stop(a.ID) })
	if a.Title != "hola" || a.Source != "duet" || a.State != "working" {
		t.Fatalf("agent: %+v", a)
	}
	waitFor(t, func() bool { a, _ = s.Get(a.ID); return a.LastResult == "done" })
	if a.State != "idle" {
		t.Fatalf("state %q", a.State)
	}
	tr, _ := s.Transcript(a.ID, 0)
	if !strings.Contains(tr, "USER: hola\nmundo") || !strings.Contains(tr, "CLAUDE: echo:") {
		t.Fatalf("transcript:\n%s", tr)
	}
	if a, err = s.Stop(a.ID); err != nil || a.State != "stopped" {
		t.Fatalf("stop: %+v %v", a, err)
	}
	// Writing to a stopped agent resumes it.
	if _, err := s.Send(ctx, a.ID, "otra vez"); err != nil {
		t.Fatal(err)
	}
	waitFor(t, func() bool { tr, _ = s.Transcript(a.ID, 0); return strings.Contains(tr, "USER: otra vez") })
	list, _ := s.List()
	if len(list) != 1 || list[0].ID != a.ID {
		t.Fatalf("list: %+v", list)
	}
}

func waitFor(t *testing.T, cond func() bool) {
	t.Helper()
	for i := 0; i < 50; i++ {
		if cond() {
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	t.Fatal("timed out")
}

func TestTitle(t *testing.T) {
	if Title("", "\n  primera línea\nsegunda") != "primera línea" {
		t.Error("first line")
	}
	if got := Title("", strings.Repeat("á", 80)); len([]rune(got)) != 72 || !strings.HasSuffix(got, "…") {
		t.Errorf("long title %q", got)
	}
	if Title("Explícito", "x") != "Explícito" {
		t.Error("explicit")
	}
}
