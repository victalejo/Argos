//
//  SessionTerminalView+Assist.swift
//  Argos
//
//  Ayudas con Claude en el terminal del Mac: «¿Qué pasó aquí?» desde el menú contextual
//  del terminal o el menú «Terminal». La lógica vive en ArgosCore (`TerminalExplainModel`)
//  y el contenido en ArgosUI (`TerminalExplainView`).
//

import SwiftUI

extension SessionTerminalView {

    /// Hoja de «¿Qué pasó aquí?».
    var assistDialogs: TerminalAssistDialogs {
        TerminalAssistDialogs(
            explain: explain,
            showsExplain: $showsExplain,
            onSendAsTask: onSendAsTask,
            onRetry: { (model: TerminalExplainModel) in Task { await model.retry() } }
        )
    }

    /// Engancha el menú contextual del terminal con las ayudas.
    func installAssistHandlers() {
        guard let view = controller?.terminalView else { return }
        let explainAction = self.explainAction
        view.onExplain = { (selection: String?) in explainAction(selection) }
    }

    /// «¿Qué pasó aquí?»: con `selection`, ese texto; sin ella, la salida del último comando.
    func explainAction(_ selection: String?) {
        guard ClaudeAssistSettings.isEnabled, isConnected else { return }
        let model = explain
        let context = TerminalExplainRequest(
            output: selection ?? "", command: nil, folder: projectPath ?? workingPath,
            branch: gitBranch, fromSelection: selection != nil
        )
        model.reset()
        showsExplain = true
        if selection != nil {
            Task { await model.explain(context) }
            return
        }
        let target = TerminalPaneTarget(session: session.name, window: windowsModel.activeWindow?.index)
        let navigate = shellMarks.isEnabled
        let runner: TerminalSearchModel.Runner = { [service] (script: String) in try await service.runTerminalCommand(script) }
        Task {
            await model.explainLastOutput(
                read: { try await TerminalExplain.readLastOutput(run: runner, target: target, navigateMarks: navigate) },
                context: context
            )
        }
    }

    /// Lo seleccionado ahora en el terminal (para el menú «Terminal»).
    var terminalSelection: String? {
        let text = controller?.terminalView.getSelection()?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }
}

/// Hoja de «¿Qué pasó aquí?» sobre el terminal.
struct TerminalAssistDialogs: ViewModifier {
    let explain: TerminalExplainModel
    @Binding var showsExplain: Bool
    let onSendAsTask: ((String) -> Void)?
    let onRetry: (TerminalExplainModel) -> Void

    func body(content: Content) -> some View {
        content.sheet(isPresented: $showsExplain) {
            TerminalExplainSheet(model: explain, onSendAsTask: onSendAsTask, onRetry: { onRetry(explain) })
        }
    }
}

private struct TerminalExplainSheet: View {
    let model: TerminalExplainModel
    let onSendAsTask: ((String) -> Void)?
    let onRetry: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("¿Qué pasó aquí?", systemImage: "questionmark.bubble")
                .font(.title3.weight(.semibold))
            TerminalExplainView(
                model: model,
                onSendAsTask: sendAsTask,
                onCopy: { (text: String) in SessionTerminalView.copyToPasteboard(text) },
                onRetry: onRetry
            ) { (text: String) in
                SafeMarkdownView(text: text, style: .chat)
            }
            HStack {
                Spacer()
                Button("Cerrar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 580, height: 500)
    }

    /// Cierra esta hoja y, ya cerrada, abre la de encargos con el borrador.
    private var sendAsTask: ((String) -> Void)? {
        guard let onSendAsTask else { return nil }
        return { (prompt: String) in
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onSendAsTask(prompt) }
        }
    }
}
