//
//  CommandWatchDone.swift
//  ArgosCore
//
//  Un aviso de «Avísame cuando termine» ya terminado (lógica pura): el `.done` que escribe
//  `watch.sh` en `~/.config/argos/watch/`, leído por el sondeo único. Lo comparten Swift y
//  Kotlin (golden `command-watch-done`):
//
//      argos-watch 1
//      id=<8–32 hex>
//      reason=done|closed|timeout
//      exit=<código, o vacío si no se sabe>
//      session=<sesión de tmux>
//      window=<índice>
//      command=<orden, sin controles y recortada>
//      started=<epoch>
//      finished=<epoch>
//
//  El servidor no es de fiar: se valida el id, los números y el motivo, y el texto se
//  sanea (controles, marcas bidi) y se recorta. Claves desconocidas se ignoran (formato
//  aditivo); una versión mayor que la que se entiende se descarta.
//

import Foundation

struct CommandWatchDone: Equatable, Hashable, Sendable, Identifiable {

    enum Reason: String, Sendable {
        /// El comando terminó.
        case done
        /// El panel o la ventana se cerró antes.
        case closed
        /// Pasó el plazo máximo y el vigilante se fue.
        case timeout
    }

    let id: String
    let reason: Reason
    /// Código de salida (solo con la integración de shell).
    let exitCode: Int?
    let session: String
    let window: Int?
    /// La orden tal cual llegó (saneada); para mostrarla, `title`.
    let command: String
    let started: Date?
    let finished: Date

    static let formatVersion = 1
    static let maxTextLength = 300

    var duration: TimeInterval? {
        guard let started else { return nil }
        let seconds = finished.timeIntervalSince(started)
        return seconds >= 0 ? seconds : nil
    }

    /// Terminó con un código distinto de 0.
    var failed: Bool { reason == .done && (exitCode ?? 0) != 0 }

    /// Resumen corto y seguro de la orden: `npm run build`, `pytest`…
    var title: String { CommandWatchText.summary(of: command) }

    // MARK: - Parser

    /// Avisos de la sección `watches` del sondeo (`@@watch <id>` y el archivo debajo).
    /// Un mismo id repetido cuenta una vez.
    static func parse(pollLines lines: [String]) -> [CommandWatchDone] {
        var result: [CommandWatchDone] = []
        var seen = Set<String>()
        var currentID: String?
        var body: [String] = []
        func flush() {
            if let currentID, let done = CommandWatchDone(text: body.joined(separator: "\n"), expectedID: currentID),
               seen.insert(done.id).inserted {
                result.append(done)
            }
            body = []
        }
        for line in lines {
            if line.hasPrefix("@@watch ") {
                flush()
                currentID = String(line.dropFirst("@@watch ".count)).trimmingCharacters(in: .whitespaces)
            } else if currentID != nil {
                body.append(line)
            }
        }
        flush()
        return result
    }

    /// Un `.done`. `expectedID`: el id del nombre del archivo (debe coincidir).
    init?(text: String, expectedID: String? = nil) {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard let header = lines.first?.split(separator: " "), header.count == 2, header[0] == "argos-watch",
              let version = Int(header[1]), version >= 1, version <= Self.formatVersion
        else { return nil }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let equal = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equal])
            if fields[key] == nil { fields[key] = String(line[line.index(after: equal)...]) }
        }
        guard let id = fields["id"], Self.isValidID(id), expectedID.map({ $0 == id }) ?? true,
              let reason = fields["reason"].flatMap(Reason.init(rawValue:)),
              let finished = fields["finished"].flatMap(Self.epoch)
        else { return nil }
        self.id = id
        self.reason = reason
        self.exitCode = fields["exit"].flatMap(Self.exitCode)
        self.session = CommandWatchText.clean(fields["session"] ?? "", limit: 200)
        self.window = fields["window"].flatMap { Int($0) }.flatMap { $0 >= 0 && $0 < 100_000 ? $0 : nil }
        self.command = CommandWatchText.clean(fields["command"] ?? "", limit: Self.maxTextLength)
        self.started = fields["started"].flatMap(Self.epoch).flatMap { $0 <= finished ? $0 : nil }
        self.finished = finished
    }

    init(
        id: String, reason: Reason, exitCode: Int?, session: String, window: Int?, command: String,
        started: Date?, finished: Date
    ) {
        self.id = id
        self.reason = reason
        self.exitCode = exitCode
        self.session = session
        self.window = window
        self.command = command
        self.started = started
        self.finished = finished
    }

    /// El `.done` tal como lo escribe `watch.sh` (golden de paridad y pruebas).
    var encoded: String {
        let epoch: (Date?) -> String = { $0.map { String(Int($0.timeIntervalSince1970)) } ?? "" }
        return [
            "argos-watch \(Self.formatVersion)",
            "id=\(id)",
            "reason=\(reason.rawValue)",
            "exit=\(exitCode.map(String.init) ?? "")",
            "session=\(session)",
            "window=\(window.map(String.init) ?? "")",
            "command=\(command)",
            "started=\(epoch(started))",
            "finished=\(epoch(finished))",
        ].joined(separator: "\n") + "\n"
    }

    /// 8 a 32 cifras hexadecimales en minúscula (lo que genera la app o `watch.sh`).
    static func isValidID(_ text: String) -> Bool {
        (8...32).contains(text.count) && text.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// Un id nuevo para armar un vigilante.
    static func newID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16).description
    }

    private static func epoch(_ text: String) -> Date? {
        guard text.count <= 12, let value = Int(text), value > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(value))
    }

    /// `$?` de un shell: 0…255 (un número mayor o negativo no es un código).
    private static func exitCode(_ text: String) -> Int? {
        guard text.count <= 3, let value = Int(text), (0...255).contains(value) else { return nil }
        return value
    }
}

/// Saneado y resumen del texto que llega del servidor (lógica pura).
enum CommandWatchText {

    /// Marcas bidi e invisibles que permiten disfrazar un texto (U+202E…). Se conserva el
    /// ZWJ (emojis compuestos).
    private static let bidi: Set<UInt32> = [
        0x061C, 0x200B, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
        0x2066, 0x2067, 0x2068, 0x2069, 0xFEFF,
    ]

    /// Sin controles ni marcas bidi, espacios seguidos en uno y como mucho `limit` caracteres.
    static func clean(_ text: String, limit: Int) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = false
        for scalar in text.unicodeScalars {
            if bidi.contains(scalar.value) { continue }
            let isSpace = scalar.properties.generalCategory == .control || scalar.properties.isWhitespace
            if isSpace {
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
            } else {
                scalars.append(scalar)
                lastWasSpace = false
            }
        }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespaces)
        return cleaned.count > limit ? String(cleaned.prefix(limit)) : cleaned
    }

    /// Lo que se enseña de una orden: el programa (sin ruta) y sus primeras palabras hasta
    /// la primera opción o valor que podría llevar un secreto (`-p…`, `X=…`, rutas, comillas).
    /// `TOKEN=x make build` → `make build`; `mysql -psecreto db` → `mysql`.
    static func summary(of command: String, maxWords: Int = 3, maxLength: Int = 60) -> String {
        var words = command.split(separator: " ").map(String.init)
        while let first = words.first, isAssignment(first) { words.removeFirst() }
        guard let program = words.first else { return "" }
        var kept = [(program as NSString).lastPathComponent]
        for word in words.dropFirst() {
            guard kept.count < maxWords, isPlainWord(word) else { break }
            kept.append(word)
        }
        let text = kept.joined(separator: " ")
        return text.count > maxLength ? String(text.prefix(maxLength - 1)) + "…" : text
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let equal = word.firstIndex(of: "="), equal != word.startIndex else { return false }
        return word[..<equal].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// Una suborden corriente (`run`, `build`, `test:unit`), no una opción ni un valor.
    private static func isPlainWord(_ word: String) -> Bool {
        guard let first = word.first, first.isLetter, word.count <= 24 else { return false }
        return word.allSatisfy { $0.isLetter || $0.isNumber || "-_:.".contains($0) }
    }
}
