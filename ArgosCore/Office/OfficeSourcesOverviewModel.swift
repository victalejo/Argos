//
//  OfficeSourcesOverviewModel.swift
//  ArgosCore
//
//  «Fuentes» de toda la oficina (Argos 3.0, fase 6d): qué chats de WhatsApp escucha y para
//  qué proyectos (uno o varios), y a qué proyecto va cada correo de Gmail y cada reunión de Google Meet (fase 7). Cada cambio de la tabla se guarda
//  en seguida con la huella de lo leído: si otro dispositivo cambió las fuentes entretanto, no
//  se pisa nada y se vuelven a leer.
//

import Foundation

@MainActor
@Observable
final class OfficeSourcesOverviewModel {

    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    /// Una fila de la tabla de WhatsApp: un chat y los proyectos para los que se escucha, el
    /// principal primero (vacía: no se escucha; solo aparecen así los que trae la búsqueda).
    struct ChatRow: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let isGroup: Bool
        let projects: [UUID]
    }

    /// Una regla de Gmail: un remitente (o dominio) o una etiqueta, y su proyecto.
    struct MailRule: Identifiable, Hashable, Sendable {
        enum Kind: Hashable, Sendable { case sender, label }
        let project: UUID
        let kind: Kind
        let value: String
        var id: String { "\(project.uuidString)|\(kind == .sender ? "s" : "l")|\(value)" }
    }

    /// Una regla de las reuniones: un asistente (o dominio) o una palabra del título, y su proyecto.
    struct MeetRule: Identifiable, Hashable, Sendable {
        enum Kind: Hashable, Sendable { case attendee, title }
        let project: UUID
        let kind: Kind
        let value: String
        var id: String { "\(project.uuidString)|\(kind == .attendee ? "a" : "t")|\(value)" }
    }

    let projects: [WorkTask.ProjectRef]
    private let client: OfficeSourcesClient
    private(set) var phase = Phase.loading
    private(set) var sources = OfficeSources()
    private var fingerprint: String?
    /// Los chats de la sesión de WhatsApp, para la búsqueda (se piden al buscar).
    private(set) var sessionChats: OfficeSourcesModel.ChatsPhase = .idle
    private(set) var saving = false
    var saveError: String?

    init(projects: [WorkTask.ProjectRef], transport: any WorkTransport) {
        self.projects = projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        client = OfficeSourcesClient(transport: transport)
    }

    func load() async {
        if case .ready = phase {} else { phase = .loading }
        do {
            let snapshot = try await client.read()
            sources = snapshot.sources
            fingerprint = snapshot.fingerprint
            phase = .ready
        } catch {
            phase = .failed(error.userMessage)
        }
    }

    func loadSessionChats() async {
        switch sessionChats {
        case .loading, .ready: return
        case .idle, .failed: break
        }
        sessionChats = .loading
        do {
            sessionChats = .ready(try await client.chats())
        } catch {
            sessionChats = .failed(error.userMessage)
        }
    }

    // MARK: - Lo que se muestra

    /// Sin búsqueda, los chats que se escuchan (por proyecto y nombre). Con búsqueda, los que
    /// coinciden, también los de la sesión que aún no se escuchan.
    func chatRows(matching search: String) -> [ChatRow] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows = sources.chats.map { (chat: OfficeSources.Chat) -> ChatRow in
            ChatRow(id: chat.id, name: chat.name, isGroup: chat.id.hasSuffix("@g.us"), projects: chat.projects)
        }
        if !query.isEmpty {
            rows = rows.filter { $0.name.localizedStandardContains(query) }
            if case .ready(let list) = sessionChats {
                let listened = Set(sources.chats.map(\.id))
                rows += list.filter { !listened.contains($0.id) && $0.name.localizedStandardContains(query) }
                    .map { ChatRow(id: $0.id, name: $0.name, isGroup: $0.isGroup, projects: []) }
            }
        }
        return rows.sorted { (a: ChatRow, b: ChatRow) -> Bool in
            if a.projects.isEmpty != b.projects.isEmpty { return !a.projects.isEmpty }
            let projectA = projectName(a.projects.first) ?? "", projectB = projectName(b.projects.first) ?? ""
            if projectA != projectB { return projectA.localizedStandardCompare(projectB) == .orderedAscending }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    var mailRules: [MailRule] {
        sources.projects.flatMap { (entry: (key: UUID, value: OfficeSources.Project)) -> [MailRule] in
            entry.value.mail.senders.map { MailRule(project: entry.key, kind: .sender, value: $0) }
                + entry.value.mail.labels.map { MailRule(project: entry.key, kind: .label, value: $0) }
        }
        .sorted { (a: MailRule, b: MailRule) -> Bool in
            let projectA = projectName(a.project) ?? "", projectB = projectName(b.project) ?? ""
            if projectA != projectB { return projectA.localizedStandardCompare(projectB) == .orderedAscending }
            if a.kind != b.kind { return a.kind == .sender }
            return a.value < b.value
        }
    }

    var meetRules: [MeetRule] {
        sources.projects.flatMap { (entry: (key: UUID, value: OfficeSources.Project)) -> [MeetRule] in
            entry.value.meet.attendees.map { MeetRule(project: entry.key, kind: .attendee, value: $0) }
                + entry.value.meet.titles.map { MeetRule(project: entry.key, kind: .title, value: $0) }
        }
        .sorted { (a: MeetRule, b: MeetRule) -> Bool in
            let projectA = projectName(a.project) ?? "", projectB = projectName(b.project) ?? ""
            if projectA != projectB { return projectA.localizedStandardCompare(projectB) == .orderedAscending }
            if a.kind != b.kind { return a.kind == .title }
            return a.value < b.value
        }
    }

    /// El nombre de un proyecto: el de la app o, si ya no está, el que guardaron las fuentes.
    func projectName(_ id: UUID?) -> String? {
        guard let id else { return nil }
        return projects.first { $0.id == id }?.name ?? sources.projects[id]?.name
    }

    // MARK: - Cambios

    /// Escucha o deja de escuchar un chat para un proyecto; los demás proyectos del chat no
    /// cambian. Solo se añaden proyectos que están en la app.
    func set(_ row: ChatRow, project id: UUID, listening: Bool) async {
        guard row.projects.contains(id) != listening else { return }
        if listening {
            guard let ref = projects.first(where: { $0.id == id }) else { return }
            await change { $0.listen(chatID: row.id, name: row.name, for: ref) }
        } else {
            await change { $0.stopListening(chatID: row.id, for: id) }
        }
    }

    /// Deja de escuchar un chat para todos sus proyectos.
    func stopListening(_ row: ChatRow) async {
        guard !row.projects.isEmpty else { return }
        await change { $0.stopListening(chatID: row.id) }
    }

    /// Añade una regla de Gmail. Devuelve el texto que no vale (vacío si se guardó).
    func addMailRule(project id: UUID, kind: MailRule.Kind, text: String) async -> [String] {
        guard let project = projects.first(where: { $0.id == id }) else { return [] }
        let parsed = kind == .sender ? OfficeMailRules.senders(text) : OfficeMailRules.labels(text)
        guard parsed.invalid.isEmpty, !parsed.valid.isEmpty else { return parsed.invalid }
        var mail = sources.projects[id]?.mail ?? OfficeSources.Mail()
        switch kind {
        case .sender: mail.senders = Self.merged(mail.senders, parsed.valid)
        case .label: mail.labels = Self.merged(mail.labels, parsed.valid)
        }
        await change { $0.setMail(mail, for: project) }
        return []
    }

    func removeMailRule(_ rule: MailRule) async {
        guard var mail = sources.projects[rule.project]?.mail else { return }
        switch rule.kind {
        case .sender: mail.senders.removeAll { $0 == rule.value }
        case .label: mail.labels.removeAll { $0 == rule.value }
        }
        let ref = projects.first { $0.id == rule.project }
            ?? WorkTask.ProjectRef(id: rule.project, node: sources.projects[rule.project]?.node ?? "",
                                   name: sources.projects[rule.project]?.name ?? "")
        await change { $0.setMail(mail, for: ref) }
    }

    /// Añade una regla de las reuniones. Devuelve el texto que no vale (vacío si se guardó).
    func addMeetRule(project id: UUID, kind: MeetRule.Kind, text: String) async -> [String] {
        guard let project = projects.first(where: { $0.id == id }) else { return [] }
        let parsed = kind == .attendee ? OfficeMeetRules.attendees(text) : OfficeMeetRules.titles(text)
        guard parsed.invalid.isEmpty, !parsed.valid.isEmpty else { return parsed.invalid }
        var meet = sources.projects[id]?.meet ?? OfficeSources.Meet()
        switch kind {
        case .attendee: meet.attendees = Array(Self.merged(meet.attendees, parsed.valid).prefix(OfficeMeetRules.attendeesLimit))
        case .title: meet.titles = Array(Self.merged(meet.titles, parsed.valid).prefix(OfficeMeetRules.titlesLimit))
        }
        await change { $0.setMeet(meet, for: project) }
        return []
    }

    func removeMeetRule(_ rule: MeetRule) async {
        guard var meet = sources.projects[rule.project]?.meet else { return }
        switch rule.kind {
        case .attendee: meet.attendees.removeAll { $0 == rule.value }
        case .title: meet.titles.removeAll { $0 == rule.value }
        }
        let ref = projects.first { $0.id == rule.project }
            ?? WorkTask.ProjectRef(id: rule.project, node: sources.projects[rule.project]?.node ?? "",
                                   name: sources.projects[rule.project]?.name ?? "")
        await change { $0.setMeet(meet, for: ref) }
    }

    private static func merged(_ old: [String], _ new: [String]) -> [String] {
        var seen = Set(old)
        return old + new.filter { seen.insert($0).inserted }
    }

    /// Aplica el cambio sobre lo leído y lo guarda. Si otro dispositivo escribió antes, vuelve
    /// a leer y lo dice: el usuario repite el cambio sobre lo nuevo.
    private func change(_ edit: (inout OfficeSources) -> Void) async {
        guard case .ready = phase, !saving else { return }
        saving = true
        saveError = nil
        defer { saving = false }
        var updated = sources
        edit(&updated)
        guard updated != sources else { return }
        do {
            fingerprint = try await client.write(updated, expected: fingerprint)
            sources = updated
        } catch OfficeSourcesError.conflict {
            saveError = String(localized: "Las fuentes cambiaron desde otro dispositivo: ya ves las de ahora. Vuelve a hacer el cambio si sigue haciendo falta.")
            await load()
        } catch {
            saveError = error.userMessage
        }
    }
}
