#!/bin/sh
# Builds argosd on this machine and installs it on a server as systemd user units.
#
#   argosd/deploy/install.sh <ssh-host> <public-hostname>
#   e.g. argosd/deploy/install.sh dev argos-mcp.victalejo.dev
#
# Idempotent: re-running upgrades the binary and units and restarts argosd.
# It never touches projects.json or Claude Code's settings. Steps that need
# sudo (enable-linger) or a Cloudflare login are reported, not forced.
set -eu

host=${1:?ssh host}
public=${2:?public hostname}
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

arch=$(ssh "$host" uname -m)
case $arch in
  x86_64) goarch=amd64 ;;
  aarch64|arm64) goarch=arm64 ;;
  *) echo "unsupported arch $arch" >&2; exit 1 ;;
esac
rev=$(git -C "$root" rev-parse --short HEAD 2>/dev/null || echo dev)
(cd "$root" && CGO_ENABLED=0 GOOS=linux GOARCH=$goarch go build -trimpath \
  -ldflags "-s -w -X main.version=$rev" -o "$out/argosd" ./cmd/argosd)

ssh "$host" 'mkdir -p ~/.local/bin ~/.config/systemd/user ~/.config/argos/argosd && chmod 700 ~/.config/argos/argosd'
scp -q "$out/argosd" "$host:.local/bin/argosd.new"
scp -q "$here/argosd.service" "$here/argos-rc@.service" "$here/argos-tunnel.service" "$host:.config/systemd/user/"

ssh "$host" PUBLIC="$public" sh -s <<'REMOTE'
set -eu
mv ~/.local/bin/argosd.new ~/.local/bin/argosd
chmod 755 ~/.local/bin/argosd
envf=~/.config/argos/argosd/env
if [ ! -f "$envf" ]; then
  umask 077
  printf 'ARGOSD_ISSUER=https://%s\nARGOSD_ADDR=127.0.0.1:8787\nARGOSD_IDLE=30m\n' "$PUBLIC" > "$envf"
fi
[ -f ~/.config/argos/argosd/passphrase.sha256 ] || ~/.local/bin/argosd passphrase
systemctl --user daemon-reload
systemctl --user enable argosd.service >/dev/null 2>&1
systemctl --user restart argosd.service
if [ -f ~/.cloudflared/argosd.yml ]; then
  # Never restart a running tunnel: it drops the connector for ~20 s.
  systemctl --user enable --now argos-tunnel.service >/dev/null 2>&1
else
  echo "NOTE: tunnel not configured yet (see argosd/README.md)."
fi
if [ "$(loginctl show-user "$(id -un)" -p Linger --value)" != yes ]; then
  echo "NOTE: linger is off; run: sudo loginctl enable-linger $(id -un)"
fi
sleep 1
systemctl --user --no-pager --lines=5 status argosd.service | head -12
REMOTE
