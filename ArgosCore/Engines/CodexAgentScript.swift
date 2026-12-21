//
//  CodexAgentScript.swift
//  ArgosCore
//
//  Agente persistente de Codex (`codex exec --json`). Usa la misma carpeta, FIFO, log,
//  vigilante y cerrojos que el de Claude (`PersistentAgentScript`): solo cambia el proceso
//  que lee la FIFO. Codex no tiene un modo de conversación por stdin, así que un script de
//  Argos hace de agente: por cada mensaje lanza un turno (`codex exec`, o `codex exec
//  resume <hilo>` desde el segundo) y deja en el log:
//   - el mensaje del usuario tal cual llegó (es un `user` de Claude: la conversación se
//     reconstruye igual que con `--replay-user-messages`),
//   - los eventos JSONL de Codex (los traduce `AgentProtocol`; las versiones anteriores
//     los ignoran),
//   - un `result` como el de Claude al acabar el turno (el resumen de la oficina y el
//     estado «terminó» salen de ahí),
//  y avisa al despachador de encargos como lo haría el hook `Stop` (o `StopFailure`) de
//  Claude, con el id del agente como sesión.
//
//  El texto del mensaje llega en base64 (`argos_b64`, ver `AgentProtocol`): el script nunca
//  interpreta JSON. Los permisos no se preguntan (Codex sin teclado no puede): el modo del
//  agente se traduce a un sandbox de Codex que nunca da más de lo pedido.
//
//  El script se instala junto a su huella (`runnerRelativePath`) desde el propio comando
//  de lanzamiento: cada versión de la app usa el suyo y no se pisan.
//

import CryptoKit
import Foundation

enum CodexAgentScript {

    /// Cómo actúa Codex sin nadie al teclado (`--sandbox` / `sandbox_mode`).
    enum Sandbox: String, Sendable {
        /// Sin preguntar ni sandbox (`--dangerously-bypass-approvals-and-sandbox`).
        case bypass
        /// Escribe en la carpeta del agente; lo demás, solo lectura.
        case write
        /// Solo lectura.
        case read

        /// Nunca más de lo que permite el modo de Argos: los que preguntan cada acción
        /// (o planifican) quedan en solo lectura.
        init(_ mode: ClaudeAgentCommand.PermissionMode) {
            switch mode {
            case .bypassPermissions: self = .bypass
            case .acceptEdits: self = .write
            case .default, .plan: self = .read
            }
        }
    }

    static let directoryRelativePath = ".config/argos/engines"

    /// Ruta del script, con su huella: un cambio del script es otro archivo.
    static var runnerRelativePath: String {
        let digest = SHA256.hash(data: Data(runner.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return "\(directoryRelativePath)/codex-agent-\(digest).sh"
    }

    /// Escribe el script si aún no está (una línea; no toca stdin).
    static var installCommand: String {
        let path = "\"$HOME/\(runnerRelativePath)\""
        let b64 = Data(runner.utf8).base64EncodedString()
        return "[ -f \(path) ] || { ( umask 077 && mkdir -p \"$HOME/\(directoryRelativePath)\" "
            + "&& printf '%s' '\(b64)' | base64 -d > \(path).$$ ) && mv -f \(path).$$ \(path); } || exit 1"
    }

    /// Lo que `PersistentAgentScript.launch` ejecuta en lugar de claude. Sin claves de API de
    /// OpenAI en el entorno: los encargos van con la sesión de Codex del servidor.
    static func invocation(codexPath: String, agentID: String, sandbox: Sandbox) -> String {
        precondition(PersistentAgentScript.isValidID(agentID), "id de agente no válido")
        return "env -u OPENAI_API_KEY -u CODEX_API_KEY sh \"$HOME/\(runnerRelativePath)\" "
            + "\(agentID) \(ShellQuoting.singleQuoted(codexPath)) \(sandbox.rawValue)"
    }

    /// Instala el script y lanza (o reanuda: el hilo queda en la carpeta del agente) el agente.
    static func launch(
        id: String,
        meta: PersistentAgentMeta,
        codexPath: String,
        hibernation: PersistentAgentHibernation = .standard
    ) throws -> String {
        let sandbox = Sandbox(meta.resolvedPermissionMode)
        return installCommand + "\n" + (try PersistentAgentScript.launch(
            id: id, meta: meta, claudeInvocation: invocation(codexPath: codexPath, agentID: id, sandbox: sandbox),
            hibernation: hibernation
        ))
    }

    /// Mensaje del script cuando una app sin motores le escribe (sin `argos_b64`).
    static let outdatedClientMessage = "Este agente es de Codex: escríbele desde una versión de Argos que tenga motores."

    // MARK: - El script

    /// `codex-agent.sh <id> <codex> <bypass|write|read>`: stdin es la FIFO del agente y
    /// stdout su log. Ver la cabecera.
    static let runner = #"""
    # Argos: agente persistente de Codex. Uso: codex-agent.sh <id> <codex> <bypass|write|read>
    id=$1; codex=$2
    dir="$HOME/\#(PersistentAgentScript.rootRelativePath)/$id"
    dispatch="$HOME/\#(ClaudeTaskScript.scriptRelativePath)"
    case "$3" in
      bypass) first="--dangerously-bypass-approvals-and-sandbox"; again=$first ;;
      write) first="--sandbox workspace-write"; again="-c sandbox_mode=workspace-write" ;;
      *) first="--sandbox read-only"; again="-c sandbox_mode=read-only" ;;
    esac
    # Texto (stdin) como cadena JSON.
    json() {
      tr -d '\000-\010\013-\037' | LC_ALL=C awk 'BEGIN { printf "\"" }
        { s = $0; o = ""
          for (i = 1; i <= length(s); i++) { c = substr(s, i, 1)
            if (c == "\\") o = o "\\\\"; else if (c == "\"") o = o "\\\""; else if (c == "\t") o = o "\\t"; else o = o c }
          if (NR > 1) printf "\\n"; printf "%s", o }
        END { printf "\"" }'
    }
    # Fin de turno como el `result` de Claude. $1 = success|error_during_execution, $2 = texto.
    finish() {
      if [ "$1" = success ]; then e=false; else e=true; fi
      printf '{"type":"result","subtype":"%s","is_error":%s,"result":%s,"session_id":"%s","argos_engine":"codex"}\n' \
        "$1" "$e" "$(printf '%s' "$2" | json)" "$id"
    }
    # Avisa al despachador de encargos, como el hook Stop/StopFailure de Claude.
    notify() {
      [ -f "$dispatch" ] || return 0
      printf '{"session_id":"%s","error":%s}\n' "$id" "$(printf '%s' "$2" | json)" | sh "$dispatch" "$1" "" >/dev/null 2>&1
    }
    while IFS= read -r line; do
      case "$line" in *'"type":"user"'*) ;; *) continue ;; esac
      printf '%s\n' "$line"
      b=$(printf '%s\n' "$line" | sed -n 's/.*"argos_b64":"\([A-Za-z0-9+/=]*\)".*/\1/p')
      if [ -z "$b" ]; then
        m='\#(outdatedClientMessage)'
        finish error_during_execution "$m"; notify failure "$m"; continue
      fi
      printf '%s' "$b" | base64 -d > "$dir/codex.prompt" 2>/dev/null
      th=$(cat "$dir/codex.thread" 2>/dev/null)
      rm -f "$dir/codex.last" "$dir/codex.rc" "$dir/codex.fail"; : > "$dir/codex.turn"
      {
        if [ -n "$th" ]; then
          "$codex" exec resume $again --json --skip-git-repo-check -o "$dir/codex.last" "$th" - < "$dir/codex.prompt" 2>>"$dir/err.log"
        else
          "$codex" exec $first --json --skip-git-repo-check -o "$dir/codex.last" - < "$dir/codex.prompt" 2>>"$dir/err.log"
        fi
        echo $? > "$dir/codex.rc"
      } | while IFS= read -r ev; do
        printf '%s\n' "$ev"
        case "$ev" in
          '{"type":"thread.started"'*)
            t=$(printf '%s\n' "$ev" | sed -n 's/.*"thread_id":"\([A-Za-z0-9-]*\)".*/\1/p')
            [ -n "$t" ] && printf '%s\n' "$t" > "$dir/codex.thread" ;;
          '{"type":"turn.completed"'*) echo ok > "$dir/codex.turn" ;;
          '{"type":"turn.failed"'*|'{"type":"error"'*) printf '%s\n' "$ev" >> "$dir/codex.fail" ;;
        esac
      done
      rc=$(cat "$dir/codex.rc" 2>/dev/null)
      if [ "$rc" = 0 ] && [ -s "$dir/codex.turn" ]; then
        finish success "$(cat "$dir/codex.last" 2>/dev/null)"; notify stop ""
      else
        m=$(sed -n 's/.*"message":"\([^"]*\)".*/\1/p' "$dir/codex.fail" 2>/dev/null | tail -n 1)
        [ -n "$m" ] || m="Codex terminó con el código ${rc:-?}."
        finish error_during_execution "$m"; notify failure "$m"
      fi
      rm -f "$dir/codex.prompt" "$dir/codex.fail"
    done
    """#
}
