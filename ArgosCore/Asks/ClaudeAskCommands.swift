//
//  ClaudeAskCommands.swift
//  ArgosCore
//
//  Lo que la app ejecuta en el servidor para las preguntas de Claude (comandos puros):
//  - la sección `asks` del sondeo agrupado (`WorkspacePollCommand`): preguntas pendientes
//    con alguien esperando;
//  - responder una: escribe `answer` con `ln` (atómico; si ya existe, respondió otro o
//    venció) y dice qué pasó.
//

import Foundation

enum ClaudeAskCommands {

    /// Como mucho tantas preguntas por servidor y vuelta.
    static let maxListed = 20
    private static let asksDir = "$HOME/\(ClaudeAskCLI.asksRelativePath)"

    /// `now <epoch>` y una línea `ask <id> <meta en base64>` por pregunta sin `answer` y con
    /// `alive` renovado hace menos de 3 min (el comando sigue esperando).
    static let pollCommand: String =
        "b=\"\(asksDir)\"; printf 'now %s\\n' \"$(date +%s)\"; n=0; "
        + "for d in \"$b\"/*/; do d=${d%/}; i=${d##*/}; "
        + "case \"$i\" in *[!0-9a-f-]*|'') continue ;; esac; "
        + "[ -f \"$d/meta\" ] && [ ! -e \"$d/answer\" ] || continue; "
        + "[ -n \"$(find \"$d/alive\" -mmin -3 2>/dev/null)\" ] || continue; "
        + "n=$((n + 1)); [ \"$n\" -gt \(maxListed) ] && break; "
        + "printf 'ask %s %s\\n' \"$i\" \"$(head -c 8192 \"$d/meta\" | base64 | tr -d '\\n')\"; done"

    /// Preguntas de la sección `asks` (`nil` si no trae la hora del servidor: llegó rota).
    static func parse(_ lines: [String], receivedAt: Date = Date()) -> [ClaudeAsk]? {
        guard let first = lines.first(where: { $0.hasPrefix("now ") }),
              let serverNow = Int(first.dropFirst(4).trimmingCharacters(in: .whitespaces)) else { return nil }
        var asks: [ClaudeAsk] = []
        for line in lines where line.hasPrefix("ask ") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 3, let data = Data(base64Encoded: String(parts[2])) else { continue }
            let meta = String(decoding: data.prefix(8192), as: UTF8.self)
            guard let ask = ClaudeAsk(id: String(parts[1]), meta: meta, serverNow: serverNow, receivedAt: receivedAt),
                  !asks.contains(where: { $0.id == ask.id }) else { continue }
            asks.append(ask)
            if asks.count == maxListed { break }
        }
        return asks.sorted { ($0.id.count, $0.id) < ($1.id.count, $1.id) }
    }

    /// Texto de una respuesta tal como se guarda (una línea, recortada). Vacía: no vale.
    static func sanitizedAnswer(_ text: String) -> String {
        ClaudeAsk.clean(text, max: ClaudeAskCLI.maxAnswer)
    }

    /// Responde la pregunta `id`. Imprime un `ClaudeAskAnswerOutcome`. El texto viaja en
    /// base64 (nunca se interpreta en el shell). `nil` si el id o la respuesta no valen.
    static func answerCommand(id: String, text: String, device: String) -> String? {
        let answer = sanitizedAnswer(text)
        guard ClaudeAsk.isValidID(id), !answer.isEmpty else { return nil }
        let body = "device=\(ClaudeAsk.clean(device, max: 100))\ntext=\(answer)\n"
        let b64 = Data(body.utf8).base64EncodedString()
        let ok = ClaudeAskAnswerOutcome.delivered.rawValue
        let answered = ClaudeAskAnswerOutcome.alreadyAnswered.rawValue
        let expired = ClaudeAskAnswerOutcome.expired.rawValue
        let gone = ClaudeAskAnswerOutcome.gone.rawValue
        return [
            "umask 077; d=\"\(asksDir)/\(id)\"",
            "[ -f \"$d/meta\" ] || { echo \(gone); exit 0; }",
            // Ya hay respuesta: del plazo vencido o de otro dispositivo.
            "held() { if [ \"$(sed -n 's/^by=//p' \"$d/answer\" | head -n 1)\" = timeout ]; then echo \(expired); else echo \(answered); fi; }",
            "[ -e \"$d/answer\" ] && { held; exit 0; }",
            "e=$(sed -n 's/^expires=//p' \"$d/meta\" | head -n 1); case \"$e\" in ''|*[!0-9]*) e=0 ;; esac",
            "[ \"$(date +%s)\" -lt \"$e\" ] || { echo \(expired); exit 0; }",
            "t=\"$d/answer.app.$$\"",
            "{ printf 'v=1\\nby=user\\nat=%s\\n' \"$(date +%s)\"; printf '%s' '\(b64)' | base64 -d; } > \"$t\" || { rm -f \"$t\"; exit 1; }",
            "if ln \"$t\" \"$d/answer\" 2>/dev/null; then rm -f \"$t\"; echo \(ok); else rm -f \"$t\"; held; fi",
        ].joined(separator: "\n")
    }
}
