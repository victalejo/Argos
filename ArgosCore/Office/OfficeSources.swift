//
//  OfficeSources.swift
//  ArgosCore
//
//  Fuentes de la oficina (Argos 3.0, fase 2): qué chats de WhatsApp escucha cada proyecto, qué
//  correos de Gmail son suyos (remitentes o dominios y etiquetas), qué reuniones de Google Meet
//  son suyas (asistentes o palabras del título; fase 7) y cómo se describe cada proyecto para
//  la Recepción. Viven en el central, en
//  `~/.config/argos/office/sources.json` del usuario del servidor, que lee
//  `argos-office-fetch`. Lo escriben el Mac y el iPhone/iPad: se conserva lo que no se
//  entiende (claves, chats y proyectos de versiones más nuevas) y solo se reemplaza el
//  archivo si sigue siendo el que se leyó. Un chat puede escucharse para varios proyectos (la
//  misma persona o grupo habla de varios): `project` es el principal, el que leen las
//  versiones anteriores, y `projects` (aditivo) la lista entera; la Recepción elige el de
//  cada propuesta.
//

import Foundation

struct OfficeSources: Equatable, Sendable {

    struct Chat: Hashable, Sendable {
        var id: String
        var name: String
        /// Proyectos para los que se escucha, el principal primero. Nunca vacía.
        var projects: [UUID]
    }

    struct Project: Hashable, Sendable {
        var name: String
        var node: String
        var about: String
        var mail = Mail()
        var meet = Meet()
    }

    /// Correos de Gmail del proyecto: de o para estos remitentes, o con estas etiquetas.
    struct Mail: Hashable, Sendable {
        /// Direcciones (`persona@cliente.com`) o dominios (`@cliente.com`), en minúsculas.
        var senders: [String] = []
        var labels: [String] = []

        var isEmpty: Bool { senders.isEmpty && labels.isEmpty }
    }

    /// Reuniones de Google Meet del proyecto: con alguno de estos asistentes o con estas palabras
    /// en el título.
    struct Meet: Hashable, Sendable {
        /// Direcciones (`persona@cliente.com`) o dominios (`@cliente.com`), en minúsculas.
        var attendees: [String] = []
        /// Palabras o frases del título (sin distinguir mayúsculas).
        var titles: [String] = []

        var isEmpty: Bool { attendees.isEmpty && titles.isEmpty }
    }

    static let relativePath = "\(OfficeReception.directory)/sources.json"
    static let aboutLimit = 2000
    static let nameLimit = 120

    var session: String
    private(set) var chats: [Chat]
    private(set) var projects: [UUID: Project]
    /// Documento tal como se leyó: lo que no se entiende se escribe igual.
    private var raw: [String: JSONValue]

    init(session: String = "default") {
        self.session = session
        chats = []
        projects = [:]
        raw = [:]
    }

    /// Lee el documento; uno ilegible o vacío cuenta como vacío.
    init(json: String) {
        self.init()
        guard let data = json.data(using: .utf8),
              case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return }
        raw = object
        if case .object(let whatsapp)? = object["whatsapp"] {
            if let value = whatsapp["session"]?.stringValue, !value.isEmpty { session = value }
            if case .array(let list)? = whatsapp["chats"] {
                for chat in list.compactMap(Self.chat) {
                    // Un chat repetido suma sus proyectos al primero.
                    if let index = chats.firstIndex(where: { $0.id == chat.id }) {
                        chats[index].projects += chat.projects.filter { !chats[index].projects.contains($0) }
                    } else {
                        chats.append(chat)
                    }
                }
            }
        }
        if case .object(let list)? = object["projects"] {
            for (key, value) in list {
                guard let id = UUID(uuidString: key), let name = value["name"]?.stringValue, !name.isEmpty else { continue }
                projects[id] = Project(name: name, node: value["node"]?.stringValue ?? "", about: value["about"]?.stringValue ?? "",
                                       mail: Self.mail(value["mail"]), meet: Self.meet(value["meet"]))
            }
        }
    }

    /// Lo leído pasa por las mismas reglas que lo escrito (también va a una búsqueda de Gmail).
    private static func mail(_ value: JSONValue?) -> Mail {
        func list(_ key: String) -> [String] {
            guard case .array(let items)? = value?[key] else { return [] }
            return items.compactMap(\.stringValue)
        }
        return Mail(senders: OfficeMailRules.senders(list("senders").joined(separator: "\n")).valid,
                    labels: OfficeMailRules.labels(list("labels").joined(separator: "\n")).valid)
    }

    /// Las reuniones leídas pasan por las mismas reglas que las escritas.
    private static func meet(_ value: JSONValue?) -> Meet {
        func list(_ key: String) -> [String] {
            guard case .array(let items)? = value?[key] else { return [] }
            return items.compactMap(\.stringValue)
        }
        return Meet(attendees: OfficeMeetRules.attendees(list("attendees").joined(separator: "\n")).valid,
                    titles: OfficeMeetRules.titles(list("titles").joined(separator: "\n")).valid)
    }

    /// `project` manda: si `projects` no lo contiene, lo cambió una versión que solo entiende
    /// `project` (que mueve el chat de proyecto), y la lista vieja ya no vale.
    private static func chat(_ value: JSONValue) -> Chat? {
        guard let id = value["id"]?.stringValue, !id.isEmpty,
              let project = value["project"]?.stringValue.flatMap(UUID.init(uuidString:))
        else { return nil }
        var projects = [project]
        if case .array(let list)? = value["projects"] {
            let more = list.compactMap { $0.stringValue.flatMap(UUID.init(uuidString:)) }
            if more.contains(project) {
                for other in more where !projects.contains(other) { projects.append(other) }
            }
        }
        return Chat(id: id, name: value["name"]?.stringValue ?? "", projects: projects)
    }

    func chats(for project: UUID) -> [Chat] {
        chats.filter { $0.projects.contains(project) }
    }

    /// Para qué proyectos escucha ya un chat (el principal primero).
    func projects(listening chatID: String) -> [UUID] {
        chats.first { $0.id == chatID }?.projects ?? []
    }

    /// Fija la descripción, los chats, el correo y las reuniones de un proyecto. Los demás
    /// proyectos de cada chat no cambian. Un proyecto sin chats, correo, reuniones ni descripción
    /// deja de aparecer.
    mutating func set(project: WorkTask.ProjectRef, about: String, chats selected: [WhatsAppChat], mail: Mail = Mail(),
                      meet: Meet = Meet()) {
        let ids = Set(selected.map(\.id))
        for index in chats.indices where !ids.contains(chats[index].id) {
            chats[index].projects.removeAll { $0 == project.id }
        }
        chats.removeAll { $0.projects.isEmpty }
        for chat in selected {
            addChat(id: chat.id, name: chat.name, project: project.id)
        }
        let about = String(about.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.aboutLimit))
        if selected.isEmpty && about.isEmpty && mail.isEmpty && meet.isEmpty {
            projects[project.id] = nil
        } else {
            projects[project.id] = Project(name: String(project.name.prefix(Self.nameLimit)), node: project.node, about: about,
                                           mail: mail, meet: meet)
        }
    }

    /// Pone un chat a escuchar también para un proyecto. Es lo que se edita en la tabla de
    /// Fuentes: el resto del proyecto y los demás proyectos del chat no cambian.
    mutating func listen(chatID: String, name: String, for project: WorkTask.ProjectRef) {
        addChat(id: chatID, name: name, project: project.id)
        ensureEntry(for: project)
    }

    /// Deja de escuchar un chat para un proyecto, o para todos (`nil`).
    mutating func stopListening(chatID: String, for project: UUID? = nil) {
        guard let index = chats.firstIndex(where: { $0.id == chatID }) else { return }
        let before = chats[index].projects
        if let project {
            chats[index].projects.removeAll { $0 == project }
        } else {
            chats[index].projects = []
        }
        if chats[index].projects.isEmpty { chats.remove(at: index) }
        for id in before where !projects(listening: chatID).contains(id) { dropIfEmpty(id) }
    }

    /// Añade el proyecto a la lista del chat (al final) o crea el chat; renueva su nombre.
    private mutating func addChat(id: String, name: String, project: UUID) {
        let name = String(name.prefix(Self.nameLimit))
        if let index = chats.firstIndex(where: { $0.id == id }) {
            if !chats[index].projects.contains(project) { chats[index].projects.append(project) }
            if !name.isEmpty { chats[index].name = name }
        } else {
            chats.append(Chat(id: id, name: name, projects: [project]))
        }
    }

    /// Fija los remitentes y etiquetas de Gmail de un proyecto sin tocar sus chats ni su descripción.
    mutating func setMail(_ mail: Mail, for project: WorkTask.ProjectRef) {
        ensureEntry(for: project)
        projects[project.id]?.mail = mail
        dropIfEmpty(project.id)
    }

    /// Fija los asistentes y palabras de las reuniones de un proyecto sin tocar lo demás.
    mutating func setMeet(_ meet: Meet, for project: WorkTask.ProjectRef) {
        ensureEntry(for: project)
        projects[project.id]?.meet = meet
        dropIfEmpty(project.id)
    }

    private mutating func ensureEntry(for project: WorkTask.ProjectRef) {
        guard projects[project.id] == nil else { return }
        projects[project.id] = Project(name: String(project.name.prefix(Self.nameLimit)), node: project.node, about: "")
    }

    /// Como en `set`: un proyecto sin chats, correo, reuniones ni descripción deja de aparecer.
    private mutating func dropIfEmpty(_ id: UUID) {
        guard let entry = projects[id], entry.about.isEmpty, entry.mail.isEmpty, entry.meet.isEmpty, chats(for: id).isEmpty
        else { return }
        projects[id] = nil
    }

    /// El documento, con lo desconocido de cada chat y proyecto conservado.
    func encoded() throws -> String {
        var object = raw
        object["v"] = .int(1)
        var whatsapp: [String: JSONValue] = { if case .object(let value)? = raw["whatsapp"] { return value }; return [:] }()
        let oldChats: [String: [String: JSONValue]] = {
            guard case .array(let list)? = whatsapp["chats"] else { return [:] }
            return Dictionary(list.compactMap { value -> (String, [String: JSONValue])? in
                guard case .object(let entry) = value, let id = entry["id"]?.stringValue else { return nil }
                return (id, entry)
            }, uniquingKeysWith: { first, _ in first })
        }()
        whatsapp["session"] = .string(session)
        whatsapp["chats"] = .array(chats.compactMap { (chat: Chat) -> JSONValue? in
            guard let primary = chat.projects.first else { return nil }
            var entry = oldChats[chat.id] ?? [:]
            entry["id"] = .string(chat.id)
            entry["name"] = .string(chat.name)
            entry["project"] = .string(primary.uuidString)
            entry["projects"] = chat.projects.count > 1 ? .array(chat.projects.map { .string($0.uuidString) }) : nil
            return .object(entry)
        })
        object["whatsapp"] = .object(whatsapp)
        let oldProjects: [String: JSONValue] = { if case .object(let value)? = raw["projects"] { return value }; return [:] }()
        var list: [String: JSONValue] = [:]
        for (id, project) in projects {
            var entry: [String: JSONValue] = { if case .object(let value)? = oldProjects[id.uuidString] { return value }; return [:] }()
            entry["name"] = .string(project.name)
            entry["node"] = .string(project.node)
            entry["about"] = .string(project.about)
            if project.mail.isEmpty {
                entry["mail"] = nil
            } else {
                var mail: [String: JSONValue] = { if case .object(let value)? = entry["mail"] { return value }; return [:] }()
                mail["senders"] = .array(project.mail.senders.map(JSONValue.string))
                mail["labels"] = .array(project.mail.labels.map(JSONValue.string))
                entry["mail"] = .object(mail)
            }
            if project.meet.isEmpty {
                entry["meet"] = nil
            } else {
                var meet: [String: JSONValue] = { if case .object(let value)? = entry["meet"] { return value }; return [:] }()
                meet["attendees"] = .array(project.meet.attendees.map(JSONValue.string))
                meet["titles"] = .array(project.meet.titles.map(JSONValue.string))
                entry["meet"] = .object(meet)
            }
            list[id.uuidString] = .object(entry)
        }
        object["projects"] = .object(list)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(JSONValue.object(object)), as: UTF8.self) + "\n"
    }
}

/// Reglas del correo de un proyecto. Lo que se escribe aquí acaba dentro de una búsqueda de
/// Gmail, así que solo pasan direcciones, dominios y nombres de etiqueta limpios.
enum OfficeMailRules {

    static let sendersLimit = 50
    static let labelsLimit = 20
    static let labelLength = 100

    /// Direcciones o dominios separados por comas, espacios o líneas. Un dominio suelto
    /// (`cliente.com`) se guarda como `@cliente.com`; lo que no es válido va en `invalid`.
    static func senders(_ text: String) -> (valid: [String], invalid: [String]) {
        let separators = CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines)
        var valid: [String] = []
        var invalid: [String] = []
        for piece in text.components(separatedBy: separators) where !piece.isEmpty {
            let token = piece.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'")).lowercased()
            guard let sender = sender(token) else { invalid.append(String(piece.prefix(80))); continue }
            if !valid.contains(sender) { valid.append(sender) }
        }
        return (Array(valid.prefix(sendersLimit)), invalid)
    }

    /// Etiquetas separadas por comas o líneas (pueden tener espacios y `/`).
    static func labels(_ text: String) -> (valid: [String], invalid: [String]) {
        var valid: [String] = []
        var invalid: [String] = []
        for piece in text.components(separatedBy: CharacterSet(charactersIn: ",\n")) {
            let label = piece.trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty else { continue }
            let clean = label.count <= labelLength
                && !label.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f || $0 == "\"" || $0 == "\\" }
            guard clean else { invalid.append(String(label.prefix(80))); continue }
            if !valid.contains(label) { valid.append(label) }
        }
        return (Array(valid.prefix(labelsLimit)), invalid)
    }

    private static func sender(_ token: String) -> String? {
        let domain = #"[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}"#
        if token.range(of: "^[a-z0-9._%+-]+@\(domain)$", options: .regularExpression) != nil { return token }
        if token.range(of: "^@\(domain)$", options: .regularExpression) != nil { return token }
        if token.range(of: "^\(domain)$", options: .regularExpression) != nil { return "@" + token }
        return nil
    }
}

/// Reglas de las reuniones de un proyecto. Los asistentes siguen las reglas de los remitentes
/// del correo; las palabras del título, las de las etiquetas (sin comillas ni controles: van a
/// un prompt y a una comparación del servidor).
enum OfficeMeetRules {

    static let attendeesLimit = 50
    static let titlesLimit = 20

    /// Direcciones o dominios separados por comas, espacios o líneas (`cliente.com` → `@cliente.com`).
    static func attendees(_ text: String) -> (valid: [String], invalid: [String]) {
        let parsed = OfficeMailRules.senders(text)
        return (Array(parsed.valid.prefix(attendeesLimit)), parsed.invalid)
    }

    /// Palabras o frases del título, separadas por comas o líneas.
    static func titles(_ text: String) -> (valid: [String], invalid: [String]) {
        let parsed = OfficeMailRules.labels(text)
        return (Array(parsed.valid.prefix(titlesLimit)), parsed.invalid)
    }
}

/// Un chat de la sesión de WhatsApp (solo id, tipo y nombre: nunca mensajes).
struct WhatsAppChat: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isGroup: Bool

    /// Salida de `argos-office-fetch list-chats`. Los chats sin nombre se muestran por su número.
    static func list(_ output: String) -> [WhatsAppChat]? {
        guard let data = output.data(using: .utf8),
              case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .array(let list)? = object["chats"]
        else { return nil }
        var seen: Set<String> = []
        return list.compactMap { value in
            guard let id = value["id"]?.stringValue, WorkEventRules.isClean(id, limit: 256), seen.insert(id).inserted else { return nil }
            let rawName = value["name"]?.stringValue ?? ""
            let clean = rawName.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f } ? "" : rawName
            let name = clean.isEmpty ? String(id.split(separator: "@").first ?? Substring(id)) : clean
            return WhatsAppChat(id: id, name: String(name.prefix(OfficeSources.nameLimit)), isGroup: id.hasSuffix("@g.us"))
        }
    }
}

// MARK: - Servidor

enum OfficeSourcesError: LocalizedError, Equatable {
    case conflict
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .conflict:
            return String(localized: "Otro dispositivo cambió las fuentes mientras las editabas. Vuelve a abrirlas para ver lo último.")
        case .failed(let message):
            return String(localized: "El central no pudo con las fuentes de la oficina: \(message)")
        }
    }
}

/// Lectura, escritura y chats de WhatsApp, en el servidor de la oficina (el central).
struct OfficeSourcesClient: Sendable {
    let transport: any WorkTransport

    /// Documento y su huella (`cksum`); `nil` si aún no existe.
    struct Snapshot: Equatable, Sendable {
        var sources: OfficeSources
        var fingerprint: String?
    }

    static var readCommand: String {
        ShellQuoting.posixShell("""
        f="$HOME/\(OfficeSources.relativePath)"
        if [ -s "$f" ]; then set -- $(cksum < "$f"); echo "ARGOS_OFFICE_SOURCES $1 $2"; head -c 1048576 "$f"
        else echo 'ARGOS_OFFICE_SOURCES none'; fi

        """)
    }

    /// El documento llega por stdin. Solo se escribe si el archivo sigue teniendo la huella
    /// leída (o sigue sin existir). Responde `ARGOS_WORK_OFFICE_SAVED <huella>`,
    /// `ARGOS_WORK_OFFICE_CONFLICT` o `ARGOS_WORK_OFFICE_FAILED <motivo>`.
    static func writeCommand(expected fingerprint: String?) -> String {
        let check = fingerprint.map {
            "set -- $(cksum < \"$f\" 2>/dev/null); [ \"$1 $2\" = \(ShellQuoting.singleQuoted($0)) ] || conflict"
        } ?? "[ ! -s \"$f\" ] || conflict"
        return ShellQuoting.posixShell("""
        umask 077
        d="$HOME/\(OfficeReception.directory)"; f="$d/sources.json"; l="$f.argos-lock"; t="$f.argos-tmp-$$"
        fail() { rm -f -- "$t"; echo "ARGOS_WORK_OFFICE_FAILED $1"; exit 1; }
        conflict() { rm -f -- "$t"; echo 'ARGOS_WORK_OFFICE_CONFLICT'; exit 0; }
        mkdir -p "$d" || fail mkdir
        head -c 1048576 > "$t" || fail write
        n=0
        until mkdir "$l" 2>/dev/null; do
          if [ -n "$(find "$l" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then rmdir "$l" 2>/dev/null; continue; fi
          n=$((n + 1)); [ "$n" -lt 10 ] || fail locked
          sleep 1
        done
        trap 'rmdir "$l" 2>/dev/null' EXIT
        [ -L "$f" ] && fail symlink
        \(check)
        mv -f -- "$t" "$f" || fail move
        set -- $(cksum < "$f")
        echo "ARGOS_WORK_OFFICE_SAVED $1 $2"
        python3 "$HOME/\(OfficeFetchScript.installedRelativePath)" export-mail > /dev/null 2>&1 || true

        """)
    }

    /// Nombres de los chats recientes de la sesión de WhatsApp (de WAHA, por el lector).
    static var listChatsCommand: String {
        "python3 \"$HOME/\(OfficeFetchScript.installedRelativePath)\" list-chats 300"
    }

    func read() async throws -> Snapshot {
        let output = try await transport.runWorkCommand(Self.readCommand)
        guard output.exitCode == 0 else { throw OfficeSourcesError.failed(Self.firstLine(output.stderr)) }
        return try Self.snapshot(output.stdout)
    }

    static func snapshot(_ stdout: String) throws -> Snapshot {
        guard let newline = stdout.firstIndex(of: "\n") ?? (stdout.hasPrefix("ARGOS_OFFICE_SOURCES none") ? stdout.endIndex : nil)
        else { throw OfficeSourcesError.failed(firstLine(stdout)) }
        let header = stdout[..<newline].split(separator: " ")
        guard header.first == "ARGOS_OFFICE_SOURCES" else { throw OfficeSourcesError.failed(firstLine(stdout)) }
        if header.count == 2, header[1] == "none" { return Snapshot(sources: OfficeSources(), fingerprint: nil) }
        guard header.count == 3, Int(header[1]) != nil, Int(header[2]) != nil else { throw OfficeSourcesError.failed(firstLine(stdout)) }
        let body = newline < stdout.endIndex ? String(stdout[stdout.index(after: newline)...]) : ""
        return Snapshot(sources: OfficeSources(json: body), fingerprint: "\(header[1]) \(header[2])")
    }

    /// Guarda y devuelve la huella nueva.
    func write(_ sources: OfficeSources, expected fingerprint: String?) async throws -> String {
        let text = try sources.encoded()
        let line = try await transport.runWorkCommand(Self.writeCommand(expected: fingerprint), input: Data(text.utf8))
        if line == "ARGOS_WORK_OFFICE_CONFLICT" { throw OfficeSourcesError.conflict }
        let prefix = "ARGOS_WORK_OFFICE_SAVED "
        guard line.hasPrefix(prefix) else {
            throw OfficeSourcesError.failed(String(line.replacingOccurrences(of: "ARGOS_WORK_OFFICE_FAILED ", with: "").prefix(200)))
        }
        return String(line.dropFirst(prefix.count))
    }

    func chats() async throws -> [WhatsAppChat] {
        let output = try await transport.runWorkCommand(Self.listChatsCommand)
        guard output.exitCode == 0, let list = WhatsAppChat.list(output.stdout) else {
            let message = Self.firstLine(output.stderr.isEmpty ? output.stdout : output.stderr)
            throw OfficeSourcesError.failed(message.replacingOccurrences(of: "argos-office-fetch: ", with: ""))
        }
        return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func firstLine(_ text: String) -> String {
        String(text.split(separator: "\n").first.map(String.init)?.prefix(200) ?? "")
    }
}
