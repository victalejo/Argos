//
//  ClaudeAssistScript.swift
//  ArgosCore
//
//  Una pregunta corta a Claude en el servidor para las ayudas de Argos («¿Qué pasó aquí?»,
//  lenguaje natural a comando y «Ordenar con Claude» en la bandeja). Lógica pura: el script
//  remoto, lo que se le manda por stdin y la lectura de su salida.
//
//  Como el revisor de encargos (`ClaudeTaskReviewScript`), `claude -p` corre AISLADO:
//  - desde una carpeta temporal vacía propia (nunca el repo: sus hooks, MCP o CLAUDE.md),
//    solo con la configuración del usuario, sin hooks (`disableAllHooks`), sin servidores
//    MCP y sin sesión guardada;
//  - SIN herramientas (`--tools ""`, `dontAsk` y la lista de prohibidas): solo responde texto;
//  - con la suscripción del usuario (`env -u ANTHROPIC_API_KEY`; el token, si lo hay, va
//    en la primera línea de stdin) y `haiku` por defecto, por velocidad;
//  - el texto va por stdin con su tamaño delante (nunca en la línea de órdenes), con tope
//    de entrada y de salida, y con plazo (vigilante `sleep` + `kill`: no hay `timeout`).
//  Si el CLI no acepta esas opciones (versión vieja), un segundo intento en modo `plan`
//  sin `--tools`/`--settings`: nunca se amplía lo que puede ejecutar.
//

import Foundation

enum ClaudeAssistScript {

    /// Modelo por defecto: rápido y de sobra para estas respuestas cortas.
    static let defaultModel = "haiku"
    /// Marcador del código de salida (lo último de la salida).
    static let exitMarker = "ARGOS_AS_EXIT:"
    /// Bytes del prompt como máximo (el script rechaza más).
    static let maxInputBytes = 64_000
    /// Bytes de la respuesta que se devuelven como máximo.
    static let maxOutputBytes = 32_000
    /// Plazo para recibir el prompt por stdin.
    static let readSeconds = 20
    /// Plazo de cada intento de `claude` por defecto.
    static let defaultSeconds = 60

    /// Códigos propios del script (además de los de `claude` y 124 = plazo vencido).
    enum Code {
        static let timeout = 124
        static let badInput = 65
        static let shortInput = 66
        static let noTemp = 70
    }

    /// Herramientas que nunca se le dejan (por si el CLI ignora `--tools ""`).
    static let forbiddenTools = "Bash,Edit,Write,MultiEdit,NotebookEdit,WebFetch,WebSearch,Task,Read,Grep,Glob,LS"

    /// `true` si `model` es un alias o nombre de modelo razonable (va al script).
    static func isValidModel(_ model: String) -> Bool {
        !model.isEmpty && model.count <= 64
            && model.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_") }
    }

    /// Script remoto (sin envolver en `sh -c`: lo envuelve `runAgentExec`). Stdin: la línea
    /// del token (vacía = credencial de `claude login`), una línea con los bytes del prompt
    /// y el prompt.
    static func command(claudePath: String, model: String = defaultModel, seconds: Int = defaultSeconds) -> String {
        let chosen = isValidModel(model) ? model : defaultModel
        let secs = max(5, min(seconds, 600))
        let claude = ShellQuoting.singleQuoted(claudePath)
        let common = "-p --model \(chosen) --strict-mcp-config --mcp-config '{\"mcpServers\":{}}' "
            + "--disallowedTools \(forbiddenTools) --no-session-persistence --output-format text"
        let isolated = "env -u CLAUDECODE -u TMUX -u TMUX_PANE -u ANTHROPIC_API_KEY \(claude)"
        return #"""
        IFS= read -r ARGOS_OAUTH; [ -n "$ARGOS_OAUTH" ] && export CLAUDE_CODE_OAUTH_TOKEN="$ARGOS_OAUTH"; unset ARGOS_OAUTH
        fin() { printf '\n%s%s\n' '\#(exitMarker)' "$1"; exit 0; }
        IFS= read -r n
        case "$n" in ''|*[!0-9]*) fin \#(Code.badInput) ;; esac
        [ "$n" -gt 0 ] && [ "$n" -le \#(maxInputBytes) ] || fin \#(Code.badInput)
        d=$(mktemp -d "${TMPDIR:-/tmp}/argos-assist.XXXXXX" 2>/dev/null) || fin \#(Code.noTemp)
        [ -n "$d" ] && [ -d "$d" ] || fin \#(Code.noTemp)
        trap 'rm -rf "$d"' EXIT
        trap 'rm -rf "$d"; exit 1' HUP INT TERM
        # Corre el resto con plazo $1 (s), stdin del descriptor 4 y salida en $2. Vencido: 124.
        lim() {
          ls=$1; lo=$2; shift 2
          rm -f "$d/expired"
          "$@" <&4 > "$lo" 2>> "$d/err" &
          lp=$!
          ( sleep "$ls"; : > "$d/expired"; kill -TERM "$lp" 2>/dev/null; sleep 2; kill -KILL "$lp" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
          lw=$!
          wait "$lp"; lr=$?
          kill "$lw" 2>/dev/null
          [ -f "$d/expired" ] && return 124
          return $lr
        }
        exec 4<&0
        lim \#(readSeconds) "$d/in" head -c "$n" || fin \#(Code.shortInput)
        [ "$(wc -c < "$d/in" | tr -d ' ')" = "$n" ] || fin \#(Code.shortInput)
        cd "$d" || fin \#(Code.noTemp)
        exec 4< "$d/in"
        lim \#(secs) "$d/out" \#(isolated) \#(common) --permission-mode dontAsk --tools "" --setting-sources user --settings '{"disableAllHooks":true}'
        rc=$?
        if [ "$rc" != 0 ] && [ "$rc" != 124 ]; then
          exec 4< "$d/in"
          : > "$d/err"
          lim \#(secs) "$d/out" \#(isolated) \#(common) --permission-mode plan
          rc=$?
        fi
        if [ "$rc" = 0 ]; then head -c \#(maxOutputBytes) "$d/out"; else tail -c 600 "$d/err" 2>/dev/null; fi
        fin "$rc"
        """#
    }

    /// Lo que se manda por stdin: la línea del token, los bytes del prompt y el prompt
    /// (recortado a `maxInputBytes` sin partir un carácter).
    static func stdinPayload(oauthToken: String?, prompt: String) -> [UInt8] {
        let body = Array(clipUTF8(prompt, maxBytes: maxInputBytes).utf8)
        return ClaudeAgentCommand.tokenLine(oauthToken) + Array("\(body.count)\n".utf8) + body
    }

    /// Recorta `text` a `maxBytes` de UTF-8 por un límite de carácter.
    static func clipUTF8(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var result = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            guard used + size <= maxBytes else { break }
            result.append(character)
            used += size
        }
        return result
    }

    /// Respuesta de Claude a partir de la salida del script.
    static func parse(_ output: String) -> Result<String, ClaudeAssistError> {
        guard let range = output.range(of: exitMarker, options: .backwards) else { return .failure(.noResponse) }
        let code = Int(output[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        let text = String(output[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        switch code {
        case 0:
            return text.isEmpty ? .failure(.empty) : .success(text)
        case Code.timeout:
            return .failure(.timeout)
        case Code.badInput, Code.shortInput:
            return .failure(.badInput)
        default:
            let detail = text.isEmpty ? String(localized: "claude terminó con código \(String(code)).") : String(text.suffix(600))
            return .failure(.failed(detail))
        }
    }
}

/// Fallos de las ayudas con Claude, con mensajes para la interfaz.
enum ClaudeAssistError: LocalizedError, Equatable {
    case disabled
    case notInstalled
    case noResponse
    case timeout
    case badInput
    case empty
    case failed(String)
    /// La respuesta no tenía la forma pedida.
    case unreadable

    var errorDescription: String? {
        switch self {
        case .disabled: return String(localized: "Las ayudas con Claude están desactivadas en Ajustes.")
        case .notInstalled: return String(localized: "Claude Code no está instalado en el servidor.")
        case .noResponse: return String(localized: "Claude no respondió (la conexión se cortó).")
        case .timeout: return String(localized: "Claude tardó demasiado en responder.")
        case .badInput: return String(localized: "No se pudo enviar el texto a Claude.")
        case .empty: return String(localized: "Claude no devolvió ninguna respuesta.")
        case .failed(let detail): return detail
        case .unreadable: return String(localized: "La respuesta de Claude no se pudo leer.")
        }
    }
}
