// Package backend is what the MCP tools call on one server: Local acts on this
// machine; Remote forwards the same request over SSH (Tailscale) to
// `argosd rpc` on another server, whose key may run nothing else.
package backend

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os/exec"
	"strings"
	"time"

	"argosd/internal/agents"
	"argosd/internal/rc"
)

// Request is one operation. Only the fields an Op needs are read.
type Request struct {
	Op       string `json:"op"`
	Project  string `json:"project,omitempty"`
	ID       string `json:"id,omitempty"`
	Prompt   string `json:"prompt,omitempty"`
	Title    string `json:"title,omitempty"`
	Message  string `json:"message,omitempty"`
	SameTree bool   `json:"same_tree,omitempty"`
	MaxChars int    `json:"max_chars,omitempty"`
}

// Response carries whatever the Op produced, or Error.
type Response struct {
	Error      string         `json:"error,omitempty"`
	Projects   []rc.Status    `json:"projects,omitempty"`
	Status     *rc.Status     `json:"status,omitempty"`
	Agent      *agents.Agent  `json:"agent,omitempty"`
	Agents     []agents.Agent `json:"agents,omitempty"`
	Transcript string         `json:"transcript,omitempty"`
	Branch     string         `json:"branch,omitempty"`
}

// Backend runs requests on one server.
type Backend interface {
	Do(ctx context.Context, req Request) (Response, error)
}

// Local runs requests on this machine.
type Local struct {
	RC     *rc.Manager
	Agents *agents.Store
}

// ErrNoAgent marks "this server has no such agent" so callers can try others.
var ErrNoAgent = errors.New("no such agent on this server")

func (l *Local) Do(ctx context.Context, q Request) (Response, error) {
	switch q.Op {
	case "projects":
		list, err := l.RC.List(ctx)
		return Response{Projects: list}, err
	case "rc_status":
		p, err := l.RC.Find(q.Project)
		if err != nil {
			return Response{}, err
		}
		list, err := l.RC.List(ctx)
		for _, st := range list {
			if st.ID == p.ID {
				return Response{Status: &st}, err
			}
		}
		return Response{}, err
	case "rc_start":
		st, err := l.RC.Start(ctx, q.Project)
		return Response{Status: &st}, err
	case "rc_stop":
		st, err := l.RC.Stop(ctx, q.Project)
		return Response{Status: &st}, err
	case "agent_start":
		p, err := l.RC.Find(q.Project)
		if err != nil {
			return Response{}, err
		}
		dir, branch := p.Path, ""
		if !q.SameTree && agents.IsGitRepo(ctx, p.Path) {
			tag := strings.ReplaceAll(agents.NewID(), "-", "")[:12]
			if dir, branch, err = agents.CreateWorktree(ctx, p.Path, tag); err != nil {
				return Response{}, err
			}
		}
		a, err := l.Agents.Start(ctx, agents.StartOptions{Directory: dir, Title: q.Title, Prompt: q.Prompt, Source: "duet"})
		return Response{Agent: &a, Branch: branch}, err
	case "agent_list":
		list, err := l.Agents.List()
		if err != nil || q.Project == "" {
			return Response{Agents: list}, err
		}
		p, err := l.RC.Find(q.Project)
		if err != nil {
			return Response{}, err
		}
		var out []agents.Agent
		for _, a := range list {
			if a.Directory == p.Path || strings.HasPrefix(a.Directory, p.Path+"-") {
				out = append(out, a)
			}
		}
		return Response{Agents: out}, nil
	}
	// The rest act on one agent by id.
	if !agents.ValidID(q.ID) {
		return Response{}, fmt.Errorf("invalid agent id %q", q.ID)
	}
	if _, err := l.Agents.Get(q.ID); err != nil {
		return Response{}, ErrNoAgent
	}
	switch q.Op {
	case "agent_read":
		a, err := l.Agents.Get(q.ID)
		if err != nil {
			return Response{}, err
		}
		n := q.MaxChars
		if n <= 0 {
			n = 6000
		}
		tr, err := l.Agents.Transcript(q.ID, n)
		return Response{Agent: &a, Transcript: tr}, err
	case "agent_send":
		a, err := l.Agents.Send(ctx, q.ID, q.Message)
		return Response{Agent: &a}, err
	case "agent_stop":
		a, err := l.Agents.Stop(q.ID)
		return Response{Agent: &a}, err
	}
	return Response{}, fmt.Errorf("unknown op %q", q.Op)
}

// Serve answers one JSON request (argosd rpc: SSH forced command). Errors go
// in the response so the caller can tell them from a broken connection.
func Serve(ctx context.Context, b Backend, in []byte) []byte {
	var q Request
	var resp Response
	if err := json.Unmarshal(in, &q); err != nil {
		resp.Error = "bad request: " + err.Error()
	} else if r, err := b.Do(ctx, q); err != nil {
		resp = r
		resp.Error = err.Error()
		if errors.Is(err, ErrNoAgent) {
			resp.Error = ErrNoAgent.Error()
		}
	} else {
		resp = r
	}
	out, _ := json.Marshal(resp)
	return append(out, '\n')
}

// Remote forwards requests to `argosd rpc` over SSH.
type Remote struct {
	Target     string // user@host (a Tailscale address)
	KeyFile    string
	KnownHosts string
	Timeout    time.Duration
	// Exec runs ssh; tests replace it.
	Exec func(ctx context.Context, args []string, stdin []byte) ([]byte, error)
}

func (r *Remote) sshArgs() []string {
	return []string{
		"-i", r.KeyFile, "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes",
		"-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=" + r.KnownHosts,
		"-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
		r.Target, "argosd-rpc",
	}
}

func (r *Remote) Do(ctx context.Context, q Request) (Response, error) {
	t := r.Timeout
	if t == 0 {
		t = 2 * time.Minute
	}
	ctx, cancel := context.WithTimeout(ctx, t)
	defer cancel()
	in, _ := json.Marshal(q)
	run := r.Exec
	if run == nil {
		run = func(ctx context.Context, args []string, stdin []byte) ([]byte, error) {
			cmd := exec.CommandContext(ctx, "ssh", args...)
			cmd.Stdin = bytes.NewReader(stdin)
			var stderr bytes.Buffer
			cmd.Stderr = &stderr
			out, err := cmd.Output()
			if err != nil {
				return out, fmt.Errorf("%w: %s", err, strings.TrimSpace(stderr.String()))
			}
			return out, nil
		}
	}
	out, err := run(ctx, r.sshArgs(), in)
	if err != nil {
		return Response{}, fmt.Errorf("server unreachable: %w", err)
	}
	var resp Response
	if err := json.Unmarshal(bytes.TrimSpace(out), &resp); err != nil {
		return Response{}, fmt.Errorf("bad reply from server: %v", err)
	}
	if resp.Error != "" {
		if resp.Error == ErrNoAgent.Error() {
			return resp, ErrNoAgent
		}
		return resp, errors.New(resp.Error)
	}
	return resp, nil
}
