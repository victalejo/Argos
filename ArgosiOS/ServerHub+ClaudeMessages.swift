//
//  ServerHub+ClaudeMessages.swift
//  ArgosiOS
//
//  Responder preguntas de Claude (`argos ask`) y marcar avisos (`argos notify`) como
//  leídos en iPhone/iPad, desde la lista del servidor o desde una notificación.
//

import Foundation

extension ServerHub {

    /// Responde la pregunta. Devuelve lo que haya que contar (ya respondida, vencida o un
    /// error); `nil` si llegó a Claude.
    @discardableResult
    func answerAsk(serverID: Server.ID, askID: String, text: String) async -> String? {
        guard let server = store.server(withID: serverID), !answeringAskIDs.contains(askID) else { return nil }
        answeringAskIDs.insert(askID)
        defer { answeringAskIDs.remove(askID) }
        let viewModel = viewModel(for: server)
        let message: String?
        do {
            let outcome = try await viewModel.answerAsk(id: askID, text: text)
            AgentNotifier.shared.withdraw(identifiers: [ClaudeAskNotice.identifier(serverID: serverID, askID: askID)])
            message = outcome.message
        } catch {
            Log.ssh.error("Responder a Claude: \(error.userMessage, privacy: .public)")
            message = error.userMessage
        }
        askOutcomeMessage = message
        return message
    }

    /// Da el aviso por leído en el servidor (también en los demás dispositivos).
    func markNoteRead(serverID: Server.ID, noteID: String) {
        guard let server = store.server(withID: serverID) else { return }
        let viewModel = viewModel(for: server)
        AgentNotifier.shared.withdraw(identifiers: [ClaudeAskNotice.noteIdentifier(serverID: serverID, noteID: noteID)])
        Task { await viewModel.markNotesRead([noteID]) }
    }

    /// Aviso tocado: lo da por leído y abre su contexto (o el servidor).
    func openNote(serverID: Server.ID, noteID: String) {
        guard let server = store.server(withID: serverID) else { return }
        let viewModel = viewModel(for: server)
        let note = viewModel.unreadNotes.first { $0.id == noteID }
        markNoteRead(serverID: serverID, noteID: noteID)
        let route = note.map { ClaudeAskPlace.resolve($0.origin, serverID: serverID, projects: viewModel.projects).route }
        follow(route ?? NotificationRoute(serverID: serverID))
    }
}
