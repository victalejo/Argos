//
//  WorkHubScript.swift
//  ArgosCore
//
//  `argos-hub`, el central del log de trabajo de Argos 3.0. Vive en UN servidor del usuario y
//  corre con SU usuario (desde la versión 2): las claves de los nodos entran en su
//  `authorized_keys` con este script como comando forzado y `restrict`, así que con ellas no hay
//  shell, ni túneles, ni sftp. Sus datos van en `~/.config/argos/hub`, aparte del log del
//  nodo de esa misma cuenta. Los nodos llaman al central (`argos-work sync`); el central nunca
//  llama a nadie. Lo monta `WorkHubSetup.installScript`, sin root. La versión 1 usaba una
//  cuenta propia (`argos-hub`, script de root en /usr/local/lib/argos) y guardaba en `work/`:
//  esa cuenta los sigue leyendo ahí.
//

import Foundation

enum WorkHubScript {

    static let version = "argos-hub 2"
    /// Dónde se instala, relativo al `HOME` del usuario del central.
    static let relativeInstallPath = ".config/argos/bin/argos-hub"

    /// Línea de `authorized_keys` del central para un nodo: `hubPath` es la ruta absoluta del
    /// script en el central. `nil` si el nombre, la clave o la ruta no son seguros (van a un
    /// archivo que interpreta sshd).
    static func authorizedKeyLine(node: String, publicKey: String, hubPath: String) -> String? {
        guard isValidNode(node), isSafePath(hubPath) else { return nil }
        let parts = publicKey.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "ssh-ed25519",
              parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) })
        else { return nil }
        return "restrict,command=\"\(hubPath) \(node)\" ssh-ed25519 \(parts[1]) argos-node:\(node)"
    }

    /// Ruta absoluta sin nada que sshd o el shell interpreten: `[A-Za-z0-9._/+-]`, hasta 512.
    static func isSafePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), (2...512).contains(path.utf8.count), !path.contains("/../"), !path.hasSuffix("/..") else {
            return false
        }
        return path.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "/")
                || byte == UInt8(ascii: "+") || byte == UInt8(ascii: "-")
        }
    }

    /// `[A-Za-z0-9._-]`, hasta 64, sin empezar por `-`.
    static func isValidNode(_ node: String) -> Bool {
        guard (1...64).contains(node.utf8.count), !node.hasPrefix("-") else { return false }
        return node.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-")
        }
    }

    static let source = #"""
#!/bin/sh
# argos-hub 2
# Central del log de trabajo de Argos 3.0. Corre como comando forzado de las claves de los
# nodos en ~/.ssh/authorized_keys del usuario del central, una linea por nodo:
#   restrict,command="$HOME/.config/argos/bin/argos-hub <nodo>" ssh-ed25519 AAAA... argos-node:<nodo>
# `restrict` quita pty, reenvios de puertos, agente, X11 y ~/.ssh/rc: esas claves solo pueden
# ejecutar este script. El verbo llega en SSH_ORIGINAL_COMMAND:
#   ping               -> ARGOS_HUB_PONG <version> <ultimo seq>
#   push               stdin: "<aaaa-mm>/<ulid> <json>" por linea
#                      -> ARGOS_HUB_PUSHED <nuevos> <duplicados> <rechazados>
#   pull <cursor> [n]  -> "E <seq> <aaaa-mm>/<ulid> <json>" por evento y
#                         ARGOS_HUB_CURSOR <seq> <epoca>; ARGOS_HUB_RESET <total> si el cursor
#                         no existe. La epoca cambia si el central se rehace desde cero: el
#                         nodo que vea otra vuelve a subirlo todo.
# Los eventos son inmutables: una ruta que ya existe es un duplicado y no se pisa. El central
# solo comprueba tamano, ruta y forma de una linea; quien lee valida el JSON.
set -u
set -f
umask 077
LC_ALL=C
export LC_ALL

VERSION=2
MAX_LINE=65536
MAX_PUSH=1048576
MAX_PULL=500
# Aparte del log del nodo de esta misma cuenta. La version 1 corria en una cuenta propia
# (argos-hub) y guardaba en work/: ahi siguen sus datos.
W=$HOME/.config/argos/hub
[ "$(id -un 2>/dev/null)" = argos-hub ] && W=$HOME/.config/argos/work
EV=$W/events
HUB=$W/hub
tmp=
held=

cleanup() {
  [ -n "$tmp" ] && rm -f -- "$tmp"
  [ -n "$held" ] && rmdir "$HUB/lock" 2>/dev/null
  return 0
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

audit() {
  if [ -n "$(find "$HUB/audit.log" -size +1024k 2>/dev/null)" ]; then mv -f "$HUB/audit.log" "$HUB/audit.log.1"; fi
  printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${node:-?}" "$1" >> "$HUB/audit.log" 2>/dev/null
}
fail() { code=$1; shift; printf 'ARGOS_HUB_ERROR %s\n' "$*" >&2; audit "error $*"; exit "$code"; }

node=${1:-}
mkdir -p "$EV" "$HUB" || exit 1
case $node in ''|-*|*[!A-Za-z0-9._-]*) node=; fail 64 'nombre de nodo no valido en authorized_keys' ;; esac
[ -f "$W/v" ] || printf '%s\n' "$VERSION" > "$W/v"
[ -f "$HUB/index" ] || : > "$HUB/index"
if [ ! -s "$HUB/epoch" ]; then
  { date +%s; od -An -N8 -tx1 /dev/urandom 2>/dev/null; } | tr -cd '0-9a-f' | head -c 32 > "$HUB/epoch"
fi
epoch=$(tr -cd '0-9a-f' < "$HUB/epoch")

last_seq() { cat "$HUB/seq" 2>/dev/null || awk 'END { print NR }' "$HUB/index"; }

# Cerrojo con mkdir (portatil); uno de hace mas de 10 minutos se da por muerto.
lock() {
  n=0
  until mkdir "$HUB/lock" 2>/dev/null; do
    if [ -n "$(find "$HUB/lock" -prune -mmin +10 2>/dev/null)" ]; then rmdir "$HUB/lock" 2>/dev/null; continue; fi
    n=$((n + 1))
    [ "$n" -lt 30 ] || fail 75 'el central esta ocupado'
    sleep 1
  done
  held=1
}

cmd_ping() {
  [ $# -eq 0 ] || fail 64 'ping no lleva argumentos'
  printf 'ARGOS_HUB_PONG %s %s\n' "$VERSION" "$(last_seq)"
  audit ping
}

cmd_push() {
  [ $# -eq 0 ] || fail 64 'push no lleva argumentos'
  tmp=$(mktemp "$HUB/push.XXXXXX") || fail 1 'sin archivo temporal'
  head -c "$((MAX_PUSH + 1))" > "$tmp"
  [ "$(wc -c < "$tmp")" -le "$MAX_PUSH" ] || fail 65 "envio de mas de $MAX_PUSH bytes"
  lock
  seq=$(last_seq)
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  new=0 dup=0 bad=0
  tab=$(printf '\t')
  while IFS= read -r line || [ -n "$line" ]; do
    path=${line%% *}
    json=${line#* }
    id=${path#*/}
    if [ "$path" = "$line" ] || [ "${#line}" -gt "$MAX_LINE" ]; then bad=$((bad + 1)); continue; fi
    case $path in [0-9][0-9][0-9][0-9]-[01][0-9]/*) ;; *) bad=$((bad + 1)); continue ;; esac
    case $id in ''|*[!0-9A-HJKMNP-TV-Z]*) bad=$((bad + 1)); continue ;; esac
    [ "${#id}" -eq 26 ] || { bad=$((bad + 1)); continue; }
    case $json in '{'*'}') ;; *) bad=$((bad + 1)); continue ;; esac
    case $json in *"$tab"*) bad=$((bad + 1)); continue ;; esac
    if printf '%s' "$json" | grep -q '[[:cntrl:]]'; then bad=$((bad + 1)); continue; fi
    f=$EV/$path.json
    if [ -e "$f" ]; then dup=$((dup + 1)); continue; fi
    mkdir -p "${f%/*}" || fail 1 'no se pudo crear la carpeta del evento'
    printf '%s\n' "$json" > "$f.tmp" && mv -f "$f.tmp" "$f" || fail 1 'no se pudo escribir el evento'
    seq=$((seq + 1))
    printf '%s\t%s\t%s\t%s\n' "$seq" "$path" "$node" "$now" >> "$HUB/index"
    printf '%s\n' "$seq" > "$HUB/seq"
    new=$((new + 1))
  done < "$tmp"
  printf 'ARGOS_HUB_PUSHED %s %s %s\n' "$new" "$dup" "$bad"
  audit "push new=$new dup=$dup bad=$bad"
}

cmd_pull() {
  [ $# -ge 1 ] && [ $# -le 2 ] || fail 64 'uso: pull <cursor> [max]'
  cur=$1
  max=${2:-$MAX_PULL}
  case $cur in ''|*[!0-9]*) fail 64 'cursor no valido' ;; esac
  case $max in ''|*[!0-9]*) fail 64 'max no valido' ;; esac
  { [ "$max" -ge 1 ] && [ "$max" -le "$MAX_PULL" ]; } || max=$MAX_PULL
  lock
  total=$(last_seq)
  if [ "$cur" -gt "$total" ]; then
    printf 'ARGOS_HUB_RESET %s\n' "$total"
    audit "pull reset $cur>$total"
    return 0
  fi
  awk -F '\t' -v c="$cur" -v m="$max" -v ev="$EV" '
    $1 + 0 > c + 0 {
      f = ev "/" $2 ".json"
      if ((getline line < f) > 0) { print "E " $1 " " $2 " " line; sent++ }
      close(f)
      last = $1
      if (++n >= m) exit
    }
    END { print "ARGOS_HUB_CURSOR " (last == "" ? c : last) " " ep }' ep="$epoch" "$HUB/index"
  audit "pull from=$cur"
}

cmd=${SSH_ORIGINAL_COMMAND:-}
case $cmd in *[!a-z0-9\ ]*) fail 64 'solo se permiten ping, push y pull' ;; esac
# shellcheck disable=SC2086 # se parte a proposito; sin globbing (set -f)
set -- $cmd
verb=${1:-}
[ $# -gt 0 ] && shift
case $verb in
  ping) cmd_ping "$@" ;;
  push) cmd_push "$@" ;;
  pull) cmd_pull "$@" ;;
  *) fail 64 'solo se permiten ping, push y pull' ;;
esac

"""#
}
