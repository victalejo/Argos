//
//  ArgosAppModel+ClaudeMessages.swift
//  Argos
//
//  Preguntas (`argos ask`) y avisos (`argos notify`) de Claude en el Mac: entradas de la
//  bandeja, notificaciones de lo nuevo que trae el sondeador, responder (desde la bandeja
//  o desde la notificación) y marcar avisos como leídos.
//

import AppKit

extension ArgosAppModel {

    // MARK: - Entradas de la bandeja

    var attentionQuestionInputs: [AttentionList.QuestionInput] {
        loadedViewModels.flatMap { server, vm in
            vm.pendingAsks.map { AttentionList.QuestionInput(serverID: server.id, ask: $0) }
        }
    }

    var attentionNoteInputs: [AttentionList.NoteInput] {
        loadedViewModels.flatMap { server, vm in
            vm.unreadNotes.map { AttentionList.NoteInput(serverID: server.id, note: $0) }
        }
    }

    var attentionForgedInputs: [AttentionList.ForgedAnswerInput] {
        loadedViewModels.flatMap { server, vm in
            vm.suspiciousAnswers.map { AttentionList.ForgedAnswerInput(serverID: server.id, record: $0) }
        }
    }

    private var loadedViewModels: [(Server, SessionsViewModel)] {
        store.servers.compactMap { server in
            guard let vm = vms[server.id], case .loaded = vm.state else { return nil }
            return (server, vm)
        }
    }

    // MARK: - Notificaciones

    /// Avisa de las preguntas y los avisos nuevos de una vuelta del sondeador.
    func notifyClaudeMessages(_ round: WorkspacePollRound, server: Server, viewModel vm: SessionsViewModel) {
        let notifier = ClaudeActivityNotifier.shared
        guard !round.newAsks.isEmpty || !round.newNotes.isEmpty else { return }
        defer { ClaudeNoteLimiterStore.save(noteLimiter) }
        for ask in round.newAsks {
            // Solo la primera de una ráfaga suena (y lo ya avisado no se repite al relanzar).
            let delivery = noteLimiter.admit(ask, serverID: server.id)
            guard delivery != .none else { continue }
            let place = ClaudeAskPlace.resolve(ask, serverID: server.id, projects: vm.projects)
            notifier.notifyQuestion(
                ask, serverID: server.id, serverName: server.name, place: place.title, urgent: delivery == .urgent
            )
        }
        for note in round.newNotes {
            let delivery = noteLimiter.admit(note, serverID: server.id)
            guard delivery != .none else { continue }
            let place = ClaudeAskPlace.resolve(note.origin, serverID: server.id, projects: vm.projects)
            notifier.notifyNote(
                note, serverID: server.id, serverName: server.name, place: place.title, urgent: delivery == .urgent
            )
        }
    }

    /// Toque o respuesta en una notificación de Claude.
    func handle(_ response: ClaudeAskNotice.Response) {
        switch response {
        case .answer(let serverID, let askID, let text):
            Task { await answerAsk(serverID: serverID, askID: askID, text: text, fromNotification: true) }
        case .openAsk:
            showMainWindow()
            isAttentionPopoverPresented = true
        case .openNote(let serverID, let noteID):
            if let note = vms[serverID]?.unreadNotes.first(where: { $0.id == noteID }),
               let item = attentionItems.first(where: { $0.note?.id == note.id && $0.serverID == serverID }) {
                openAttention(item)
            } else {
                open(NotificationRoute(serverID: serverID))
            }
        }
    }

    // MARK: - Responder

    /// Responde una pregunta. Lo que no llega a Claude (ya respondida, vencida) se cuenta en
    /// la bandeja o, si se respondió desde la notificación, con otra notificación.
    func answerAsk(serverID: Server.ID, askID: String, text: String, fromNotification: Bool = false) async {
        guard let vm = vms[serverID], !answeringAskIDs.contains(askID) else { return }
        answeringAskIDs.insert(askID)
        defer { answeringAskIDs.remove(askID) }
        let serverName = serverName(serverID)
        let notifier = ClaudeActivityNotifier.shared
        do {
            let outcome = try await vm.answerAsk(id: askID, text: text)
            notifier.withdraw(identifiers: [ClaudeAskNotice.identifier(serverID: serverID, askID: askID)])
            askOutcomeMessage = outcome.message
            if fromNotification, let message = outcome.message {
                notifier.notifyAnswerOutcome(message, serverName: serverName)
            }
        } catch {
            Log.ssh.error("Responder a Claude: \(error.userMessage, privacy: .public)")
            askOutcomeMessage = error.userMessage
            if fromNotification { notifier.notifyAnswerOutcome(error.userMessage, serverName: serverName) }
        }
    }

    /// Da el aviso por leído (en el servidor: también desaparece en los demás dispositivos).
    func markNoteRead(_ note: ClaudeNote, serverID: Server.ID) {
        guard let vm = vms[serverID] else { return }
        ClaudeActivityNotifier.shared.withdraw(
            identifiers: [ClaudeAskNotice.noteIdentifier(serverID: serverID, noteID: note.id)]
        )
        Task { await vm.markNotesRead([note.id]) }
    }
}
