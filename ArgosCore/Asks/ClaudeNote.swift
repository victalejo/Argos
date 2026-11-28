//
//  ClaudeNote.swift
//  ArgosCore
//
//  Un aviso de Claude al usuario (`argos notify`, ver `ClaudeAskCLI`), leído del servidor
//  (lógica pura). `~/.config/argos/notify/<id>.msg` (clave=valor; claves desconocidas se
//  ignoran) y, si ya se leyó desde algún dispositivo, `<id>.read`:
//
//      v=1
//      kind=notice|show|more  (show: archivos en `<id>.d/`; more: los que pasaron del tope)
//      file=<1.png><TAB><bytes><TAB><nombre original>   (show; compare=1: antes y después)
//      level=normal|urgent  downgraded=0|1  count=<n, en more>
//      title=<título>  text=<texto>
//      created=<epoch>  project=<clave>  name=<proyecto>
//      dir=…  pane=…  session=…  window=…  agent=…  task=…   (ver ClaudeOrigin)
//
//  El tope (3 urgentes por hora y 20 avisos al día por proyecto) lo aplica el script en el
//  servidor: Claude no puede saltárselo. La app solo lo lee.
//

import Foundation

struct ClaudeNote: Identifiable, Equatable, Hashable, Sendable, Codable {
    enum Level: String, Sendable, Codable {
        case normal, urgent
    }

    let id: String
    let level: Level
    /// Aviso que agrupa los que pasaron del tope del día (`count` de ellos).
    let isGroup: Bool
    let count: Int
    /// Bajó de urgente a normal por el tope horario.
    let wasDowngraded: Bool
    let title: String
    let text: String
    let projectName: String
    let createdAt: Date
    let origin: ClaudeOrigin
    /// Clave del proyecto en el servidor (8 hex; para el tope de la app).
    let projectKey: String
    /// Archivos de `argos show` (vacío en un aviso de texto).
    let attachments: [ClaudeNoteAttachment]
    /// `argos show --compare`: dos imágenes, antes y después.
    let isCompare: Bool

    static let maxText = 300
    static let maxTitle = 80

    var isShow: Bool { !attachments.isEmpty }

    init?(id: String, contents: String, serverNow: Int, receivedAt: Date) {
        guard ClaudeAsk.isValidID(id) else { return nil }
        let fields = ClaudeAsk.fields(contents)
        let text = ClaudeAsk.clean(fields.first("text"), max: Self.maxText)
        guard !text.isEmpty, let created = fields.first("created").flatMap(Int.init) else { return nil }
        let kind = fields.first("kind")
        guard kind == "notice" || kind == "more" || kind == "show" else { return nil }
        let attachments = kind == "show" ? ClaudeNoteAttachment.parse(fields.all("file")) : []
        // Un `show` sin archivos válidos no se puede enseñar: se descarta.
        if kind == "show", attachments.isEmpty { return nil }
        self.id = id
        self.isGroup = kind == "more"
        self.level = isGroup ? .normal : (fields.first("level").flatMap(Level.init(rawValue:)) ?? .normal)
        self.count = isGroup ? min(max(fields.first("count").flatMap(Int.init) ?? 1, 1), 100_000) : 1
        self.wasDowngraded = fields.first("downgraded") == "1"
        self.title = ClaudeAsk.clean(fields.first("title"), max: Self.maxTitle)
        self.text = text
        self.projectName = ClaudeAsk.clean(fields.first("name"), max: 80)
        // Nunca en el futuro (reloj del servidor adelantado o dato falso).
        let age = max(serverNow - created, 0)
        self.createdAt = receivedAt.addingTimeInterval(-TimeInterval(min(age, 30 * 86_400)))
        self.origin = ClaudeOrigin(fields)
        let key = fields.first("project") ?? ""
        self.projectKey = key.count == 8 && key.allSatisfy(\.isHexDigit) ? key : ""
        self.attachments = attachments
        self.isCompare = fields.first("compare") == "1" && attachments.count == 2
    }

    /// Lo que se enseña como texto principal.
    var summary: String {
        if isGroup {
            let name = projectName.isEmpty ? String(localized: "este proyecto") : projectName
            return String(localized: "\(count) avisos más de \(name) · el último: \(text)")
        }
        return title.isEmpty ? text : "\(title): \(text)"
    }

    /// Para avisar otra vez de un grupo que creció.
    var noticeKey: String { "\(id)#\(count)" }
}

/// Un archivo de `argos show`, ya copiado por el script a `notify/<id>.d/<name>`.
struct ClaudeNoteAttachment: Equatable, Hashable, Sendable, Codable {
    /// `1.png`, `2.pdf`… (lo único que la app lee del servidor).
    let name: String
    let size: Int
    /// Nombre original, solo para enseñarlo.
    let originalName: String

    /// Lo que la app acepta leer (también lo comprueba el script).
    static let maxBytes = 20 * 1024 * 1024
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"]
    static let allowedExtensions: Set<String> = imageExtensions.union(
        ["pdf", "txt", "md", "log", "csv", "json", "mov", "mp4"]
    )

    var fileExtension: String { String(name.split(separator: ".").last ?? "") }
    var isImage: Bool { Self.imageExtensions.contains(fileExtension) }

    /// `<n>.<ext>`: un dígito o dos y una extensión permitida; nada de rutas.
    static func isValidName(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[0].allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return false
        }
        return allowedExtensions.contains(String(parts[1]))
    }

    /// Líneas `file=` (como mucho 2, sin repetir y de tamaño razonable).
    static func parse(_ values: [String]) -> [ClaudeNoteAttachment] {
        var result: [ClaudeNoteAttachment] = []
        for value in values.prefix(4) {
            let parts = value.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, isValidName(parts[0]), let size = Int(parts[1]), (0...maxBytes).contains(size),
                  !result.contains(where: { $0.name == parts[0] }) else { continue }
            let original = ClaudeAsk.clean(parts.count > 2 ? parts[2] : parts[0], max: 120)
            result.append(ClaudeNoteAttachment(name: parts[0], size: size, originalName: original.isEmpty ? parts[0] : original))
            if result.count == 2 { break }
        }
        return result
    }

    /// Ruta en el servidor relativa al HOME (SFTP parte de allí) y su carpeta raíz.
    static func remotePaths(noteID: String, name: String) -> (path: String, root: String)? {
        guard ClaudeAsk.isValidID(noteID), isValidName(name) else { return nil }
        let root = "\(ClaudeNoteCommands.relativePath)/\(noteID).d"
        return ("\(root)/\(name)", root)
    }
}

enum ClaudeNoteCommands {

    static let relativePath = ".config/argos/notify"
    static let maxListed = 100
    private static let dir = "$HOME/\(relativePath)"

    /// `now <epoch>` y `notice <id> <archivo en base64>` por aviso sin leer.
    static let pollCommand: String = [
        "b=\"\(dir)\"; printf 'now %s\\n' \"$(date +%s)\"; n=0; ",
        "for f in \"$b\"/*.msg; do [ -f \"$f\" ] || continue; i=${f##*/}; i=${i%.msg}; ",
        "case \"$i\" in *[!0-9a-f-]*|'') continue ;; esac; ",
        "[ -e \"$b/$i.read\" ] && continue; ",
        "n=$((n + 1)); [ \"$n\" -gt \(maxListed) ] && break; ",
        "printf 'notice %s %s\\n' \"$i\" \"$(head -c 4096 \"$f\" | base64 | tr -d '\\n')\"; done",
    ].joined()

    static func parse(_ lines: [String], receivedAt: Date = Date()) -> [ClaudeNote]? {
        guard let first = lines.first(where: { $0.hasPrefix("now ") }),
              let serverNow = Int(first.dropFirst(4).trimmingCharacters(in: .whitespaces)) else { return nil }
        var notes: [ClaudeNote] = []
        for line in lines where line.hasPrefix("notice ") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 3, let data = Data(base64Encoded: String(parts[2])) else { continue }
            let contents = String(decoding: data.prefix(4096), as: UTF8.self)
            guard let note = ClaudeNote(id: String(parts[1]), contents: contents, serverNow: serverNow, receivedAt: receivedAt),
                  !notes.contains(where: { $0.id == note.id }) else { continue }
            notes.append(note)
            if notes.count == maxListed { break }
        }
        return notes.sorted { $0.createdAt > $1.createdAt }
    }

    /// Marca como leídos (archivo `<id>.read` en el servidor: Mac e iPhone quedan en
    /// sintonía). Solo ids válidos; `nil` si no queda ninguno.
    static func markReadCommand(ids: [String]) -> String? {
        let valid = Array(Set(ids.filter(ClaudeAsk.isValidID))).sorted()
        guard !valid.isEmpty else { return nil }
        let files = valid.map { "\"$b/\($0).read\"" }.joined(separator: " ")
        return "umask 077; b=\"\(dir)\"; [ -d \"$b\" ] || exit 0; touch \(files) && echo ARGOS_NOTE_READ"
    }
}
