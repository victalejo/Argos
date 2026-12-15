// Package mcpserver exposes argosd's tools over MCP, across the user's servers.
package mcpserver

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"sync"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"argosd/internal/agents"
	"argosd/internal/backend"
	"argosd/internal/rc"
)

// Server is one machine argosd can act on.
type Server struct {
	Name    string
	Backend backend.Backend
}

type hub struct{ servers []Server }

func (h *hub) names() []string {
	n := make([]string, len(h.servers))
	for i, s := range h.servers {
		n[i] = s.Name
	}
	return n
}

func (h *hub) byName(name string) (Server, error) {
	for _, s := range h.servers {
		if strings.EqualFold(s.Name, name) {
			return s, nil
		}
	}
	return Server{}, fmt.Errorf("unknown server %q; servers: %s", name, strings.Join(h.names(), ", "))
}

type serverResult struct {
	server Server
	resp   backend.Response
	err    error
}

// all runs q on every server at once.
func (h *hub) all(ctx context.Context, q backend.Request) []serverResult {
	out := make([]serverResult, len(h.servers))
	var wg sync.WaitGroup
	for i, s := range h.servers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			r, err := s.Backend.Do(ctx, q)
			out[i] = serverResult{s, r, err}
		}()
	}
	wg.Wait()
	return out
}

// forProject picks the server for a project: the one named, or the only one
// that has a project by that name or id.
func (h *hub) forProject(ctx context.Context, server, project string) (Server, error) {
	if server != "" {
		return h.byName(server)
	}
	if len(h.servers) == 1 {
		return h.servers[0], nil
	}
	var hits []Server
	for _, r := range h.all(ctx, backend.Request{Op: "projects"}) {
		for _, p := range r.resp.Projects {
			if strings.EqualFold(p.Project, project) || strings.EqualFold(p.ID, project) {
				hits = append(hits, r.server)
				break
			}
		}
	}
	switch len(hits) {
	case 1:
		return hits[0], nil
	case 0:
		return Server{}, fmt.Errorf("no project %q on any server (%s)", project, strings.Join(h.names(), ", "))
	}
	names := make([]string, len(hits))
	for i, s := range hits {
		names[i] = s.Name
	}
	return Server{}, fmt.Errorf("project %q exists on several servers (%s): pass server", project, strings.Join(names, ", "))
}

// onAgent runs q on the named server, or on whichever server has the agent.
func (h *hub) onAgent(ctx context.Context, server string, q backend.Request) (Server, backend.Response, error) {
	if server != "" {
		s, err := h.byName(server)
		if err != nil {
			return s, backend.Response{}, err
		}
		r, err := s.Backend.Do(ctx, q)
		return s, r, err
	}
	var firstErr error
	for _, s := range h.servers {
		r, err := s.Backend.Do(ctx, q)
		if errors.Is(err, backend.ErrNoAgent) {
			continue
		}
		if err != nil && firstErr == nil {
			firstErr = fmt.Errorf("%s: %w", s.Name, err)
			continue
		}
		if err == nil {
			return s, r, nil
		}
	}
	if firstErr != nil {
		return Server{}, backend.Response{}, firstErr
	}
	return Server{}, backend.Response{}, fmt.Errorf("no agent %s on any server", q.ID)
}

func tagAgent(a *agents.Agent, server string) *agents.Agent {
	if a != nil {
		a.Server = server
	}
	return a
}

func tagStatus(st *rc.Status, server string) rc.Status {
	if st == nil {
		return rc.Status{Server: server}
	}
	st.Server = server
	return *st
}

// ---- tool inputs/outputs ----

type serverArg struct {
	Server string `json:"server,omitempty" jsonschema:"server name as list_projects returns it; optional when the project or agent exists on only one server"`
}

type projectArg struct {
	serverArg
	Project string `json:"project" jsonschema:"Argos project name (case-insensitive) or id, as list_projects returns it"`
}

type serverProjects struct {
	Server   string      `json:"server"`
	Error    string      `json:"error,omitempty"`
	Projects []rc.Status `json:"projects"`
}

type listOut struct {
	Servers []serverProjects `json:"servers"`
}

type agentStartIn struct {
	projectArg
	Prompt   string `json:"prompt" jsonschema:"the task for Claude Code, written as you would to a colleague; include everything it needs"`
	Title    string `json:"title,omitempty" jsonschema:"short title shown in the Argos apps (defaults to the prompt's first line)"`
	SameTree bool   `json:"same_tree,omitempty" jsonschema:"work directly in the project folder instead of a new git worktree; only for tiny or read-only tasks"`
}

type agentStartOut struct {
	Agent  *agents.Agent `json:"agent"`
	Branch string        `json:"branch,omitempty"`
}

type agentIDIn struct {
	serverArg
	ID string `json:"id" jsonschema:"agent id, as agent_start or agent_list returns it"`
}

type agentReadIn struct {
	agentIDIn
	MaxChars int `json:"max_chars,omitempty" jsonschema:"how much of the end of the conversation to return (default 6000)"`
}

type agentReadOut struct {
	Agent      *agents.Agent `json:"agent"`
	Transcript string        `json:"transcript"`
}

type agentSendIn struct {
	agentIDIn
	Message string `json:"message" jsonschema:"what to tell the agent; a stopped or hibernated agent is resumed first"`
}

type agentListIn struct {
	serverArg
	Project string `json:"project,omitempty" jsonschema:"only agents working in this project (name or id)"`
}

type agentListOut struct {
	Agents []agents.Agent `json:"agents"`
	Errors []string       `json:"errors,omitempty"`
}

// New builds the MCP server over the given servers (the first is this machine).
func New(servers []Server, version string) *mcp.Server {
	h := &hub{servers: servers}
	s := mcp.NewServer(&mcp.Implementation{Name: "argos", Version: version}, &mcp.ServerOptions{
		Instructions: "Argos manages the user's projects on their own Linux servers (" + strings.Join(h.names(), ", ") +
			"): remote machines, not the user's Mac, that keep working while the Mac is off; folder paths are on those " +
			"servers. Each project is a folder on one server. To get work done in a project, prefer agent_start: it " +
			"starts Claude Code there right away with the task (permissions bypassed, in its own git worktree and branch " +
			"when the project is a repository), several can run at once, and the user sees them in the Argos apps. " +
			"Follow them with agent_read, answer with agent_send, end them with agent_stop. rc_start is for an " +
			"interactive Claude Code session the user starts from claude.ai: the folder then appears among that " +
			"computer's folders (refresh if needed); it stops by itself when idle.",
	})

	mcp.AddTool(s, &mcp.Tool{
		Name:        "list_projects",
		Description: "List the user's Argos projects on every server (remote machines, not the Mac), with whether remote control is on and how many Claude Code sessions run in each.",
		Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in serverArg) (*mcp.CallToolResult, listOut, error) {
		var out listOut
		for _, r := range h.all(ctx, backend.Request{Op: "projects"}) {
			if in.Server != "" && !strings.EqualFold(in.Server, r.server.Name) {
				continue
			}
			sp := serverProjects{Server: r.server.Name, Projects: r.resp.Projects}
			if r.err != nil {
				sp.Error = r.err.Error()
			}
			if sp.Projects == nil {
				sp.Projects = []rc.Status{}
			}
			out.Servers = append(out.Servers, sp)
		}
		return nil, out, nil
	})

	project := func(op string) func(context.Context, *mcp.CallToolRequest, projectArg) (*mcp.CallToolResult, rc.Status, error) {
		return func(ctx context.Context, _ *mcp.CallToolRequest, in projectArg) (*mcp.CallToolResult, rc.Status, error) {
			srv, err := h.forProject(ctx, in.Server, in.Project)
			if err != nil {
				return nil, rc.Status{}, err
			}
			r, err := srv.Backend.Do(ctx, backend.Request{Op: op, Project: in.Project})
			return nil, tagStatus(r.Status, srv.Name), err
		}
	}
	mcp.AddTool(s, &mcp.Tool{
		Name:        "rc_status",
		Description: "Show whether remote control is on for one project and how many sessions it has.",
		Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true},
	}, project("rc_status"))
	mcp.AddTool(s, &mcp.Tool{
		Name: "rc_start",
		Description: "Turn on Claude Code remote control in a project's folder, so the user can start interactive Claude Code " +
			"sessions there from claude.ai. For work that should just start, use agent_start instead.",
		Annotations: &mcp.ToolAnnotations{IdempotentHint: true},
	}, project("rc_start"))
	destructive := true
	mcp.AddTool(s, &mcp.Tool{
		Name:        "rc_stop",
		Description: "Turn off remote control for a project. Claude Code sessions still running there end too.",
		Annotations: &mcp.ToolAnnotations{DestructiveHint: &destructive, IdempotentHint: true},
	}, project("rc_stop"))

	mcp.AddTool(s, &mcp.Tool{
		Name: "agent_start",
		Description: "Start Claude Code on a task in an Argos project, right away and without the user. It runs on the " +
			"project's server with permissions bypassed, by default in a new git worktree on branch argos/duet-<tag> next " +
			"to the project, so several agents can work on one repository at once; it commits there, it does not push " +
			"unless told to. Returns the agent id: follow it with agent_read.",
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in agentStartIn) (*mcp.CallToolResult, agentStartOut, error) {
		srv, err := h.forProject(ctx, in.Server, in.Project)
		if err != nil {
			return nil, agentStartOut{}, err
		}
		r, err := srv.Backend.Do(ctx, backend.Request{Op: "agent_start", Project: in.Project, Prompt: in.Prompt, Title: in.Title, SameTree: in.SameTree})
		return nil, agentStartOut{Agent: tagAgent(r.Agent, srv.Name), Branch: r.Branch}, err
	})

	mcp.AddTool(s, &mcp.Tool{
		Name: "agent_list",
		Description: "List Claude Code agents on the servers (started by Duet or from the Argos apps), newest first, with " +
			"their state: working, idle (finished its turn, waiting), hibernated or stopped, and the last result.",
		Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in agentListIn) (*mcp.CallToolResult, agentListOut, error) {
		targets := h.servers
		if in.Server != "" || in.Project != "" {
			srv, err := h.forProject(ctx, in.Server, in.Project)
			if in.Project == "" {
				srv, err = h.byName(in.Server)
			}
			if err != nil {
				return nil, agentListOut{}, err
			}
			targets = []Server{srv}
		}
		sub := &hub{servers: targets}
		out := agentListOut{Agents: []agents.Agent{}}
		for _, r := range sub.all(ctx, backend.Request{Op: "agent_list", Project: in.Project}) {
			if r.err != nil {
				out.Errors = append(out.Errors, r.server.Name+": "+r.err.Error())
				continue
			}
			for _, a := range r.resp.Agents {
				a.Server = r.server.Name
				out.Agents = append(out.Agents, a)
			}
		}
		return nil, out, nil
	})

	mcp.AddTool(s, &mcp.Tool{
		Name:        "agent_read",
		Description: "Read an agent's state and the end of its conversation (what it said and which tools it used).",
		Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in agentReadIn) (*mcp.CallToolResult, agentReadOut, error) {
		srv, r, err := h.onAgent(ctx, in.Server, backend.Request{Op: "agent_read", ID: in.ID, MaxChars: in.MaxChars})
		return nil, agentReadOut{Agent: tagAgent(r.Agent, srv.Name), Transcript: r.Transcript}, err
	})

	mcp.AddTool(s, &mcp.Tool{
		Name:        "agent_send",
		Description: "Send a message to an agent (an answer, a correction, a follow-up task). A stopped or hibernated agent is resumed with its conversation.",
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in agentSendIn) (*mcp.CallToolResult, *agents.Agent, error) {
		srv, r, err := h.onAgent(ctx, in.Server, backend.Request{Op: "agent_send", ID: in.ID, Message: in.Message})
		return nil, tagAgent(r.Agent, srv.Name), err
	})

	mcp.AddTool(s, &mcp.Tool{
		Name:        "agent_stop",
		Description: "Stop an agent's process. Its conversation, worktree and branch stay; agent_send resumes it.",
		Annotations: &mcp.ToolAnnotations{DestructiveHint: &destructive, IdempotentHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in agentIDIn) (*mcp.CallToolResult, *agents.Agent, error) {
		srv, r, err := h.onAgent(ctx, in.Server, backend.Request{Op: "agent_stop", ID: in.ID})
		return nil, tagAgent(r.Agent, srv.Name), err
	})
	return s
}
