//
//  MuseAgentScript.swift
//  ArgosCore
//
//  Agente persistente de Muse Code (`muse exec --json`), como el de Codex: la misma carpeta,
//  FIFO, log y vigilante que el de Claude (`PersistentAgentScript`), y un script de Argos
//  (`EngineAgentRunner`) que por cada mensaje lanza un turno y deja en el log:
//   - el mensaje del usuario tal cual llegó (un `user` de Claude),
//   - de los registros JSONL de Muse, solo los que se pintan (resultados de herramientas y fin
//     del turno), con `"type":"muse"` delante (los traduce `MuseEvents`): Muse escribe decenas de
//     registros internos por turno que no le dicen nada a la conversación,
//   - un `result` como el de Claude al acabar el turno.
//  La sesión de Muse es la del propio agente (su id es un UUID): `--session-id` la crea en el
//  primer turno y la sigue en los demás. El encargo va en un archivo (`--prompt-file`), nunca
//  en la línea de comandos.
//
//  Cada turno trae lo gastado de la cuenta de Meta (`run.usage`, ventana y semana): el script
//  deja el último en `usageRelativePath`, de donde lo leen el reparto automático y Motores
//  (`EngineQuotaScript.museUsed`).
//
//  Permisos sin teclado (nunca más de lo pedido): «sin preguntar», `--yolo`; aceptar ediciones,
//  su aislamiento sin preguntas (`--approval-mode never`; en un servidor donde su aislamiento no
//  arranca, los comandos fallan y Muse lo dice); los demás, además sin escribir (`--disable-write`).
//
//  Formato: `muse` 1.5 (probado el 2026-12-21): cada línea es un registro con `payload_type`
//  (`tool.result`, `run.terminal.completed|failed`, `run.usage`…) y su `payload`.
//

import Foundation

enum MuseAgentScript {

    /// Cómo actúa Muse sin nadie al teclado.
    enum Permissions: String, Sendable {
        case bypass
        case write
        case read

        init(_ mode: ClaudeAgentCommand.PermissionMode) {
            switch mode {
            case .bypassPermissions: self = .bypass
            case .acceptEdits: self = .write
            case .default, .plan: self = .read
            }
        }
    }

    /// Lo último que Muse dijo de su cuota (un registro `run.usage` entero).
    static let usageRelativePath = "\(CodexAgentScript.directoryRelativePath)/muse-usage.json"

    static var runnerRelativePath: String { EngineAgentRunner.relativePath(name: "muse", runner: runner) }

    static var installCommand: String { EngineAgentRunner.installCommand(name: "muse", runner: runner) }

    /// Lo que `PersistentAgentScript.launch` ejecuta en lugar de claude.
    static func invocation(path: String, agentID: String, permissions: Permissions) -> String {
        precondition(PersistentAgentScript.isValidID(agentID), "id de agente no válido")
        return "sh \"$HOME/\(runnerRelativePath)\" \(agentID) \(ShellQuoting.singleQuoted(path)) \(permissions.rawValue)"
    }

    /// Instala el script y lanza (o reanuda: la sesión es la del agente) el agente.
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

    /// `muse-agent.sh <id> <muse> <bypass|write|read>`: stdin es la FIFO del agente y stdout su
    /// log. Ver la cabecera.
    static let runner = #"""
    # Argos: agente persistente de Muse Code. Uso: muse-agent.sh <id> <muse> <bypass|write|read>
    id=$1; muse=$2
    dir="$HOME/\#(PersistentAgentScript.rootRelativePath)/$id"
    dispatch="$HOME/\#(ClaudeTaskScript.scriptRelativePath)"
    usage="$HOME/\#(usageRelativePath)"; mkdir -p "${usage%/*}"
    sid=$(printf '%s' "$id" | tr 'A-F' 'a-f')
    case "$3" in
      bypass) perm=--yolo ;;
      write) perm="--trust-workspace --approval-mode never" ;;
      *) perm="--trust-workspace --approval-mode never --disable-write" ;;
    esac
    \#(EngineAgentRunner.functions(engine: .muse))
    while IFS= read -r line; do
      case "$line" in *'"type":"user"'*) ;; *) continue ;; esac
      printf '%s\n' "$line"
      take "$line" "$dir/muse.prompt" || { outdated; continue; }
      rm -f "$dir/muse.last" "$dir/muse.rc"
      {
        "$muse" exec --json $perm --session-id "$sid" --prompt-file "$dir/muse.prompt" </dev/null 2>>"$dir/err.log"
        echo $? > "$dir/muse.rc"
      } | while IFS= read -r ev; do
        case "$ev" in
          *'"payload_type":"run.usage"'*)
            printf '%s\n' "$ev" > "$usage.$$" && mv -f "$usage.$$" "$usage"
            continue ;;
          *'"payload_type":"run.terminal.'*) printf '%s\n' "$ev" > "$dir/muse.last" ;;
          *'"payload_type":"tool.result"'*) ;;
          *) continue ;;
        esac
        printf '%s\n' "$ev" | sed 's/^{/{"type":"muse",/'
      done
      rc=$(cat "$dir/muse.rc" 2>/dev/null)
      st=$(sed -n 's/.*"payload_type":"run\.terminal\.\([a-z_]*\)".*/\1/p' "$dir/muse.last" 2>/dev/null)
      if [ "$rc" = 0 ] && [ "$st" = completed ]; then
        finish success "$(field "$dir/muse.last" text)"; notify stop '""'
      else
        m=$(field "$dir/muse.last" reason)
        [ -n "$m" ] || m=$(printf '%s' "Muse Code terminó con el código ${rc:-?}." | json)
        finish error_during_execution "$m"; notify failure "$m"
      fi
      rm -f "$dir/muse.prompt"
    done
    """#
}
