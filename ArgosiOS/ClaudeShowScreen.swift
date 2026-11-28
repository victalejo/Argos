//
//  ClaudeShowScreen.swift
//  ArgosiOS
//
//  Lo que Claude quiere enseñar con `argos show` en iPhone/iPad: un archivo con Vista
//  Rápida o dos imágenes antes/después (`BeforeAfterImageView`, compartido en ArgosUI).
//

import SwiftUI

struct ClaudeShowScreen: View {
    let note: ClaudeNote
    let viewModel: SessionsViewModel
    @Environment(\.dismiss) private var dismiss

    private enum Phase {
        case loading
        case loaded([ClaudeShowFile])
        case failed(String)
    }

    @State private var phase: Phase = .loading

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(note.title.isEmpty ? String(localized: "Claude te enseña") : note.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Cerrar") { dismiss() }
                    }
                }
        }
        .task(id: note.id) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView("Descargando…")
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).padding()
        case .loaded(let files):
            loaded(files)
        }
    }

    @ViewBuilder
    private func loaded(_ files: [ClaudeShowFile]) -> some View {
        if note.isCompare, files.count == 2 {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(note.text).font(.callout).foregroundStyle(.secondary)
                    BeforeAfterImageView(
                        before: files[0].data, after: files[1].data,
                        beforeLabel: String(localized: "Antes · \(files[0].displayName)"),
                        afterLabel: String(localized: "Después · \(files[1].displayName)")
                    )
                }
                .padding()
            }
        } else if let file = files.first, let text = file.text {
            ScrollView { Text(text).font(.footnote.monospaced()).textSelection(.enabled).padding() }
        } else if let file = files.first {
            QuickLookPreview(data: file.data, name: file.displayName)
        }
    }

    private func load() async {
        do {
            phase = .loaded(try await viewModel.loadAttachments(of: note))
        } catch {
            Log.ssh.error("argos show: \(error.userMessage, privacy: .public)")
            phase = .failed(error.userMessage)
        }
    }
}
