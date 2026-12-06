//
//  ClaudeTaskUndoView.swift
//  ArgosUI
//
//  «Deshacer lo que hizo este agente» (Mac e iPhone/iPad): la confirmación con los archivos
//  que cambiarían, el aviso de copia costosa y el resultado. La lógica es de
//  `CheckpointsModel.prepareUndo`: restaurar la marca que el servidor hizo al arrancar el
//  encargo, con la misma copia previa y comprobación por hash que los puntos por turno.
//

import SwiftUI

struct ClaudeTaskUndoDialogs: ViewModifier {
    let model: ClaudeTasksModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: confirmBinding) { confirmation }
            .alert("Guardar el estado actual costará", isPresented: heavyBinding) {
                Button("Continuar") {
                    guard let undo = model.undo, let heavy = undo.pendingHeavy else { return }
                    Task { await undo.prepareRestore(heavy.checkpoint, force: true) }
                }
                Button("Cancelar", role: .cancel) { model.undo?.cancelHeavy() }
            } message: {
                Text(CheckpointTexts.heavyMessage(model.undo?.pendingHeavy?.reason ?? ""))
            }
            .alert("No se pudo completar", isPresented: errorBinding) {
                Button("Aceptar", role: .cancel) {}
            } message: {
                Text(model.undo?.errorMessage ?? "")
            }
            .alert(model.undo?.notice ?? "", isPresented: noticeBinding) {
                Button("Aceptar", role: .cancel) {}
            }
    }

    @ViewBuilder
    private var confirmation: some View {
        if let undo = model.undo, let preview = undo.pendingRestore {
            ClaudeTaskUndoConfirmation(model: undo, preview: preview)
        }
    }

    private var confirmBinding: Binding<Bool> {
        Binding(get: { model.undo?.pendingRestore != nil }, set: { if !$0 { model.undo?.cancelRestore() } })
    }

    private var heavyBinding: Binding<Bool> {
        Binding(get: { model.undo?.pendingHeavy != nil }, set: { if !$0 { model.undo?.cancelHeavy() } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.undo?.errorMessage != nil }, set: { if !$0 { model.undo?.errorMessage = nil } })
    }

    private var noticeBinding: Binding<Bool> {
        Binding(get: { model.undo?.notice != nil }, set: { if !$0 { model.undo?.notice = nil } })
    }
}

struct ClaudeTaskUndoConfirmation: View {
    let model: CheckpointsModel
    let preview: CheckpointRestorePreview

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(CheckpointTexts.undoAgentTitle).font(.headline)
            Text(preview.checkpoint.title).foregroundStyle(.secondary).lineLimit(2)
            warnings
            List {
                pathSection(String(localized: "Se modificarán"), preview.modifies)
                pathSection(String(localized: "Se borrarán"), preview.deletes)
                pathSection(String(localized: "Se recrearán"), preview.recreates)
                pathSection(String(localized: "No se tocan (ignorados o repositorios anidados)"), preview.untouched)
            }
            .frame(minHeight: 200)
            Text(CheckpointTexts.undoAgentFootnote).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { model.cancelRestore() }
                Button("Deshacer", role: .destructive) { Task { await model.confirmRestore() } }
                    .disabled(!preview.canRestore || model.claudeIsWorking)
            }
        }
        .padding(20)
        .frame(minWidth: 320, minHeight: 360)
    }

    @ViewBuilder
    private var warnings: some View {
        if !preview.canRestore {
            Label(CheckpointTexts.conflictMessage(preview.conflicts), systemImage: "xmark.octagon")
                .foregroundStyle(.red)
        }
        if let warning = CheckpointTexts.commitsWarning(preview) {
            Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
        if model.claudeIsWorking {
            Label(CheckpointTexts.workingWarning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func pathSection(_ title: String, _ paths: [String]) -> some View {
        if !paths.isEmpty {
            Section {
                ForEach(paths.prefix(CheckpointTexts.maxListedPaths), id: \.self) { path in
                    Text(path).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                }
                if paths.count > CheckpointTexts.maxListedPaths {
                    Text("y \(paths.count - CheckpointTexts.maxListedPaths) más").foregroundStyle(.secondary)
                }
            } header: {
                Text("\(title) (\(paths.count))")
            }
        }
    }
}
