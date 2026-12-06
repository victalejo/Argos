//
//  DictationScript.swift
//  ArgosCore
//
//  Script POSIX que reformula un dictado con `claude -p` en el servidor (lógica pura: solo
//  texto). La app sube la entrada (`DictationBrief.input`) a un archivo privado de /tmp
//  —el dictado nunca va en la línea de comandos— y lo ejecuta con la ruta como argumento;
//  el script la lee, la borra y responde `ARGOS_DICT_OK` + el texto, o
//  `ARGOS_DICT_FAIL <motivo>`. Mismas garantías que el revisor automático: carpeta vacía y
//  propia (nunca un repo), solo la configuración del usuario, sin servidores MCP, sin
//  sesión guardada y SIN herramientas (`--tools ""`), con plazo.
//

import Foundation

enum DictationScript {

    static let processName = "argos-dictation"
    /// Modelo rápido y alias de reserva si el CLI del servidor no lo conoce.
    static let model = "claude-haiku-5-5"
    static let fallbackModel = "haiku"

    static let source = #"""
    # argos-dictation 1: reformula un dictado como encargo (Argos). Uso: argos-dictation <entrada>
    in=$1
    secs=${ARGOS_DICT_SECONDS:-\#(DictationBrief.timeoutSeconds)}
    out=
    nd=
    cleanup() { [ -n "$in" ] && rm -f -- "$in"; [ -n "$out" ] && rm -f "$out" "$out.err" "$out.expired"; [ -n "$nd" ] && rm -rf "$nd"; }
    trap cleanup EXIT
    trap 'exit 1' INT TERM HUP
    fail() { printf 'ARGOS_DICT_FAIL %s\n' "$1"; exit 0; }
    # Solo archivos normales creados por la app en /tmp (nunca un enlace ni otra ruta).
    case $in in /tmp/argos-dictation-*) ;; *) in=; fail ruta ;; esac
    [ -f "$in" ] && [ ! -L "$in" ] || fail entrada
    c=
    for k in "$(command -v claude 2>/dev/null)" "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" \
             "$HOME/.claude/bin/claude" "$HOME/bin/claude" /usr/local/bin/claude /opt/homebrew/bin/claude /usr/bin/claude; do
      case "$k" in /*) [ -x "$k" ] && { c=$k; break; } ;; esac
    done
    [ -n "$c" ] || fail no-claude
    nd=$(mktemp -d "${TMPDIR:-/tmp}/argos-dictation.XXXXXX" 2>/dev/null)
    [ -n "$nd" ] && [ -d "$nd" ] || fail error
    out="$nd/out"
    for m in \#(model) \#(fallbackModel); do
      rm -f "$out.expired"
      ( cd "$nd" && exec env -u CLAUDECODE -u TMUX -u TMUX_PANE "$c" -p --model "$m" --permission-mode dontAsk \
          --setting-sources user --strict-mcp-config --mcp-config '{"mcpServers":{}}' --tools "" \
          --no-session-persistence --output-format text < "$in" > "$out" 2> "$out.err" ) &
      cpid=$!
      ( sleep "$secs"; : > "$out.expired"; kill -TERM "$cpid" 2>/dev/null; sleep 3; kill -KILL "$cpid" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
      wpid=$!
      wait "$cpid"; rc=$?
      kill "$wpid" 2>/dev/null
      [ -f "$out.expired" ] && fail timeout
      [ "$rc" = 0 ] && break
    done
    [ "$rc" = 0 ] || fail error
    [ -s "$out" ] || fail vacio
    printf 'ARGOS_DICT_OK\n'
    head -c 65536 "$out"
    printf '\n'
    exit 0
    """#

    /// Comando que ejecuta el script sobre la entrada ya subida a `inputPath`.
    static func command(inputPath: String) -> String {
        [ShellQuoting.posixShell(source), processName, ShellQuoting.singleQuoted(inputPath)].joined(separator: " ")
    }
}

extension RemoteUpload {
    /// Entrada del reformulador: nombre aleatorio y, como toda subida, exclusiva y 0600.
    static func dictationPath(now: Date = Date()) -> String {
        "/tmp/argos-dictation-\(Int(now.timeIntervalSince1970 * 1000))-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
    }
}
