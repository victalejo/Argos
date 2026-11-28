//
//  WebShotGalleryView.swift
//  ArgosUI
//
//  Capturas de la web de un encargo («así quedó la página»), Mac e iPhone/iPad: motivos si
//  falta alguna, la página y el tamaño, y el antes y después (lado a lado, con deslizador o
//  alternando). Al tocar una captura se abre en grande con Vista Rápida. Autocontenido para
//  poder reutilizarlo: solo necesita un `WebShotGalleryModel`.
//

import QuickLook
import SwiftUI

struct WebShotGalleryView: View {
    @Bindable var model: WebShotGalleryModel
    /// Encargo en agente: el «no hay puerto» se explica distinto.
    var isAgent = false

    @State private var expanded = false
    @State private var mode = WebShotCompareMode.sideBySide
    @State private var preview: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            notes
            if !model.shots.shots.isEmpty {
                DisclosureGroup(isExpanded: $expanded) {
                    content.padding(.top, 6)
                } label: {
                    Label(title, systemImage: "photo.on.rectangle.angled").font(.callout)
                }
            }
        }
        .quickLookPreview($preview)
    }

    private var title: String {
        String(localized: "Capturas de la web (\(model.shots.shots.count))")
    }

    @ViewBuilder
    private var notes: some View {
        ForEach(WebShotPhase.allCases, id: \.self) { (phase: WebShotPhase) in
            if let note = model.shots.notes[phase] {
                Label(noteText(phase, note), systemImage: note == .noBrowser ? "exclamationmark.triangle" : "info.circle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func noteText(_ phase: WebShotPhase, _ note: WebShotNote) -> String {
        let text = (note == .noPort && isAgent)
            ? String(localized: "No se capturó: el encargo trabaja en su propio worktree y no había ningún servidor web arrancado en él.")
            : note.text
        switch phase {
        case .before: return String(localized: "Antes: \(text)")
        case .after: return String(localized: "Después: \(text)")
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            WebShotGalleryPickers(model: model, mode: $mode)
            WebShotCompareView(model: model, mode: mode) { (shot: WebShot) in
                preview = model.temporaryFile(shot)
            }
        }
    }
}

/// Página, tamaño y modo de comparación.
private struct WebShotGalleryPickers: View {
    @Bindable var model: WebShotGalleryModel
    @Binding var mode: WebShotCompareMode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.shots.pages.count > 1 {
                Picker("Página", selection: $model.page) {
                    ForEach(model.shots.pages, id: \.page) { (item: (page: Int, route: String)) in
                        Text(item.route).tag(item.page)
                    }
                }
            }
            Picker("Tamaño", selection: $model.size) {
                ForEach(WebShotSize.allCases, id: \.self) { (size: WebShotSize) in
                    Text(size.label).tag(size)
                }
            }
            .pickerStyle(.segmented)
            Picker("Comparar", selection: $mode) {
                ForEach(WebShotCompareMode.allCases, id: \.self) { (item: WebShotCompareMode) in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.segmented)
        }
    }
}
