//
//  TerminalExplainView.swift
//  ArgosUI
//
//  Contenido de «¿Qué pasó aquí?» (Mac e iPhone/iPad): el estado, la respuesta de Claude
//  en Markdown (cada plataforma pasa su vista segura de Markdown) y los botones «Mandarlo
//  como encargo» y «Copiar». Siempre dice que se usa la suscripción del usuario.
//

import SwiftUI

struct TerminalExplainView<Markdown: View>: View {
    let model: TerminalExplainModel
    /// `nil` si no hay proyecto (las sesiones sueltas no tienen encargos).
    let onSendAsTask: ((String) -> Void)?
    let onCopy: (String) -> Void
    let onRetry: () -> Void
    @ViewBuilder let markdown: (String) -> Markdown

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
            ClaudeAssistNotice()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle, .reading:
            progress(String(localized: "Leyendo la salida del último comando…"))
        case .asking:
            progress(String(localized: "Preguntando a Claude…"))
        case .answered(let text):
            answered(text)
        case .failed(let message):
            failed(message)
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    private func answered(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                markdown(text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            HStack(spacing: 10) {
                if let onSendAsTask, let prompt = model.taskPrompt {
                    Button("Mandarlo como encargo", systemImage: "list.bullet.clipboard") { onSendAsTask(prompt) }
                        .buttonStyle(.borderedProminent)
                }
                Button("Copiar", systemImage: "doc.on.doc") { onCopy(text) }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            if model.request != nil {
                Button("Reintentar", systemImage: "arrow.clockwise", action: onRetry)
            }
        }
    }
}

/// Aviso de que la ayuda gasta la suscripción del usuario.
struct ClaudeAssistNotice: View {
    var body: some View {
        Label(ClaudeAssistSettings.subscriptionNotice, systemImage: "person.badge.key")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
