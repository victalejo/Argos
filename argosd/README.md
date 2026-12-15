# argosd

MCP server that lets **Claude Duet** (or any MCP client) turn Claude Code
**remote control** on and off per Argos project on a server, so Duet can start
Claude Code sessions there while the Mac is off.

One connector for several servers: this machine plus `ARGOSD_REMOTES`, reached
over SSH (Tailscale) where argosd's key may only run `argosd rpc`.

| Tool | What it does |
|---|---|
| `list_projects` | Projects from `~/.config/argos/projects.json`, with remote-control state and live sessions |
| `rc_status` | Same, for one project |
| `rc_start` | Starts `argos-rc@<id>.service` → `claude remote-control --spawn worktree\|same-dir --permission-mode bypassPermissions` in the project folder |
| `rc_stop` | Stops it (its sessions end too) |
| `agent_start` | Starts Claude Code on a task right away (bypass), in a new worktree `<folder>-duet-<tag>` on branch `argos/duet-<tag>`; an Argos persistent agent the apps list and follow |
| `agent_list` / `agent_read` | Agents on every server with state and last result / the end of one conversation |
| `agent_send` / `agent_stop` | Message an agent (resumes it if stopped or hibernated) / stop it |

Every tool takes an optional `server`; projects and agents are found on whichever
server has them. Agents are launched with the apps' own script: `internal/agents/launch.tmpl`
is a verbatim copy of `swift-golden/launch.txt`, kept identical by a test.

Safety rules:
- Only folders that are Argos projects (re-resolved from `projects.json` by
  `argosd rc-exec`); `projects.json` is read, never written.
- Refuses folders Claude Code does not trust yet (`hasTrustDialogAccepted` in
  `~/.claude.json`, read-only): run `claude` there once.
- Units with no session for `ARGOSD_IDLE` (default 30m) are stopped.
- OAuth 2.1 (dynamic registration, PKCE S256, refresh rotation); you approve
  with a passphrase; tokens stored only as SHA-256. Redirects limited to
  claude.ai / claude.com / localhost.
- Listens on 127.0.0.1 only; exposed through a Cloudflare Tunnel (no open ports).

## Install / upgrade

```sh
argosd/deploy/install.sh dev argos-mcp.victalejo.dev
```

Builds on the Mac (`GOOS=linux`), copies the binary to `~/.local/bin`, installs
the user units and restarts. First run creates `~/.config/argos/argosd/env`
and a passphrase in `~/.config/argos/argosd/passphrase` (0600; read it, then
delete the file; `argosd passphrase` makes a new one). Needs linger:
`sudo loginctl enable-linger $USER`.

## Tunnel (once)

```sh
~/.local/bin/cloudflared tunnel login            # pick the zone
~/.local/bin/cloudflared tunnel create argosd
~/.local/bin/cloudflared tunnel route dns argosd argos-mcp.victalejo.dev
cat > ~/.cloudflared/argosd.yml <<YML
tunnel: argosd
credentials-file: $HOME/.cloudflared/<tunnel-id>.json
ingress:
  - hostname: argos-mcp.victalejo.dev
    service: http://127.0.0.1:8787
  - service: http_status:404
YML
systemctl --user enable --now argos-tunnel.service
```

Then in Duet: add a custom connector with URL `https://argos-mcp.victalejo.dev/mcp`.

## Other servers

On the MCP server, `~/.config/argos/argosd/env`:

```sh
ARGOSD_NAME=dev
ARGOSD_REMOTES=iap-dev-01=victor@100.64.243.78   # name=user@tailscale-ip,…
```

with argosd's key in `ssh_ed25519` and the remote's pinned host key in
`known_hosts` (same folder). On the remote: the binary in `~/.local/bin`,
`argos-rc@.service`, `argosd reaper` as a user service, linger, and the key in
`authorized_keys` as `from="<tailscale ip>",command="~/.local/bin/argosd rpc",restrict`.
For iap-dev-01 that is the `dev_argosd` tag of ia-portafolio-infra.

## Develop

```sh
cd argosd && go vet ./... && go test -race ./...
```
