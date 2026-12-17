//
//  WorkChatTrustView.swift
//  ArgosUI
//
//  Confiar en un chat de WhatsApp de un proyecto (Mac e iPhone/iPad): lo que la oficina proponga
//  desde ahí se acepta y se lanza solo en el servidor del proyecto. Antes de firmar se dice el
//  riesgo en una frase; después, la propuesta y la tarea muestran que su chat se lanza solo y
//  dejan quitarlo (sin firma).
//

import SwiftUI

/// En una propuesta: si su chat ya se lanza solo, el estado; si no, la opción de confiar en él.
struct WorkChatTrustOffer: View {
    let store: WorkLogStore
    let source: WorkTask.Source?
    let project: WorkTask.ProjectRef?
    /// Servidor y conexión del proyecto (con la tarea que crearía aceptar la propuesta).
    let target: WorkTaskLaunchTarget?
    @State private var trusting: WorkTaskLaunchTarget?

    var body: some View {
        if let policy = store.sourceTrust(for: source, project: project?.id) {
            WorkChatTrustSection(policy: policy, projectName: project?.name ?? policy.node,
                                 onRemove: { (policy: WorkSourceTrust) in store.removeSourceTrust(policy) })
        } else if let target, let source, WorkSourceTrust.kinds.contains(source.kind), source.chatID != nil {
            Section {
                Button { trusting = target } label: {
                    Label("Aceptar y lanzar solo lo de este chat…", systemImage: "bolt.badge.checkmark")
                }
            } footer: {
                Text("Lo que pida este chat en este proyecto se aceptará y lanzará sin pasar por la Bandeja.")
            }
            .sheet(item: $trusting) { (target: WorkTaskLaunchTarget) in
                WorkChatTrustSheet(target: target, store: store)
            }
        }
    }
}

/// Hoja de confianza en un chat: el riesgo, si sube a main y la confirmación del dueño.
struct WorkChatTrustSheet: View {
    @State private var model: WorkTaskLaunchModel
    @Environment(\.dismiss) private var dismiss

    init(target: WorkTaskLaunchTarget, store: WorkLogStore) {
        _model = State(initialValue: WorkTaskLaunchModel(target: target, store: store))
    }

    var body: some View {
        NavigationStack {
            form
                .navigationTitle("Lanzar solo lo de este chat")
                .toolbar { toolbar }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 360)
        #endif
    }

    private var chat: String { model.task.source?.chat ?? model.task.source?.chatID ?? "" }
    private var projectName: String { model.task.project?.name ?? model.target.node }

    private var form: some View {
        Form {
            Section {
                Label {
                    Text("Cualquiera en «\(chat)», o quien controle el central, podrá hacer que un agente trabaje en \(projectName) sin que lo revises.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                LabeledContent("Servidor", value: model.target.node)
            } footer: {
                Text("Solo el trabajo nuevo que llegue desde ahora: las preguntas y los seguimientos siguen esperando en la Bandeja. Para firmarlo tendrás que confirmar que eres tú.")
            }
            Section {
                ClaudeTaskModelPicker(choice: $model.options.modelChoice)
                Toggle("Subir a main si el revisor lo aprueba", isOn: $model.options.push)
            }
            if let error = model.error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancelar") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            if model.launching {
                ProgressView()
            } else {
                Button("Confiar") {
                    Task { if await model.trustChat() { dismiss() } }
                }
            }
        }
    }
}

/// Lo de este chat se acepta y se lanza solo: dónde y cómo dejar de hacerlo.
struct WorkChatTrustSection: View {
    let policy: WorkSourceTrust
    let projectName: String
    let onRemove: (WorkSourceTrust) -> Void
    @State private var confirming = false

    var body: some View {
        Section {
            Label("Lo de «\(policy.chatName)» se acepta y se lanza solo", systemImage: "bolt.badge.checkmark")
            Button("Dejar de lanzar solo lo de este chat", role: .destructive) { confirming = true }
        } footer: {
            Text(footer)
        }
        .confirmationDialog("¿Dejar de lanzar solo lo de este chat?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Dejar de lanzarlo solo", role: .destructive) { onRemove(policy) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Lo que llegue de «\(policy.chatName)» volverá a esperar en la Bandeja.")
        }
    }

    private var footer: String {
        policy.push
            ? String(localized: "En \(policy.node), para \(projectName). Sube a main si el revisor lo aprueba.")
            : String(localized: "En \(policy.node), para \(projectName). No sube a main.")
    }
}
