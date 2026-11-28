//
//  ClaudeMessagesSection.swift
//  ArgosiOS
//
//  «Te necesita» en la lista de un servidor: las preguntas de Claude (`argos ask`) con un
//  botón por opción, «Otra respuesta…» y «Ver contexto», y sus avisos sin leer
//  (`argos notify`). No hay sondeo propio: lo trae el de Claude de `ServerHub`.
//

import SwiftUI

struct ClaudeMessagesSection: View {
    let server: Server
    let viewModel: SessionsViewModel
    @Environment(ServerHub.self) private var hub

    var body: some View {
        if !viewModel.pendingAsks.isEmpty || !viewModel.unreadNotes.isEmpty || !viewModel.suspiciousAnswers.isEmpty
            || hub.askOutcomeMessage != nil {
            Section {
                outcome
                ForEach(viewModel.suspiciousAnswers, id: \.id) { (record: ClaudeAskAnswerRecord) in
                    forged(record)
                }
                ForEach(viewModel.pendingAsks) { (ask: ClaudeAsk) in
                    ClaudeQuestionCard(server: server, viewModel: viewModel, ask: ask)
                }
                ForEach(viewModel.unreadNotes) { (note: ClaudeNote) in
                    ClaudeNoteRow(server: server, viewModel: viewModel, note: note)
                }
            } header: {
                Text("Te necesita")
            }
        }
    }

    private func forged(_ record: ClaudeAskAnswerRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Respuesta no hecha desde Argos", systemImage: "exclamationmark.shield")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.red)
            Text("Claude recibió «\(record.text)» a «\(record.question)», y no la envió Argos: revisa qué hizo después.")
                .font(.footnote)
            Button("Entendido") { viewModel.dismissSuspicious(record.id) }
                .font(.footnote).buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private var outcome: some View {
        if let message = hub.askOutcomeMessage {
            HStack(alignment: .top) {
                Label(message, systemImage: "info.circle").font(.footnote)
                Spacer(minLength: 0)
                Button {
                    hub.askOutcomeMessage = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cerrar")
            }
        }
    }
}

/// Una pregunta de Claude con sus respuestas.
private struct ClaudeQuestionCard: View {
    let server: Server
    let viewModel: SessionsViewModel
    let ask: ClaudeAsk
    @Environment(ServerHub.self) private var hub
    @State private var isWriting = false
    @State private var freeText = ""

    private var place: ClaudeAskPlace {
        ClaudeAskPlace.resolve(ask, serverID: server.id, projects: viewModel.projects)
    }
    private var isAnswering: Bool { hub.answeringAskIDs.contains(ask.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Text(ask.question).font(.body).fixedSize(horizontal: false, vertical: true)
            if !ask.context.isEmpty {
                Text(ask.context).font(.footnote).foregroundStyle(.secondary).lineLimit(5)
            }
            options
            footer
        }
        .padding(.vertical, 4)
        .alert("Otra respuesta", isPresented: $isWriting) {
            TextField("Tu respuesta para Claude", text: $freeText)
            Button("Enviar") { answer(freeText) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(ask.shortQuestion)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Label(place.title, systemImage: "questionmark.bubble.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
                .lineLimit(1)
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 30)) { (context: TimelineViewDefaultContext) in
                Text("Vence en \(ClaudeAskNotice.remainingText(ask.remainingSeconds(now: context.date)))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(ask.options, id: \.self) { (option: String) in
                Button { answer(option) } label: {
                    Text(option).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(isAnswering)
                .accessibilityHint(option == ask.defaultOption ? String(localized: "Opción por defecto") : "")
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Button("Otra respuesta…") {
                freeText = ""
                isWriting = true
            }
            Button("Ver contexto") { hub.follow(place.route) }
            Spacer(minLength: 0)
            if isAnswering { ProgressView() }
        }
        .buttonStyle(.borderless)
        .font(.footnote)
    }

    private func answer(_ text: String) {
        let serverID = server.id, id = ask.id
        guard !ClaudeAskCommands.sanitizedAnswer(text).isEmpty else { return }
        Task { await hub.answerAsk(serverID: serverID, askID: id, text: text) }
    }
}

/// Un aviso de Claude sin leer: tocarlo abre su contexto y lo da por leído.
private struct ClaudeNoteRow: View {
    let server: Server
    let viewModel: SessionsViewModel
    let note: ClaudeNote
    @Environment(ServerHub.self) private var hub
    /// `argos show`: el archivo en una hoja. Se da por leído al cerrarla (antes, la fila
    /// desaparecería y con ella la hoja).
    @State private var shown: ClaudeNote?

    private var place: ClaudeAskPlace {
        ClaudeAskPlace.resolve(note.origin, serverID: server.id, projects: viewModel.projects)
    }

    var body: some View {
        Button(action: open) {
            label
        }
        .sheet(item: $shown, onDismiss: { hub.markNoteRead(serverID: server.id, noteID: note.id) }) { (shownNote: ClaudeNote) in
            ClaudeShowScreen(note: shownNote, viewModel: viewModel)
        }
        .swipeActions {
            Button("Leído") { hub.markNoteRead(serverID: server.id, noteID: note.id) }
                .tint(.blue)
        }
        .contextMenu {
            Button("Marcar como leído", systemImage: "checkmark.circle") {
                hub.markNoteRead(serverID: server.id, noteID: note.id)
            }
        }
    }

    private func open() {
        if note.isShow {
            shown = note
        } else {
            hub.openNote(serverID: server.id, noteID: note.id)
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 4) {
                Label(place.title, systemImage: note.level == .urgent ? "exclamationmark.bubble.fill" : "text.bubble")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(note.level == .urgent ? Color.red : Color.secondary)
                Text(note.summary).font(.body).foregroundStyle(.primary).lineLimit(4)
                if note.isShow {
                    Label(note.isCompare ? "Ver antes y después" : "Ver archivo", systemImage: "eye")
                        .font(.footnote)
                }
                Text(note.createdAt, style: .relative).font(.caption).foregroundStyle(.secondary)
            }
    }
}
