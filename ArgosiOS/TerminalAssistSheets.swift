//
//  TerminalAssistSheets.swift
//  ArgosiOS
//
//  Hojas de las ayudas con Claude en el terminal del iPhone/iPad: «¿Qué pasó aquí?». La
//  lógica vive en ArgosCore (`TerminalExplainModel`) y el contenido en ArgosUI.
//

import SwiftUI
import UIKit

struct TerminalAssistSheets: ViewModifier {
    let tools: TerminalTools?
    let onSendAsTask: ((String) -> Void)?

    func body(content: Content) -> some View {
        content.sheet(isPresented: showsExplain) {
            if let tools {
                TerminalExplainScreen(model: tools.explain, onSendAsTask: onSendAsTask)
            }
        }
    }

    private var showsExplain: Binding<Bool> {
        Binding<Bool>(
            get: { tools?.showsExplain ?? false },
            set: { (shown: Bool) in tools?.showsExplain = shown }
        )
    }
}

private struct TerminalExplainScreen: View {
    let model: TerminalExplainModel
    let onSendAsTask: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TerminalExplainView(
                model: model,
                onSendAsTask: sendAsTask,
                onCopy: { (text: String) in UIPasteboard.general.string = text },
                onRetry: { Task { await model.retry() } }
            ) { (text: String) in
                MarkdownText(text: text, style: .chat)
            }
            .padding()
            .frame(maxHeight: .infinity, alignment: .top)
            .navigationTitle("¿Qué pasó aquí?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Cierra esta hoja y, ya cerrada, abre los encargos con el borrador.
    private var sendAsTask: ((String) -> Void)? {
        guard let onSendAsTask else { return nil }
        return { (prompt: String) in
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onSendAsTask(prompt) }
        }
    }
}
