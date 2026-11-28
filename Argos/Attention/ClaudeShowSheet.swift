//
//  ClaudeShowSheet.swift
//  Argos
//
//  Lo que Claude quiere enseñar con `argos show`: un archivo con Vista Rápida o dos
//  imágenes antes/después (`BeforeAfterImageView`, compartido en ArgosUI). Se descarga al
//  abrir la hoja, solo de la carpeta del aviso en el servidor.
//

import SwiftUI

/// Hoja pedida desde la bandeja.
struct ClaudeShowRequest: Identifiable, Equatable {
    let serverID: Server.ID
    let note: ClaudeNote
    var id: String { "\(serverID.uuidString)-\(note.id)" }
}

extension View {
    func claudeShowSheet(model: ArgosAppModel) -> some View {
        sheet(item: Binding(
            get: { model.claudeShowRequest },
            set: { (request: ClaudeShowRequest?) in model.claudeShowRequest = request }
        )) { (request: ClaudeShowRequest) in
            ClaudeShowSheet(request: request, viewModel: model.vms[request.serverID]) {
                model.claudeShowRequest = nil
            }
        }
    }
}

struct ClaudeShowSheet: View {
    let request: ClaudeShowRequest
    let viewModel: SessionsViewModel?
    let onClose: () -> Void

    private enum Phase {
        case loading
        case loaded([ClaudeShowFile])
        case failed(String)
    }

    @State private var phase: Phase = .loading

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(16)
        .frame(minWidth: 640, idealWidth: 900, minHeight: 480, idealHeight: 700)
        .task(id: request.id) { await load() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(request.note.title.isEmpty ? String(localized: "Claude te enseña") : request.note.title)
                    .font(.headline)
                Text(request.note.text).font(.callout).foregroundStyle(.secondary).lineLimit(3)
            }
            Spacer()
            Button("Cerrar", action: onClose).keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView("Descargando…")
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .loaded(let files):
            loaded(files)
        }
    }

    @ViewBuilder
    private func loaded(_ files: [ClaudeShowFile]) -> some View {
        if request.note.isCompare, files.count == 2 {
            ScrollView {
                BeforeAfterImageView(
                    before: files[0].data, after: files[1].data,
                    beforeLabel: String(localized: "Antes · \(files[0].displayName)"),
                    afterLabel: String(localized: "Después · \(files[1].displayName)")
                )
            }
        } else if let file = files.first, let text = file.text {
            ScrollView { Text(text).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
        } else if let file = files.first {
            QuickLookDocumentView(data: file.data, name: file.displayName)
        }
    }

    private func load() async {
        guard let viewModel else {
            phase = .failed(String(localized: "El servidor ya no está conectado."))
            return
        }
        do {
            phase = .loaded(try await viewModel.loadAttachments(of: request.note))
        } catch {
            Log.ssh.error("argos show: \(error.userMessage, privacy: .public)")
            phase = .failed(error.userMessage)
        }
    }
}
