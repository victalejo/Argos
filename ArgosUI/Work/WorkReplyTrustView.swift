//
//  WorkReplyTrustView.swift
//  ArgosUI
//
//  Responder solo en un chat de WhatsApp (Mac e iPhone/iPad, Argos 3.0 fase 4b): las
//  respuestas que redacte Comunicación salen sin preguntar y, al aceptarse una tarea de ese
//  chat, un acuse de recibo con un texto fijo. Antes de firmar se dice el riesgo en una frase;
//  después, la tarea y la respuesta muestran lo que hace el chat y dejan cambiarlo o quitarlo
//  (quitarlo no pide firma).
//

import SwiftUI

/// En una tarea de WhatsApp (o su respuesta): lo que se envía solo en su chat, o la opción de activarlo.
struct WorkReplyTrustOffer: View {
    let store: WorkLogStore
    let task: WorkTask
    /// Conexión con el servidor que lee WhatsApp (se pide al pulsar).
    let replier: () -> (any WorkTransport)?
    @State private var editing: WorkReplyTrustSheetItem?

    /// Se puede: viene de un chat de WhatsApp con id y tiene proyecto.
    static func applies(to task: WorkTask) -> Bool {
        guard let source = task.source else { return false }
        return task.project != nil && WorkSourceTrust.kinds.contains(source.kind) && source.chatID != nil
    }

    var body: some View {
        content
            .sheet(item: $editing) { (item: WorkReplyTrustSheetItem) in
                WorkReplyTrustSheet(model: WorkReplyTrustModel(task: task, store: store, office: item.office))
            }
    }

    @ViewBuilder
    private var content: some View {
        if let policy = store.replyTrust(for: task.source, project: task.project?.id) {
            WorkReplyTrustSection(policy: policy, ack: task.ack, onEdit: { open() },
                                  onRemove: { (policy: WorkReplyTrust) in store.removeReplyTrust(policy) })
        } else {
            Section {
                if let ack = task.ack {
                    WorkAckRow(ack: ack)
                }
                Button { open() } label: {
                    Label("Responder solo en este chat…", systemImage: "bubble.left.and.text.bubble.right")
                }
            } footer: {
                Text("Las respuestas de este chat pueden salir sin que las revises, y puedes avisar con un texto fijo cuando aceptas lo que pide.")
            }
        }
    }

    private func open() {
        editing = WorkReplyTrustSheetItem(office: replier())
    }
}

/// Lo que abre la hoja: la conexión con la oficina en ese momento.
struct WorkReplyTrustSheetItem: Identifiable {
    let id = UUID()
    let office: (any WorkTransport)?
}

/// El chat responde solo: qué hace y cómo cambiarlo o dejar de hacerlo.
struct WorkReplyTrustSection: View {
    let policy: WorkReplyTrust
    let ack: WorkAck?
    let onEdit: () -> Void
    let onRemove: (WorkReplyTrust) -> Void
    @State private var confirming = false

    var body: some View {
        Section {
            if policy.auto {
                Label("Las respuestas a «\(policy.chatName)» salen sin preguntar", systemImage: "paperplane.circle")
            }
            if !policy.ack.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Acuse de recibo al aceptar", systemImage: "checkmark.message")
                    Text(policy.ack).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            if let ack {
                WorkAckRow(ack: ack)
            }
            Button("Cambiar…", action: onEdit)
            Button("Dejar de responder solo en este chat", role: .destructive) { confirming = true }
        } header: {
            Text("Respuestas sin preguntar")
        }
        .confirmationDialog("¿Dejar de responder solo en este chat?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Dejar de responder solo", role: .destructive) { onRemove(policy) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Las respuestas a «\(policy.chatName)» volverán a esperar a que las revises y no se enviará el acuse de recibo.")
        }
    }
}

/// El acuse que ya se envió por esta tarea.
struct WorkAckRow: View {
    let ack: WorkAck

    var body: some View {
        LabeledContent("Acuse enviado", value: ack.at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened,
                                                                                 timeZone: WorkCalendar.zone)))
    }
}

/// Hoja para responder solo en un chat: el riesgo, qué se envía y la confirmación del dueño.
struct WorkReplyTrustSheet: View {
    @State private var model: WorkReplyTrustModel
    @Environment(\.dismiss) private var dismiss

    init(model: WorkReplyTrustModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            form
                .navigationTitle("Responder solo en este chat")
                .toolbar { toolbar }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 420)
        #endif
    }

    private var form: some View {
        Form {
            Section {
                Label {
                    Text("Lo que escriba alguien en «\(model.chat)», o quien controle el central, puede influir en lo que se le contesta desde tu WhatsApp sin que lo revises.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            } footer: {
                Text("Solo lo que llegue desde ahora. Para firmarlo tendrás que confirmar que eres tú.")
            }
            Section {
                Toggle("Enviar las respuestas sin preguntar", isOn: $model.auto)
            } footer: {
                Text("Cuando una tarea de este chat queda hecha, el borrador de Comunicación sale tal cual a los pocos minutos.")
            }
            ackSection
            if !model.hasOffice {
                Section { Text("Para firmarlo, añade en este dispositivo el servidor de la oficina.").foregroundStyle(.orange) }
            }
            if let error = model.error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    private var ackSection: some View {
        Section {
            TextField("Acuse de recibo (opcional)", text: $model.ack, axis: .vertical)
                .lineLimit(2...6)
        } header: {
            Text("Acuse de recibo")
        } footer: {
            if model.isAckTooLong {
                Text("Es demasiado largo: como mucho 500 caracteres.").foregroundStyle(.orange)
            } else {
                Text("Se envía, citando su mensaje, cuando aceptas una tarea de este chat (también si se acepta sola). Por ejemplo: «Recibido, ya lo estoy revisando».")
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancelar") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            if model.saving {
                ProgressView()
            } else {
                Button("Firmar") {
                    Task { if await model.save() { dismiss() } }
                }
                .disabled(!model.canSave)
            }
        }
    }
}
