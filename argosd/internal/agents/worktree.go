package agents

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// IsGitRepo reports whether dir is inside a git work tree.
func IsGitRepo(ctx context.Context, dir string) bool {
	out, err := git(ctx, dir, "rev-parse", "--is-inside-work-tree")
	return err == nil && strings.TrimSpace(out) == "true"
}

// CreateWorktree adds a worktree next to the project on a new branch from HEAD,
// like the apps' task worktrees (<folder>-encargo-<id>): <folder>-duet-<tag>
// on branch argos/duet-<tag>. Hooks are disabled for the checkout.
func CreateWorktree(ctx context.Context, project, tag string) (dir, branch string, err error) {
	dir = filepath.Join(filepath.Dir(project), filepath.Base(project)+"-duet-"+tag)
	branch = "argos/duet-" + tag
	if _, err := os.Stat(dir); err == nil {
		return "", "", fmt.Errorf("%s already exists", dir)
	}
	if out, err := git(ctx, project, "worktree", "add", "-b", branch, dir, "HEAD"); err != nil {
		return "", "", fmt.Errorf("git worktree add: %v: %s", err, strings.TrimSpace(out))
	}
	return dir, branch, nil
}

func git(ctx context.Context, dir string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "git", append([]string{"-C", dir, "-c", "core.hooksPath=/dev/null"}, args...)...)
	out, err := cmd.CombinedOutput()
	return string(out), err
}
