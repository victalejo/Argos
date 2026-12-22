//
//  EngineAgentRunner.swift
//  ArgosCore
//
//  Lo común a los agentes persistentes de OpenCode y Muse Code (`OpenCodeAgentScript`,
//  `MuseAgentScript`), hechos como el de Codex (`CodexAgentScript`): un script de Argos lee la
//  FIFO del agente y, por cada mensaje, lanza un turno del CLI sin teclado. Aquí están su
//  instalación (con huella, como el de Codex), el lanzador de cada motor y las funciones de
//  shell que comparten: el texto a cadena JSON, el `result` de fin de turno y el aviso al
//  despachador de encargos (como el hook `Stop` o `StopFailure` de Claude).
//
//  Esos scripts nunca interpretan JSON: el mensaje llega en base64 (`argos_b64`) y del CLI solo
//  copian cadenas JSON tal cual (`field`), sin deshacer sus escapes.
//

import CryptoKit
import Foundation

enum EngineAgentRunner {

    /// Ruta del script de un motor, con su huella: un cambio del script es otro archivo.
    static func relativePath(name: String, runner: String) -> String {
        let digest = SHA256.hash(data: Data(runner.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return "\(CodexAgentScript.directoryRelativePath)/\(name)-agent-\(digest).sh"
    }

    /// Escribe el script si aún no está (una línea; no toca stdin).
    static func installCommand(name: String, runner: String) -> String {
        let path = "\"$HOME/\(relativePath(name: name, runner: runner))\""
        let b64 = Data(runner.utf8).base64EncodedString()
        return "[ -f \(path) ] || { ( umask 077 && mkdir -p \"$HOME/\(CodexAgentScript.directoryRelativePath)\" "
            + "&& printf '%s' '\(b64)' | base64 -d > \(path).$$ ) && mv -f \(path).$$ \(path); } || exit 1"
    }

    /// El lanzador del agente de un motor que no es Claude, con el binario de ese motor; `nil`
    /// para Claude, que se lanza con su invocación de siempre (`ClaudeAgentCommand`).
    static func launch(
        engine: AgentEngine,
        id: String,
        meta: PersistentAgentMeta,
        path: String,
        hibernation: PersistentAgentHibernation = .standard
    ) throws -> String? {
        switch engine {
        case .claude:
            return nil
        case .codex:
            return try CodexAgentScript.launch(id: id, meta: meta, codexPath: path, hibernation: hibernation)
        case .opencode:
            return try OpenCodeAgentScript.launch(id: id, meta: meta, path: path, hibernation: hibernation)
        case .muse:
            return try MuseAgentScript.launch(id: id, meta: meta, path: path, hibernation: hibernation)
        }
    }

    /// Mensaje del script cuando una app sin motores le escribe (sin `argos_b64`).
    static func outdatedClientMessage(_ engine: AgentEngine) -> String {
        "Este agente es de \(engine.title): escríbele desde una versión de Argos que lo conozca."
    }

    /// Funciones de shell de los scripts (`$id` y `$dispatch` ya definidos):
    /// - `json`: el texto de stdin como cadena JSON.
    /// - `field <archivo> <clave>`: la última cadena `"clave":"…"` del archivo, tal cual (con sus
    ///   comillas y escapes); nada si no hay.
    /// - `take <línea> <archivo>`: deja en el archivo el texto del mensaje (`argos_b64`); falla
    ///   si la línea no lo trae (una app sin motores).
    /// - `finish <success|error_during_execution> <cadena JSON>`: fin de turno como el `result`
    ///   de Claude (el resumen de la oficina y el estado «terminó» salen de ahí).
    /// - `notify <stop|failure> <cadena JSON>`: avisa al despachador de encargos.
    static func functions(engine: AgentEngine) -> String {
        #"""
        json() {
          tr -d '\000-\010\013-\037' | LC_ALL=C awk 'BEGIN { printf "\"" }
            { s = $0; o = ""
              for (i = 1; i <= length(s); i++) { c = substr(s, i, 1)
                if (c == "\\") o = o "\\\\"; else if (c == "\"") o = o "\\\""; else if (c == "\t") o = o "\\t"; else o = o c }
              if (NR > 1) printf "\\n"; printf "%s", o }
            END { printf "\"" }'
        }
        field() {
          [ -f "$1" ] || return 0
          LC_ALL=C sed -nE 's/.*"'"$2"'":("([^"\\]|\\.)*").*/\1/p' "$1" 2>/dev/null | tail -n 1
        }
        take() {
          b=$(printf '%s\n' "$1" | sed -n 's/.*"argos_b64":"\([A-Za-z0-9+/=]*\)".*/\1/p')
          [ -n "$b" ] && printf '%s' "$b" | base64 -d > "$2" 2>/dev/null
        }
        finish() {
          if [ "$1" = success ]; then e=false; else e=true; fi
          fr=$2; [ -n "$fr" ] || fr='""'
          printf '{"type":"result","subtype":"%s","is_error":%s,"result":%s,"session_id":"%s","argos_engine":"\#(engine.rawValue)"}\n' \
            "$1" "$e" "$fr" "$id"
        }
        notify() {
          [ -f "$dispatch" ] || return 0
          nr=$2; [ -n "$nr" ] || nr='""'
          printf '{"session_id":"%s","error":%s}\n' "$id" "$nr" | sh "$dispatch" "$1" "" >/dev/null 2>&1
        }
        outdated() {
          m=$(printf '%s' '\#(outdatedClientMessage(engine))' | json)
          finish error_during_execution "$m"; notify failure "$m"
        }
        """#
    }
}
