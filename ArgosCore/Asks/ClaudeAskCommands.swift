//
//  ClaudeAskCommands.swift
//  ArgosCore
//
//  Lo que la app ejecuta en el servidor para las preguntas de Claude (comandos puros):
//  - la sección `asks` del sondeo agrupado (`WorkspacePollCommand`): deja el latido `.hb`
//    (para que `argos ask` sepa si alguna app mira el servidor), las preguntas pendientes
//    con alguien esperando y las respondidas en las últimas 24 h (para avisar de las
//    respuestas que no se hicieron desde Argos);
//  - responder una: escribe `answer` con `ln` (atómico; si ya existe, respondió otro o
//    venció) y dice qué pasó.
//

import Foundation

/// Una respuesta ya escrita en el servidor (para comprobar de dónde vino).
struct ClaudeAskAnswerRecord: Equatable, Hashable, Sendable {
    let id: String
    let question: String
    let text: String
    /// `user` (la app o alguien que se hace pasar por ella) o `timeout`.
    let by: String
    /// `argos-app` si la escribió Argos; `argos-cli` si la del plazo.
    let via: String
    /// Dispositivo de Argos que dice haberla escrito.
    let device: String

    init?(id: String, contents: String) {
        guard ClaudeAsk.isValidID(id) else { return nil }
        let fields = ClaudeAsk.fields(contents)
        self.id = id
        self.by = ClaudeAsk.clean(fields.first("by"), max: 20)
        self.via = ClaudeAsk.clean(fields.first("via"), max: 40)
        self.device = PortForwardServerFiles.safeID(ClaudeAsk.clean(fields.first("device"), max: 100))
        self.text = ClaudeAsk.clean(fields.first("text"), max: 200)
        self.question = ClaudeAsk.clean(fields.first("question"), max: 160)
    }

    /// ¿Hay que avisar de que esta respuesta no salió de Argos? Las del plazo no cuentan; una
    /// sin `via=argos-app`, o que dice venir de ESTE dispositivo sin que este la enviara, sí.
    /// (Quien escriba `answer` imitando a la app con otro dispositivo no se detecta: ver
    /// `ClaudeAskCLI`.)
    func isSuspicious(thisDevice: String, sentByThisDevice: Set<String>) -> Bool {
        guard by == "user" else { return false }
        if via != ClaudeAskCommands.appVia { return true }
        return device == PortForwardServerFiles.safeID(thisDevice) && !sentByThisDevice.contains(id)
    }
}

enum ClaudeAskCommands {

    /// Como mucho tantas preguntas por servidor y vuelta.
    static let maxListed = 20
    static let appVia = "argos-app"
    private static let asksDir = "$HOME/\(ClaudeAskCLI.asksRelativePath)"

    /// `now <epoch>`, `ask <id> <meta en base64>` por pregunta sin `answer` y con `alive`
    /// renovado hace menos de 3 min, y `answered <id> <answer + question en base64>` por las
    /// respondidas en las últimas 24 h.
    static let pollCommand: String = [
        "b=\"\(asksDir)\"; mkdir -p \"$b\" 2>/dev/null; : > \"$b/.hb\" 2>/dev/null; ",
        "printf 'now %s\\n' \"$(date +%s)\"; n=0; a=0; ",
        "for d in \"$b\"/*/; do d=${d%/}; i=${d##*/}; ",
        "case \"$i\" in *[!0-9a-f-]*|'') continue ;; esac; [ -f \"$d/meta\" ] || continue; ",
        "if [ -f \"$d/answer\" ]; then ",
        "[ -n \"$(find \"$d/answer\" -mmin -1440 2>/dev/null)\" ] || continue; a=$((a + 1)); [ \"$a\" -gt \(maxListed) ] && continue; ",
        "printf 'answered %s %s\\n' \"$i\" \"$({ head -c 4096 \"$d/answer\"; sed -n 's/^question=/question=/p' \"$d/meta\" | head -n 1; } | base64 | tr -d '\\n')\"; continue; fi; ",
        "[ -n \"$(find \"$d/alive\" -mmin -3 2>/dev/null)\" ] || continue; ",
        "n=$((n + 1)); [ \"$n\" -gt \(maxListed) ] && continue; ",
        "printf 'ask %s %s\\n' \"$i\" \"$(head -c 8192 \"$d/meta\" | base64 | tr -d '\\n')\"; done",
    ].joined()

    private static func serverNow(_ lines: [String]) -> Int? {
        guard let first = lines.first(where: { $0.hasPrefix("now ") }) else { return nil }
        return Int(first.dropFirst(4).trimmingCharacters(in: .whitespaces))
    }

    private static func decoded(_ line: String, prefix: String, maxBytes: Int) -> (id: String, text: String)? {
        guard line.hasPrefix(prefix + " ") else { return nil }
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3, let data = Data(base64Encoded: String(parts[2])) else { return nil }
        return (String(parts[1]), String(decoding: data.prefix(maxBytes), as: UTF8.self))
    }

    /// Preguntas de la sección `asks`, la más reciente primero (`nil` si no trae la hora del
    /// servidor: llegó rota).
    static func parse(_ lines: [String], receivedAt: Date = Date()) -> [ClaudeAsk]? {
        guard let serverNow = serverNow(lines) else { return nil }
        var asks: [ClaudeAsk] = []
        for line in lines {
            guard let entry = decoded(line, prefix: "ask", maxBytes: 8192),
                  let ask = ClaudeAsk(id: entry.id, meta: entry.text, serverNow: serverNow, receivedAt: receivedAt),
                  !asks.contains(where: { $0.id == ask.id }) else { continue }
            asks.append(ask)
            if asks.count == maxListed { break }
        }
        return asks.sorted { ($0.id.count, $0.id) > ($1.id.count, $1.id) }
    }

    /// Respuestas de las últimas 24 h (`nil` si la sección llegó rota).
    static func parseAnswered(_ lines: [String]) -> [ClaudeAskAnswerRecord]? {
        guard serverNow(lines) != nil else { return nil }
        let records = lines.compactMap { line -> ClaudeAskAnswerRecord? in
            guard let entry = decoded(line, prefix: "answered", maxBytes: 8192) else { return nil }
            return ClaudeAskAnswerRecord(id: entry.id, contents: entry.text)
        }
        return Array(records.prefix(maxListed))
    }

    /// Texto de una respuesta tal como se guarda (una línea, recortada). Vacía: no vale.
    static func sanitizedAnswer(_ text: String) -> String {
        ClaudeAsk.clean(text, max: ClaudeAskCLI.maxAnswer)
    }

    /// Responde la pregunta `id`. Imprime un `ClaudeAskAnswerOutcome`. El texto viaja en
    /// base64 (nunca se interpreta en el shell). `nil` si el id o la respuesta no valen.
    static func answerCommand(id: String, text: String, deviceID: String, deviceName: String) -> String? {
        let answer = sanitizedAnswer(text)
        guard ClaudeAsk.isValidID(id), !answer.isEmpty else { return nil }
        let body = "via=\(appVia)\ndevice=\(PortForwardServerFiles.safeID(deviceID))\n"
            + "device_name=\(ClaudeAsk.clean(deviceName, max: 100))\ntext=\(answer)\n"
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
