package mcpserver

import (
	"context"
	"errors"
	"strings"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"argosd/internal/agents"
	"argosd/internal/rc"
)

type agentStartIn struct {
	Project  string `json:"project" jsonschema:"Argos project name or id, as list_projects returns it"`
	Prompt   string `json:"prompt" jsonschema:"the task for Claude Code, written as you would to a colleague; include everything it needs"`
	Title    string `json:"title,omitempty" jsonschema:"short title shown in the Argos apps (defaults to the prompt's first line)"`
	SameTree bool   `json:"same_tree,omitempty" jsonschema:"work directly in the project folder instead of a new git worktree; only for tiny or read-only tasks"`
}

type agentStartOut struct {
	Agent  agents.Agent `json:"agent"`
	Branch string       `json:"branch,omitempty"`
}

type agentIDIn struct {
	ID string `json:"id" jsonschema:"agent id, as agent_start or agent_list returns it"`
}

type agentReadIn struct {
	ID       string `json:"id" jsonschema:"agent id"`
	MaxChars int    `json:"max_chars,omitempty" jsonschema:"how much of the end of the conversation to return (default 6000)"`
}

type agentReadOut struct {
	Agent      agents.Agent `json:"agent"`
	Transcript string       `json:"transcript"`
}

type agentSendIn struct {
	ID      string `json:"id" jsonschema:"agent id"`
	Message string `json:"message" jsonschema:"what to tell the agent; a stopped or hibernated agent is resumed first"`
}

type agentListIn struct {
	Project string `json:"project,omitempty" jsonschema:"only agents working in this project (name or id)"`
}

type agentListOut struct {
	Agents []agents.Agent `json:"agents"`
}

func addAgentTools(s *mcp.Server, m *rc.Manager, ag *agents.Store) {
	if ag == nil {
		return
	}
	mcp.AddTool(s, &mcp.Tool{
		Name: "agent_start",
		Description: "Start Claude Code on a task in an Argos project, right away and without the user. It runs on the server " +
			"with permissions bypassed, by default in a new git worktree on branch argos/duet-<tag> next to the project, so " +
			"several agents can work on one repository at once; it commits there, it does not push unless told to. " +
			"Returns the agent id: follow it with agent_read.",
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in agentStartIn) (*mcp.CallToolResult, agentStartOut, error) {
		p, err := m.Find(in.Project)
		if err != nil {
			return nil, agentStartOut{}, err
		}
		dir, branch := p.Path, ""
		if !in.SameTree && agents.IsGitRepo(ctx, p.Path) {
			tag := strings.ReplaceAll(agents.NewID(), "-", "")[:12]
			if dir, branch, err = agents.CreateWorktree(ctx, p.Path, tag); err != nil {
				return nil, agentStartOut{}, err
			}
		}
		a, err := ag.Start(ctx, agents.StartOptions{Directory: dir, Title: in.Title, Prompt: in.Prompt, Source: "duet"})
		return nil, agentStartOut{Agent: a, Branch: branch}, err
	})

	mcp.AddTool(s, &mcp.Tool{
		Name: "agent_list",
		Description: "List Claude Code agents on the server (started by Duet or from the Argos apps), newest first, with their " +
			"state: working, idle (finished its turn, waiting), hibernated or stopped, and the last result.",
		Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in agentListIn) (*mcp.CallToolResult, agentListOut, error) {
		list, err := ag.List()
		if err != nil || in.Project == "" {
			return nil, agentListOut{Agents: list}, err
		}
		p, err := m.Find(in.Project)
		if err != nil {
			return nil, agentListOut{}, err
		}
		var out []agents.Agent
		for _, a := range list {
			if a.Directory == p.Path || strings.HasPrefix(a.Directory, p.Path+"-") {
				out = append(out, a)
			}
		}
		return nil, agentListOut{Agents: out}, nil
	})

	mcp.AddTool(s, &mcp.Tool{
		Name:        "agent_read",
		Description: "Read an agent's state and the end of its conversation (what it said and which tools it used).",
		Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in agentReadIn) (*mcp.CallToolResult, agentReadOut, error) {
		a, err := ag.Get(in.ID)
		if err != nil {
			return nil, agentReadOut{}, err
		}
		n := in.MaxChars
		if n <= 0 {
			n = 6000
		}
		tr, err := ag.Transcript(in.ID, n)
		return nil, agentReadOut{Agent: a, Transcript: tr}, err
	})

	mcp.AddTool(s, &mcp.Tool{
		Name:        "agent_send",
		Description: "Send a message to an agent (an answer, a correction, a follow-up task). A stopped or hibernated agent is resumed with its conversation.",
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in agentSendIn) (*mcp.CallToolResult, agents.Agent, error) {
		a, err := ag.Send(ctx, in.ID, in.Message)
		return nil, a, err
	})

	destructive := true
	mcp.AddTool(s, &mcp.Tool{
		Name:        "agent_stop",
		Description: "Stop an agent's process. Its conversation, worktree and branch stay; agent_send resumes it.",
		Annotations: &mcp.ToolAnnotations{DestructiveHint: &destructive, IdempotentHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in agentIDIn) (*mcp.CallToolResult, agents.Agent, error) {
		if in.ID == "" {
			return nil, agents.Agent{}, errors.New("id is required")
		}
		a, err := ag.Stop(in.ID)
		return nil, a, err
	})
}
