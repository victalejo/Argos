package mcpserver

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"argosd/internal/agents"
	"argosd/internal/backend"
	"argosd/internal/rc"
)

// fakeServer has some projects and agents and records the ops it ran.
type fakeServer struct {
	projects []string
	agents   []string
	ops      []string
}

func (f *fakeServer) Do(_ context.Context, q backend.Request) (backend.Response, error) {
	f.ops = append(f.ops, q.Op+":"+q.Project+q.ID)
	switch q.Op {
	case "projects":
		var out []rc.Status
		for _, p := range f.projects {
			out = append(out, rc.Status{Project: p, ID: p + "-id"})
		}
		return backend.Response{Projects: out}, nil
	case "agent_start":
		return backend.Response{Agent: &agents.Agent{ID: "new", State: "working"}, Branch: "argos/duet-x"}, nil
	case "agent_list":
		var out []agents.Agent
		for _, a := range f.agents {
			out = append(out, agents.Agent{ID: a})
		}
		return backend.Response{Agents: out}, nil
	case "agent_read", "agent_send", "agent_stop":
		for _, a := range f.agents {
			if a == q.ID {
				return backend.Response{Agent: &agents.Agent{ID: a}, Transcript: "hi"}, nil
			}
		}
		return backend.Response{}, backend.ErrNoAgent
	}
	return backend.Response{Status: &rc.Status{Project: q.Project, Running: true}}, nil
}

func connect(t *testing.T, servers []Server) *mcp.ClientSession {
	t.Helper()
	ctx := context.Background()
	ct, st := mcp.NewInMemoryTransports()
	if _, err := New(servers, "test").Connect(ctx, st, nil); err != nil {
		t.Fatal(err)
	}
	cs, err := mcp.NewClient(&mcp.Implementation{Name: "t", Version: "1"}, nil).Connect(ctx, ct, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cs.Close() })
	return cs
}

func call(t *testing.T, cs *mcp.ClientSession, name string, args map[string]any) (map[string]any, bool) {
	t.Helper()
	res, err := cs.CallTool(context.Background(), &mcp.CallToolParams{Name: name, Arguments: args})
	if err != nil {
		t.Fatalf("%s: %v", name, err)
	}
	if res.IsError {
		return map[string]any{"error": res.Content[0].(*mcp.TextContent).Text}, true
	}
	b, _ := json.Marshal(res.StructuredContent)
	var out map[string]any
	json.Unmarshal(b, &out)
	return out, false
}

func TestRoutingAcrossServers(t *testing.T) {
	dev := &fakeServer{projects: []string{"pamela", "shared"}, agents: []string{"a1"}}
	iap := &fakeServer{projects: []string{"profile360", "shared"}, agents: []string{"a2"}}
	cs := connect(t, []Server{{"dev", dev}, {"iap-dev-01", iap}})

	out, _ := call(t, cs, "list_projects", map[string]any{})
	if got := len(out["servers"].([]any)); got != 2 {
		t.Fatalf("servers: %v", out)
	}
	// A project on one server is routed there without naming it.
	out, isErr := call(t, cs, "agent_start", map[string]any{"project": "profile360", "prompt": "x"})
	if isErr || out["agent"].(map[string]any)["server"] != "iap-dev-01" || out["branch"] != "argos/duet-x" {
		t.Fatalf("agent_start: %v", out)
	}
	if last := iap.ops[len(iap.ops)-1]; last != "agent_start:profile360" {
		t.Fatalf("iap ops: %v", iap.ops)
	}
	// Ambiguous project: must name the server.
	if out, isErr := call(t, cs, "rc_start", map[string]any{"project": "shared"}); !isErr || !strings.Contains(out["error"].(string), "pass server") {
		t.Fatalf("ambiguous: %v", out)
	}
	if out, isErr := call(t, cs, "rc_start", map[string]any{"project": "shared", "server": "dev"}); isErr || out["server"] != "dev" {
		t.Fatalf("named server: %v", out)
	}
	// Agents are found on whichever server has them.
	out, isErr = call(t, cs, "agent_read", map[string]any{"id": "a2"})
	if isErr || out["agent"].(map[string]any)["server"] != "iap-dev-01" {
		t.Fatalf("agent_read: %v", out)
	}
	out, _ = call(t, cs, "agent_list", map[string]any{})
	if len(out["agents"].([]any)) != 2 {
		t.Fatalf("agent_list: %v", out)
	}
	if out, isErr := call(t, cs, "agent_stop", map[string]any{"id": "nope"}); !isErr {
		t.Fatalf("unknown agent: %v", out)
	}
	if out, isErr := call(t, cs, "list_projects", map[string]any{"server": "dev"}); isErr || len(out["servers"].([]any)) != 1 {
		t.Fatalf("filter: %v", out)
	}
}
