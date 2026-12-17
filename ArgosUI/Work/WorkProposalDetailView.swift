//
//  WorkProposalDetailView.swift
//  ArgosUI
//
//  Una propuesta de la Bandeja: qué se pide, la cita de quién lo pidió, sus seguimientos y
//  la respuesta sugerida; aceptarla (tal cual o editada) o descartarla, y confiar en su chat
//  para que lo siguiente se acepte y se lance solo. Lee la propuesta viva del almacén por id.
//

import SwiftUI

struct WorkProposalDetailView: View {
    let store: WorkLogStore
    let proposalID: ULID
    let projects: [WorkTask.ProjectRef]
    /// Tras aceptar: el id de la tarea creada o comentada (para abrirla).
    let onAccepted: (ULID) -> Void
    /// Tras «Aceptar y lanzar»: el id de la tarea creada (se abre con la hoja de lanzar).
    var onAcceptedLaunch: ((ULID) -> Void)?
    /// Servidor y conexión del proyecto, para confiar en el chat (nil si no está en este dispositivo).
    var launcher: (WorkTask) -> WorkTaskLaunchTarget? = { _ in nil }
    @State private var editing = false
    @State private var rejecting = false
    @State private var reason = ""

    var body: some View {
        if let item = store.inboxItem(proposalID) {
            content(item)
        } else if let proposal = store.proposal(proposalID) {
            WorkProposalClosedView(store: store, proposal: proposal, onOpenTask: onAccepted,
                                   target: launcher(WorkInbox.task(from: proposal)))
        } else {
            ContentUnavailableView("La propuesta ya no está", systemImage: "questionmark.circle")
        }
    }

    private func content(_ item: WorkInboxItem) -> some View {
        Form {
            WorkProposalSummary(item: item)
            WorkProposalOrigin(item: item)
            if let reply = item.proposal.suggestedReply {
                WorkProposalReply(reply: reply)
            }
            actions(item)
            WorkChatTrustOffer(store: store, source: item.proposal.source, project: item.proposal.project,
                               target: launcher(WorkInbox.task(from: item.proposal)))
        }
        .formStyle(.grouped)
        .navigationTitle(Text(item.proposal.title))
        .sheet(isPresented: $editing) {
            WorkTaskEditor(form: WorkTaskForm(draft: WorkInbox.draft(of: item.proposal)), isNew: true, projects: projects) { form in
                store.accept(item, draft: form.draft(projects: projects))
                onAccepted(item.id)
            }
        }
        .alert("¿Por qué la descartas?", isPresented: $rejecting) {
            TextField("Motivo (opcional)", text: $reason)
            Button("Descartar", role: .destructive) {
                store.reject(item, reason: reason)
                reason = ""
            }
            Button("Cancelar", role: .cancel) { reason = "" }
        } message: {
            Text("El motivo ayuda a la oficina a no proponer cosas así.")
        }
    }

    private func actions(_ item: WorkInboxItem) -> some View {
        Section {
            if let target = item.target {
                Button {
                    store.accept(item)
                    onAccepted(target.id)
                } label: { Label("Añadir como comentario a la tarea", systemImage: "text.bubble") }
                Button { editing = true } label: { Label("Crear una tarea aparte…", systemImage: "plus.circle") }
            } else if item.proposal.project != nil {
                Button {
                    store.accept(item)
                    onAccepted(item.id)
                } label: { Label("Aceptar", systemImage: "checkmark.circle") }
                if let onAcceptedLaunch {
                    Button {
                        store.accept(item)
                        onAcceptedLaunch(item.id)
                    } label: { Label("Aceptar y lanzar con agente…", systemImage: "sparkles") }
                }
                Button { editing = true } label: { Label("Editar y aceptar…", systemImage: "pencil.circle") }
            } else {
                Button { editing = true } label: { Label("Elegir proyecto y aceptar…", systemImage: "folder.badge.plus") }
            }
            Button(role: .destructive) { rejecting = true } label: { Label("Descartar…", systemImage: "xmark.circle") }
        } footer: {
            if !item.followups.isEmpty {
                Text("Sus seguimientos se aceptan o descartan con ella.")
            }
        }
    }
}

/// Qué se pide: tipo, proyecto o tarea destino, fecha, prioridad y detalle.
private struct WorkProposalSummary: View {
    let item: WorkInboxItem

    var body: some View {
        Section {
            LabeledContent("Tipo", value: WorkProposalStyle.kindName(item.proposal.kind))
            if let target = item.target {
                LabeledContent("Para la tarea", value: target.title)
            } else if let project = item.proposal.project {
                LabeledContent("Proyecto", value: project.name)
            }
            if let due = item.proposal.due, let label = WorkTaskStyle.dueLabel(due) {
                LabeledContent("Vence", value: label)
            }
            if let priority = item.proposal.priority {
                LabeledContent("Prioridad", value: WorkTaskStyle.priorityName(priority))
            }
            if !item.proposal.detail.isEmpty {
                Text(item.proposal.detail).textSelection(.enabled)
            }
        }
    }
}

/// De dónde salió, la cita literal y los seguimientos.
private struct WorkProposalOrigin: View {
    let item: WorkInboxItem

    var body: some View {
        Section("Origen") {
            if let source = item.proposal.source {
                WorkSourceQuote(source: source)
            }
            ForEach(item.followups) { (followup: WorkProposal) in
                VStack(alignment: .leading, spacing: 4) {
                    Text(followup.title).font(.callout)
                    if let reason = followup.mergedReason {
                        Label("Unida por la oficina: \(reason)", systemImage: "arrow.triangle.merge")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let source = followup.source {
                        WorkSourceQuote(source: source)
                    }
                }
            }
        }
    }
}

/// Borrador de acuse de recibo. En la fase 2 Argos no envía: se copia o se comparte.
private struct WorkProposalReply: View {
    let reply: String

    var body: some View {
        Section {
            Text(reply).textSelection(.enabled)
            ShareLink(item: reply) { Label("Compartir respuesta", systemImage: "square.and.arrow.up") }
        } header: {
            Text("Respuesta sugerida")
        } footer: {
            Text("Argos aún no envía respuestas: cópiala o compártela.")
        }
    }
}

/// Origen y cita de una fuente («WhatsApp · Equipo, de Lina» y «…»).
struct WorkSourceQuote: View {
    let source: WorkTask.Source

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(WorkTaskStyle.sourceLabel(source))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let quote = source.quote {
                Text("«\(quote)»")
                    .font(.callout)
                    .italic()
                    .textSelection(.enabled)
            }
        }
    }
}

/// Una propuesta ya aceptada, descartada, resuelta por la oficina o que va dentro de otra.
private struct WorkProposalClosedView: View {
    let store: WorkLogStore
    let proposal: WorkProposal
    let onOpenTask: (ULID) -> Void
    let target: WorkTaskLaunchTarget?

    var body: some View {
        Form {
            Section {
                LabeledContent("Estado", value: status)
                if let source = proposal.source {
                    WorkSourceQuote(source: source)
                }
                if let task = store.task(proposal.id) {
                    Button("Ver la tarea") { onOpenTask(task.id) }
                }
            }
            if case .resolved(_, _, _, let quote) = proposal.status {
                resolvedSection(quote: quote)
            }
            WorkChatTrustOffer(store: store, source: proposal.source, project: proposal.project, target: target)
        }
        .formStyle(.grouped)
        .navigationTitle(Text(proposal.title))
    }

    private func resolvedSection(quote: String?) -> some View {
        Section {
            if let quote {
                Text("«\(quote)»").font(.callout).italic().textSelection(.enabled)
            }
            Button { store.reopen(proposal) } label: {
                Label("Devolver a la Bandeja", systemImage: "arrow.uturn.backward")
            }
        } header: {
            Text("Lo que dijiste")
        } footer: {
            Text("La oficina la dio por hecha por tu mensaje. Si no es así, devuélvela a la Bandeja.")
        }
    }

    private var status: String {
        switch proposal.status {
        case .open: return String(localized: "Seguimiento de otra propuesta")
        case .accepted: return String(localized: "Aceptada")
        case .rejected(_, _, let reason?): return String(localized: "Descartada: \(reason)")
        case .rejected: return String(localized: "Descartada")
        case .resolved(_, _, let reason?, _): return String(localized: "Resuelta por la oficina: \(reason)")
        case .resolved: return String(localized: "Resuelta por la oficina")
        }
    }
}
