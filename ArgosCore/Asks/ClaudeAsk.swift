//
//  ClaudeAsk.swift
//  ArgosCore
//
//  Una pregunta de Claude al usuario (`argos ask`, ver `ClaudeAskCLI`), leída del servidor
//  (lógica pura). El servidor no es de fiar: todo se valida y se recorta al leerlo; lo que
//  no cuadra (id raro, sin pregunta, sin opción por defecto, plazo imposible) se descarta.
//
//  `meta` (clave=valor; las claves desconocidas se ignoran, así una versión más nueva del
//  comando puede añadir claves):
//
//      v=1
//      question=<pregunta>           option=<opción>   (una línea por opción)
//      default=<opción por defecto>  context=<texto breve>
//      created=<epoch>  expires=<epoch>  timeout=<segundos>
//      dir=<carpeta>  pane=<%N>  session=<sesión tmux>  window=<índice>
//      agent=<id de agente persistente>  task=<proyecto>/<encargo>
//
//  Codable para el relé de avisos de una fase posterior (push remoto con la app cerrada).
//

import Foundation

struct ClaudeAsk: Identifiable, Equatable, Hashable, Sendable, Codable {
    let id: String
    let question: String
    /// Vacía: solo respuesta libre.
    let options: [String]
    let defaultOption: String
    let context: String
    /// Hora local en que vence (convertida con el reloj del servidor del mismo sondeo).
    let expiresAt: Date
    let timeoutSeconds: Int
    /// Desde dónde preguntó (carpeta, ventana tmux, agente, encargo).
    let origin: ClaudeOrigin

    var directory: String? { origin.directory }
    var session: String? { origin.session }
    var window: Int? { origin.window }
    var agentID: String? { origin.agentID }

    /// `<epoch>-<8 hex>`, como lo crea el comando.
    static func isValidID(_ id: String) -> Bool {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...12).contains(parts[0].count), parts[1].count == 8 else { return false }
        return parts[0].allSatisfy { $0.isASCII && $0.isNumber }
            && parts[1].allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase }
    }

    /// Lee `meta`. `serverNow` es la hora del servidor en el mismo sondeo; `receivedAt`, la
    /// local al recibirlo.
    init?(id: String, meta: String, serverNow: Int, receivedAt: Date) {
        guard Self.isValidID(id) else { return nil }
        let fields = Self.fields(meta)
        let question = Self.clean(fields.first("question"), max: ClaudeAskCLI.maxQuestion)
        let fallback = Self.clean(fields.first("default"), max: ClaudeAskCLI.maxOption)
        guard !question.isEmpty, !fallback.isEmpty,
              let expires = fields.first("expires").flatMap(Int.init) else { return nil }
        var options: [String] = []
        for raw in fields.all("option") {
            let option = Self.clean(raw, max: ClaudeAskCLI.maxOption)
            guard !option.isEmpty, !options.contains(option), options.count < ClaudeAskCLI.maxOptions else { continue }
            options.append(option)
        }
        if !options.isEmpty, !options.contains(fallback) { options.append(fallback) }
        let remaining = min(max(expires - serverNow, 0), ClaudeAskCLI.maxTimeout)
        self.id = id
        self.question = question
        self.options = options
        self.defaultOption = fallback
        self.context = Self.clean(fields.first("context"), max: ClaudeAskCLI.maxContext)
        self.expiresAt = receivedAt.addingTimeInterval(TimeInterval(remaining))
        let timeout = fields.first("timeout").flatMap(Int.init) ?? ClaudeAskCLI.defaultTimeout
        self.timeoutSeconds = min(max(timeout, ClaudeAskCLI.minTimeout), ClaudeAskCLI.maxTimeout)
        self.origin = ClaudeOrigin(fields)
    }

    /// Segundos que faltan para que venza (0 si ya venció).
    func remainingSeconds(now: Date = Date()) -> Int {
        max(0, Int(expiresAt.timeIntervalSince(now).rounded(.up)))
    }

    /// Lo que se ve de una pregunta en un sitio estrecho (notificación, fila).
    var shortQuestion: String {
        question.count > 160 ? String(question.prefix(159)) + "…" : question
    }

    // MARK: - Lectura

    struct Fields {
        fileprivate var values: [(String, String)]
        func first(_ key: String) -> String? { values.first { $0.0 == key }?.1 }
        func all(_ key: String) -> [String] { values.filter { $0.0 == key }.map(\.1) }
    }

    /// `clave=valor` por línea; como mucho 64 líneas (un `meta` gigante no cuela).
    static func fields(_ text: String) -> Fields {
        var values: [(String, String)] = []
        for line in text.split(whereSeparator: \.isNewline).prefix(64) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            values.append((String(line[..<equals]), String(line[line.index(after: equals)...])))
        }
        return Fields(values: values)
    }

    /// Sin caracteres de control, espacios recortados y como mucho `max` caracteres.
    /// Como el `clean` del script: controles a espacio; fuera los invisibles (Cf: bidi, ancho
    /// cero, ZWJ, BOM…; Zl y Zp: U+2028/2029) y el carácter de reemplazo (UTF-8 cortado a
    /// medias por el script); solo se recortan espacios ASCII, como allí.
    static func clean(_ raw: String?, max: Int) -> String {
        guard let raw else { return "" }
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .format, .lineSeparator, .paragraphSeparator: continue
            case .control: scalars.append(" ")
            default: if scalar != "\u{FFFD}" { scalars.append(scalar) }
            }
        }
        var text = Substring(String(scalars))
        while text.first == " " { text.removeFirst() }
        while text.last == " " { text.removeLast() }
        return text.count > max ? String(text.prefix(max)) : String(text)
    }

}

/// Qué pasó al responder.
enum ClaudeAskAnswerOutcome: String, Equatable, Sendable {
    /// Respuesta entregada: Claude la leerá enseguida.
    case delivered = "ARGOS_ASK_OK"
    /// Alguien respondió antes (otro dispositivo).
    case alreadyAnswered = "ARGOS_ASK_ANSWERED"
    /// Venció el plazo: Claude siguió con la opción por defecto.
    case expired = "ARGOS_ASK_EXPIRED"
    /// La pregunta ya no está en el servidor.
    case gone = "ARGOS_ASK_GONE"

    /// Primera línea reconocible de la salida del comando.
    static func parse(_ output: String) -> ClaudeAskAnswerOutcome? {
        output.split(whereSeparator: \.isNewline).lazy
            .compactMap { ClaudeAskAnswerOutcome(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
            .first
    }

    /// Para la interfaz (`nil`: no hace falta decir nada).
    var message: String? {
        switch self {
        case .delivered: return nil
        case .alreadyAnswered: return String(localized: "Ya se había respondido desde otro dispositivo.")
        case .expired: return String(localized: "Llegó tarde: venció el plazo y Claude siguió con la opción por defecto.")
        case .gone: return String(localized: "La pregunta ya no está en el servidor.")
        }
    }
}
