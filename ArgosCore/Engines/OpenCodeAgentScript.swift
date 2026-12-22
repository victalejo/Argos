//
//  OpenCodeAgentScript.swift
//  ArgosCore
//
//  Agente persistente de OpenCode (`opencode run --format json`), como el de Codex: la misma
//  carpeta, FIFO, log y vigilante que el de Claude (`PersistentAgentScript`), y un script de
//  Argos (`EngineAgentRunner`) que por cada mensaje lanza un turno y deja en el log:
//   - el mensaje del usuario tal cual llegó (un `user` de Claude),
//   - los eventos JSONL de OpenCode con el tipo cambiado a `opencode.<tipo>` (los traduce
//     `OpenCodeEvents`; así no se confunden con los de Claude ni con el `error` de Codex),
//   - un `result` como el de Claude al acabar el turno.
//  El primer turno crea la sesión de OpenCode; su id (`sessionID`) queda en la carpeta del
//  agente y los siguientes siguen en ella (`--session`).
//
//  El encargo llega a OpenCode por stdin, nunca en la línea de comandos. OpenCode sin teclado
//  no puede preguntar ni tiene aislamiento, y sus permisos de configuración no se respetan en
//  `run`: «sin preguntar» le da todo (`--auto`); cualquier otro modo, su agente `plan`, que
//  solo lee. Nunca más de lo pedido.
//
//  Formato: `opencode` 2.6 (probado el 2026-12-21): una línea por evento con `type`
//  (`step_start`, `tool_use`, `text`, `step_finish`, `error`), `sessionID` y `part`.
//

import Foundation

enum OpenCodeAgentScript {

    /// Modelo de los encargos: el plan de MiniMax de OpenCode.
    static let defaultModel = "minimax-coding-plan/MiniMax-M4"

    /// Lo que OpenCode puede hacer sin nadie al teclado.
    enum Permissions: String, Sendable {
        /// Todo, sin preguntar (`--auto`).
        case bypass
        /// Solo leer (agente `plan`).
        case read

        init(_ mode: ClaudeAgentCommand.PermissionMode) {
            self = mode == .bypassPermissions ? .bypass : .read
        }
    }

    static var runnerRelativePath: String { EngineAgentRunner.relativePath(name: "opencode", runner: runner) }

    static var installCommand: String { EngineAgentRunner.installCommand(name: "opencode", runner: runner) }

    /// Lo que `PersistentAgentScript.launch` ejecuta en lugar de claude.
    static func invocation(path: String, agentID: String, permissions: Permissions, model: String = defaultModel) -> String {
        precondition(PersistentAgentScript.isValidID(agentID), "id de agente no válido")
        return "sh \"$HOME/\(runnerRelativePath)\" \(agentID) \(ShellQuoting.singleQuoted(path)) "
            + "\(permissions.rawValue) \(ShellQuoting.singleQuoted(model))"
    }

    /// Instala el script y lanza (o reanuda: la sesión queda en la carpeta del agente) el agente.
    static func launch(
        id: String,
        meta: PersistentAgentMeta,
        path: String,
        hibernation: PersistentAgentHibernation = .standard
    ) throws -> String {
        let permissions = Permissions(meta.resolvedPermissionMode)
        return installCommand + "\n" + (try PersistentAgentScript.launch(
            id: id, meta: meta, claudeInvocation: invocation(path: path, agentID: id, permissions: permissions),
            hibernation: hibernation
        ))
    }

    // MARK: - El script

    /// `opencode-agent.sh <id> <opencode> <bypass|read> <modelo>`: stdin es la FIFO del agente y
    /// stdout su log. Ver la cabecera.
    static let runner = #"""
    # Argos: agente persistente de OpenCode. Uso: opencode-agent.sh <id> <opencode> <bypass|read> <modelo>
    id=$1; oc=$2; model=$4
    dir="$HOME/\#(PersistentAgentScript.rootRelativePath)/$id"
    dispatch="$HOME/\#(ClaudeTaskScript.scriptRelativePath)"
    if [ "$3" = bypass ]; then perm=--auto; else perm="--agent plan"; fi
    \#(EngineAgentRunner.functions(engine: .opencode))
    while IFS= read -r line; do
      case "$line" in *'"type":"user"'*) ;; *) continue ;; esac
      printf '%s\n' "$line"
      take "$line" "$dir/opencode.prompt" || { outdated; continue; }
      s=$(sed -n '1{/^ses_[A-Za-z0-9]*$/p;}' "$dir/opencode.session" 2>/dev/null)
      rm -f "$dir/opencode.last" "$dir/opencode.rc" "$dir/opencode.fail"
      {
        if [ -n "$s" ]; then
          "$oc" run --format json $perm -m "$model" --session "$s" < "$dir/opencode.prompt" 2>>"$dir/err.log"
        else
          "$oc" run --format json $perm -m "$model" < "$dir/opencode.prompt" 2>>"$dir/err.log"
        fi
        echo $? > "$dir/opencode.rc"
      } | while IFS= read -r ev; do
        case "$ev" in '{"type":"'*) ;; *) continue ;; esac
        printf '%s\n' "$ev" | sed 's/^{"type":"/{"type":"opencode./'
        if [ ! -s "$dir/opencode.session" ]; then
          t=$(printf '%s\n' "$ev" | sed -n 's/.*"sessionID":"\(ses_[A-Za-z0-9]*\)".*/\1/p')
          [ -n "$t" ] && printf '%s\n' "$t" > "$dir/opencode.session"
        fi
        case "$ev" in
          '{"type":"text"'*) printf '%s\n' "$ev" > "$dir/opencode.last" ;;
          '{"type":"error"'*) printf '%s\n' "$ev" >> "$dir/opencode.fail" ;;
        esac
      done
      rc=$(cat "$dir/opencode.rc" 2>/dev/null)
      if [ "$rc" = 0 ] && [ ! -s "$dir/opencode.fail" ]; then
        finish success "$(field "$dir/opencode.last" text)"; notify stop '""'
      else
        m=$(field "$dir/opencode.fail" message)
        [ -n "$m" ] || m=$(printf '%s' "OpenCode terminó con el código ${rc:-?}." | json)
        finish error_during_execution "$m"; notify failure "$m"
      fi
      rm -f "$dir/opencode.prompt" "$dir/opencode.fail"
    done
    """#
}
