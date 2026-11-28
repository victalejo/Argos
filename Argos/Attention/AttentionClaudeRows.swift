//
//  AttentionClaudeRows.swift
//  Argos
//
//  Filas de la bandeja para lo que Claude dice desde el servidor: una pregunta
//  (`argos ask`) con un botón por opción, «Otra respuesta…» y «Ver contexto», y un aviso
//  (`argos notify`) con «Marcar como leído».
//

import SwiftUI

/// Una pregunta de Claude con sus respuestas.
struct AttentionQuestionRow: View {
    let item: AttentionItem
    let ask: ClaudeAsk
    let serverName: String
    let model: ArgosAppModel
    let onOpen: () -> Void

    @State private var isWritingAnswer = false
    @State private var freeText = ""

    private var isAnswering: Bool { model.answeringAskIDs.contains(ask.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            Text(ask.question)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if !ask.context.isEmpty {
                Text(ask.context)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            optionButtons
            if isWritingAnswer { freeTextField }
            footer
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(item.accessibilityLabel(serverName: serverName))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: item.kind.systemImage).foregroundStyle(Color.orange)
            Text(item.title).font(.callout.weight(.medium)).lineLimit(1)
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 30)) { (context: TimelineViewDefaultContext) in
                Text(remaining(at: context.date)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func remaining(at date: Date) -> String {
        let left = ClaudeAskNotice.remainingText(ask.remainingSeconds(now: date))
        return String(localized: "Vence en \(left)")
    }

    @ViewBuilder
    private var optionButtons: some View {
        if !ask.options.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(ask.options, id: \.self) { (option: String) in
                    optionButton(option)
                }
            }
        }
    }

    private func optionButton(_ option: String) -> some View {
        let isDefault = option == ask.defaultOption
        return Button { answer(option) } label: {
            Text(option).lineLimit(2).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(isAnswering)
        .help(isDefault ? String(localized: "Opción por defecto: se usará si no respondes a tiempo") : option)
        .accessibilityHint(isDefault ? String(localized: "Opción por defecto") : "")
    }

    private var freeTextField: some View {
        HStack(spacing: 6) {
            TextField("Tu respuesta para Claude", text: $freeText)
                .textFieldStyle(.roundedBorder)
                .onSubmit(sendFreeText)
            Button("Enviar", action: sendFreeText)
                .disabled(isAnswering || ClaudeAskCommands.sanitizedAnswer(freeText).isEmpty)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button(isWritingAnswer ? "Cancelar" : "Otra respuesta…") {
                isWritingAnswer.toggle()
            }
            .buttonStyle(.link)
            Button("Ver contexto", action: onOpen)
                .buttonStyle(.link)
                .help("Abre el proyecto en la ventana o el agente donde preguntó Claude")
            Spacer(minLength: 0)
            if isAnswering { ProgressView().controlSize(.small) }
            Text("Por defecto: \(ask.defaultOption)")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.caption)
    }

    private func sendFreeText() {
        let text = ClaudeAskCommands.sanitizedAnswer(freeText)
        guard !text.isEmpty else { return }
        answer(text)
    }

    private func answer(_ text: String) {
        let serverID = item.serverID, id = ask.id
        Task { await model.answerAsk(serverID: serverID, askID: id, text: text) }
    }
}

/// Un aviso de Claude: abrirlo lleva a su contexto y lo da por leído.
struct AttentionNoteRow: View {
    let item: AttentionItem
    let note: ClaudeNote
    let serverName: String
    let model: ArgosAppModel
    let onOpen: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            AttentionRow(item: item, serverName: serverName, onOpen: onOpen)
            Button {
                model.markNoteRead(note, serverID: item.serverID)
            } label: {
                Image(systemName: "checkmark.circle")
            }
            .buttonStyle(.borderless)
            .help("Marcar como leído")
            .accessibilityLabel("Marcar como leído")
        }
    }
}

/// Lo que pasó al responder la última pregunta (si hay algo que contar).
struct AttentionAskOutcomeBanner: View {
    let model: ArgosAppModel

    var body: some View {
        if let message = model.askOutcomeMessage {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(message).font(.caption).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    model.askOutcomeMessage = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cerrar")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }
}
