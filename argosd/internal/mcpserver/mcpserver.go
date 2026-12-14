// Package mcpserver exposes argosd's tools over MCP.
package mcpserver

import (
	"context"
	"net"
	"net/http"
	"os"
	"strings"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"argosd/internal/rc"
)

type projectArg struct {
	Project string `json:"project" jsonschema:"Argos project name (case-insensitive) or id, as list_projects returns it"`
}

type listOut struct {
	Server   string      `json:"server" jsonschema:"hostname of the server the projects live on (not the user's Mac)"`
	Projects []rc.Status `json:"projects"`
}

// New builds the MCP server with the remote-control tools.
func New(m *rc.Manager, version string) *mcp.Server {
	host, _ := os.Hostname()
	s := mcp.NewServer(&mcp.Implementation{Name: "argos", Version: version}, &mcp.ServerOptions{
		Instructions: "Argos manages the user's projects on their Linux server " + host + " (a remote machine, not the user's Mac: " +
			"it keeps working while the Mac is off; folder paths are on that server). Each project is a folder. " +
			"To work in a project with Claude Code, call rc_start: the project's folder then appears among the " +
			"computer's folders when starting a Claude Code session (refresh the list if it is not there yet). " +
			"Remote control stops by itself after a while with no sessions; call rc_stop when you are done.",
	})

	mcp.AddTool(s, &mcp.Tool{
		Name:        "list_projects",
		Description: "List the user's Argos projects on their remote server (not the Mac), with whether remote control is on and how many Claude Code sessions run in each.",
		Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, _ struct{}) (*mcp.CallToolResult, listOut, error) {
		list, err := m.List(ctx)
		return nil, listOut{Server: host, Projects: list}, err
	})

	mcp.AddTool(s, &mcp.Tool{
		Name:        "rc_status",
		Description: "Show whether remote control is on for one project and how many sessions it has.",
		Annotations: &mcp.ToolAnnotations{ReadOnlyHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in projectArg) (*mcp.CallToolResult, rc.Status, error) {
		list, err := m.List(ctx)
		if err != nil {
			return nil, rc.Status{}, err
		}
		for _, st := range list {
			if st.ID == in.Project {
				return nil, st, nil
			}
		}
		p, err := m.Find(in.Project)
		if err != nil {
			return nil, rc.Status{}, err
		}
		for _, st := range list {
			if st.ID == p.ID {
				return nil, st, nil
			}
		}
		return nil, rc.Status{}, nil
	})

	mcp.AddTool(s, &mcp.Tool{
		Name: "rc_start",
		Description: "Turn on Claude Code remote control in a project's folder, so Claude Code sessions can be started there. " +
			"Sessions run with permissions bypassed, each in its own git worktree when the folder is a repository.",
		Annotations: &mcp.ToolAnnotations{IdempotentHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in projectArg) (*mcp.CallToolResult, rc.Status, error) {
		st, err := m.Start(ctx, in.Project)
		return nil, st, err
	})

	destructive := true
	mcp.AddTool(s, &mcp.Tool{
		Name:        "rc_stop",
		Description: "Turn off remote control for a project. Claude Code sessions still running there end too.",
		Annotations: &mcp.ToolAnnotations{DestructiveHint: &destructive, IdempotentHint: true},
	}, func(ctx context.Context, _ *mcp.CallToolRequest, in projectArg) (*mcp.CallToolResult, rc.Status, error) {
		st, err := m.Stop(ctx, in.Project)
		return nil, st, err
	})
	return s
}

// HostGuard replaces the SDK's localhost DNS-rebinding check, which rejects
// every request that reaches a loopback listener with a non-loopback Host and
// so also rejects the Cloudflare Tunnel. Only the listed hosts (the public
// hostname and loopback names) are accepted; anything else gets 403.
func HostGuard(allowed []string, next http.Handler) http.Handler {
	ok := map[string]bool{}
	for _, h := range allowed {
		ok[strings.ToLower(h)] = true
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host := strings.ToLower(r.Host)
		if h, _, err := net.SplitHostPort(host); err == nil {
			host = h
		}
		if !ok[host] {
			http.Error(w, "forbidden host", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}
