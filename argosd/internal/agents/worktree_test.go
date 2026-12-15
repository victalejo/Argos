package agents

import (
	"context"
	"os/exec"
	"path/filepath"
	"testing"
)

func TestCreateWorktree(t *testing.T) {
	root := t.TempDir()
	repo := filepath.Join(root, "proj")
	for _, args := range [][]string{{"init", "-q", repo}, {"-C", repo, "-c", "user.email=a@b", "-c", "user.name=a", "commit", "-q", "--allow-empty", "-m", "x"}} {
		if out, err := exec.Command("git", args...).CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	ctx := context.Background()
	if !IsGitRepo(ctx, repo) || IsGitRepo(ctx, root) {
		t.Fatal("IsGitRepo")
	}
	dir, branch, err := CreateWorktree(ctx, repo, "abc123")
	if err != nil {
		t.Fatal(err)
	}
	if dir != filepath.Join(root, "proj-duet-abc123") || branch != "argos/duet-abc123" || !IsGitRepo(ctx, dir) {
		t.Fatalf("%s %s", dir, branch)
	}
	if _, _, err := CreateWorktree(ctx, repo, "abc123"); err == nil {
		t.Fatal("reused an existing worktree")
	}
}
