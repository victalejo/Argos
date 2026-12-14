# argosd

MCP server that lets **Claude Duet** (or any MCP client) turn Claude Code
**remote control** on and off per Argos project on a server, so Duet can start
Claude Code sessions there while the Mac is off.

Spike: one server, four tools.

| Tool | What it does |
|---|---|
| `list_projects` | Projects from `~/.config/argos/projects.json`, with remote-control state and live sessions |
| `rc_status` | Same, for one project |
| `rc_start` | Starts `argos-rc@<id>.service` → `claude remote-control --spawn worktree\|same-dir --permission-mode bypassPermissions` in the project folder |
| `rc_stop` | Stops it (its sessions end too) |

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

## Develop

```sh
cd argosd && go vet ./... && go test -race ./...
```
