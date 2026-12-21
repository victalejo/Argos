//
//  OfficeSourcesModel.swift
//  ArgosCore
//
//  Editar las fuentes de la oficina de UN proyecto: su descripción para la Recepción, los
//  chats de WhatsApp que escucha, qué correos de Gmail y qué reuniones de Google Meet son suyos. Lee del central, deja
//  elegir entre los chats de la sesión (solo nombres) y guarda sin pisar lo que otro
//  dispositivo cambió entretanto.
//

import Foundation

@MainActor
@Observable
final class OfficeSourcesModel {

    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    enum ChatsPhase: Equatable {
        case idle
        case loading
        case ready([WhatsAppChat])
        case failed(String)
    }

    let project: WorkTask.ProjectRef
    private let client: OfficeSourcesClient
    private(set) var phase = Phase.loading
    private(set) var chatsPhase = ChatsPhase.idle
    var about = ""
    /// Remitentes o dominios de correo, tal como se escriben (se normalizan al guardar).
    var sendersText = ""
    /// Etiquetas de Gmail, separadas por comas o líneas.
    var labelsText = ""
    /// Asistentes de las reuniones (direcciones o dominios), tal como se escriben.
    var attendeesText = ""
    /// Palabras del título de las reuniones, separadas por comas o líneas.
    var titlesText = ""
    /// El bot de reuniones entra a las del proyecto (solo cuenta si hay reglas de reuniones).
    var meetBot = false
    /// Chats elegidos para este proyecto, en el orden en que se eligieron.
    private(set) var selected: [WhatsAppChat] = []
    private(set) var saving = false
    private(set) var saveError: String?
    private var snapshot: OfficeSourcesClient.Snapshot?
    private var savedAbout = ""
    private var savedIDs: [String] = []
    private var savedMail = OfficeSources.Mail()
    private var savedMeet = OfficeSources.Meet()

    init(project: WorkTask.ProjectRef, transport: any WorkTransport) {
        self.project = project
        client = OfficeSourcesClient(transport: transport)
    }

    var hasChanges: Bool {
        about.trimmingCharacters(in: .whitespacesAndNewlines) != savedAbout || selected.map(\.id) != savedIDs
            || mail != savedMail || meet != savedMeet
    }

    /// El correo tal como se guardaría.
    var mail: OfficeSources.Mail {
        OfficeSources.Mail(senders: OfficeMailRules.senders(sendersText).valid, labels: OfficeMailRules.labels(labelsText).valid)
    }

    /// Lo escrito que no es una dirección, un dominio o una etiqueta válida (no se guarda).
    var invalidMail: [String] {
        OfficeMailRules.senders(sendersText).invalid + OfficeMailRules.labels(labelsText).invalid
    }

    /// Las reuniones tal como se guardarían.
    var meet: OfficeSources.Meet {
        var meet = OfficeSources.Meet(attendees: OfficeMeetRules.attendees(attendeesText).valid,
                                      titles: OfficeMeetRules.titles(titlesText).valid)
        meet.bot = meetBot && !meet.isEmpty
        return meet
    }

    /// Lo escrito que no es un asistente o una palabra de título válida (no se guarda).
    var invalidMeet: [String] {
        OfficeMeetRules.attendees(attendeesText).invalid + OfficeMeetRules.titles(titlesText).invalid
    }

    var aboutIsTooLong: Bool { about.count > OfficeSources.aboutLimit }

    func load() async {
        phase = .loading
        do {
            let snapshot = try await client.read()
            self.snapshot = snapshot
            let mine = snapshot.sources.chats(for: project.id)
            selected = mine.map { WhatsAppChat(id: $0.id, name: $0.name, isGroup: $0.id.hasSuffix("@g.us")) }
            about = snapshot.sources.projects[project.id]?.about ?? ""
            savedAbout = about
            savedMail = snapshot.sources.projects[project.id]?.mail ?? OfficeSources.Mail()
            sendersText = savedMail.senders.joined(separator: ", ")
            labelsText = savedMail.labels.joined(separator: ", ")
            savedMeet = snapshot.sources.projects[project.id]?.meet ?? OfficeSources.Meet()
            attendeesText = savedMeet.attendees.joined(separator: ", ")
            titlesText = savedMeet.titles.joined(separator: ", ")
            meetBot = savedMeet.bot
            savedIDs = selected.map(\.id)
            phase = .ready
        } catch {
            phase = .failed(error.userMessage)
        }
    }

    func loadChats() async {
        if case .loading = chatsPhase { return }
        chatsPhase = .loading
        do {
            chatsPhase = .ready(try await client.chats())
        } catch {
            chatsPhase = .failed(error.userMessage)
        }
    }

    func isSelected(_ chat: WhatsAppChat) -> Bool {
        selected.contains { $0.id == chat.id }
    }

    func toggle(_ chat: WhatsAppChat) {
        if let index = selected.firstIndex(where: { $0.id == chat.id }) {
            selected.remove(at: index)
        } else {
            selected.append(chat)
        }
    }

    func remove(_ chat: WhatsAppChat) {
        selected.removeAll { $0.id == chat.id }
    }

    /// Nombre del otro proyecto que ya escucha este chat (al elegirlo aquí, deja de hacerlo).
    func otherProject(of chat: WhatsAppChat) -> String? {
        guard let snapshot, let owner = snapshot.sources.project(listening: chat.id), owner != project.id else { return nil }
        return snapshot.sources.projects[owner]?.name
    }

    /// Guarda. `true` si quedó guardado.
    func save() async -> Bool {
        guard let snapshot, !saving, !aboutIsTooLong else { return false }
        saving = true
        saveError = nil
        defer { saving = false }
        var sources = snapshot.sources
        let mail = self.mail
        let meet = self.meet
        sources.set(project: project, about: about, chats: selected, mail: mail, meet: meet)
        do {
            let fingerprint = try await client.write(sources, expected: snapshot.fingerprint)
            self.snapshot = OfficeSourcesClient.Snapshot(sources: sources, fingerprint: fingerprint)
            savedAbout = about.trimmingCharacters(in: .whitespacesAndNewlines)
            savedIDs = selected.map(\.id)
            savedMail = mail
            savedMeet = meet
            return true
        } catch {
            saveError = error.userMessage
            return false
        }
    }
}

/// Qué abre la hoja de fuentes: el proyecto y la conexión con el servidor de la oficina.
struct OfficeSourcesTarget: Identifiable {
    let project: WorkTask.ProjectRef
    let transport: any WorkTransport
    var id: UUID { project.id }
}
