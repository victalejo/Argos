//
//  OfficeSourcesModel.swift
//  ArgosCore
//
//  Editar las fuentes de la oficina de UN proyecto: su descripción para la Recepción y los
//  chats de WhatsApp que escucha. Lee del central, deja elegir entre los chats de la sesión
//  (solo nombres) y guarda sin pisar lo que otro dispositivo cambió entretanto.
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
    /// Chats elegidos para este proyecto, en el orden en que se eligieron.
    private(set) var selected: [WhatsAppChat] = []
    private(set) var saving = false
    private(set) var saveError: String?
    private var snapshot: OfficeSourcesClient.Snapshot?
    private var savedAbout = ""
    private var savedIDs: [String] = []

    init(project: WorkTask.ProjectRef, transport: any WorkTransport) {
        self.project = project
        client = OfficeSourcesClient(transport: transport)
    }

    var hasChanges: Bool {
        about.trimmingCharacters(in: .whitespacesAndNewlines) != savedAbout || selected.map(\.id) != savedIDs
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
        sources.set(project: project, about: about, chats: selected)
        do {
            let fingerprint = try await client.write(sources, expected: snapshot.fingerprint)
            self.snapshot = OfficeSourcesClient.Snapshot(sources: sources, fingerprint: fingerprint)
            savedAbout = about.trimmingCharacters(in: .whitespacesAndNewlines)
            savedIDs = selected.map(\.id)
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
