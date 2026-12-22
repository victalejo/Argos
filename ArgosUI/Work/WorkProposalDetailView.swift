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
            WorkProposalHeader(item: item)
            WorkProposalOrigin(item: item)
            WorkProposalPlan(item: item, reply: store.replyTrust(for: item.proposal.source, project: item.proposal.project?.id))
            if let reply = item.proposal.suggestedReply {
                WorkProposalReply(reply: reply)
            }
            #if !os(macOS)
            actions(item)
            #endif
            WorkChatTrustOffer(store: store, source: item.proposal.source, project: item.proposal.project,
                               target: launcher(WorkInbox.task(from: item.proposal)))
        }
        .formStyle(.grouped)
        .navigationTitle(Text(item.proposal.title))
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar(item) }
        #endif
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

    private func accept(_ item: WorkInboxItem) {
        store.accept(item)
        onAccepted(item.target?.id ?? item.id)
    }

    private func acceptAndLaunch(_ item: WorkInboxItem, _ launch: (ULID) -> Void) {
        store.accept(item)
        launch(item.id)
    }

    /// Sin proyecto se elige; con uno por confirmar, el editor lo trae ya puesto.
    private func chooseProjectTitle(_ item: WorkInboxItem) -> String {
        item.proposal.project == nil
            ? String(localized: "Elegir proyecto y aceptar…")
            : String(localized: "Confirmar proyecto y aceptar…")
    }

    #if os(macOS)
    /// Mac: las acciones abajo, siempre a mano. ↵ hace la principal y ⌘⌫ descarta.
    private func actionBar(_ item: WorkInboxItem) -> some View {
        HStack(spacing: 8) {
            Text("↵ aceptar · ⌘⌫ descartar")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Descartar con motivo…") { rejecting = true }
                .keyboardShortcut(.delete, modifiers: .command)
            if let target = item.target {
                Button("Crear una tarea aparte…") { editing = true }
                Button("Añadir como comentario") {
                    store.accept(item)
                    onAccepted(target.id)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            } else if WorkProposalStyle.hasSureProject(item.proposal) {
                Button("Editar…") { editing = true }
                if let onAcceptedLaunch {
                    Button("Aceptar sin lanzar") { accept(item) }
                    Button("Aceptar y lanzar") { acceptAndLaunch(item, onAcceptedLaunch) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Aceptar") { accept(item) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                Button(chooseProjectTitle(item)) { editing = true }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
    #else
    private func actions(_ item: WorkInboxItem) -> some View {
        Section {
            if let target = item.target {
                Button {
                    store.accept(item)
                    onAccepted(target.id)
                } label: { Label("Añadir como comentario a la tarea", systemImage: "text.bubble") }
                Button { editing = true } label: { Label("Crear una tarea aparte…", systemImage: "plus.circle") }
            } else if WorkProposalStyle.hasSureProject(item.proposal) {
                if let onAcceptedLaunch {
                    Button { acceptAndLaunch(item, onAcceptedLaunch) } label: { Label("Aceptar y lanzar", systemImage: "sparkles") }
                    Button { accept(item) } label: { Label("Aceptar sin lanzar", systemImage: "checkmark.circle") }
                } else {
                    Button { accept(item) } label: { Label("Aceptar", systemImage: "checkmark.circle") }
                }
                Button { editing = true } label: { Label("Editar y aceptar…", systemImage: "pencil.circle") }
            } else {
                Button { editing = true } label: { Label(chooseProjectTitle(item), systemImage: "folder.badge.plus") }
            }
            Button(role: .destructive) { rejecting = true } label: { Label("Descartar con motivo…", systemImage: "xmark.circle") }
        } footer: {
            if !item.followups.isEmpty {
                Text("Sus seguimientos se aceptan o descartan con ella.")
            }
        }
    }
    #endif
}

/// Qué se pide: el tipo, el canal y cuándo llegó; el título y el detalle de la oficina.
private struct WorkProposalHeader: View {
    let item: WorkInboxItem

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(kicker)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .textCase(.uppercase)
                Text(item.proposal.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                if !item.proposal.detail.isEmpty {
                    Text(item.proposal.detail)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if WorkProposalStyle.isUrgent(item) {
                    Label("Urgente", systemImage: "flag.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// «Tarea propuesta · WhatsApp · 16 dic, 11:20».
    private var kicker: String {
        var parts = [WorkProposalStyle.kindName(item.proposal.kind)]
        if let source = item.proposal.source { parts.append(WorkTaskStyle.channelName(source.kind)) }
        parts.append(item.proposal.createdAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: WorkCalendar.zone)))
        return parts.joined(separator: " · ")
    }
}

/// Cómo se hará: proyecto (o tarea a la que se suma), quién la hace, para cuándo y qué pasa al terminar.
private struct WorkProposalPlan: View {
    let item: WorkInboxItem
    /// Política de respuestas del chat de origen, si la hay.
    let reply: WorkReplyTrust?

    var body: some View {
        Section("Cómo se hará") {
            if let target = item.target {
                LabeledContent("Se suma a la tarea", value: target.title)
            } else if let project = item.proposal.project, item.proposal.projectUnsure {
                LabeledContent("Proyecto") {
                    Text("\(project.name) · por confirmar").foregroundStyle(.orange)
                }
            } else if let project = item.proposal.project {
                LabeledContent("Proyecto", value: "\(project.name) · \(project.node)")
                // Aceptada queda a tu nombre; la hace Claude solo si la lanzas.
                LabeledContent("La hace", value: String(localized: "Claude Code, si la lanzas"))
            } else {
                LabeledContent("Proyecto") { Text("Sin elegir").foregroundStyle(.orange) }
            }
            if let due = item.proposal.due, let label = WorkTaskStyle.dueLabel(due) {
                LabeledContent("Para cuándo", value: label)
            }
            if let priority = item.proposal.priority {
                LabeledContent("Prioridad", value: WorkTaskStyle.priorityName(priority))
            }
            if let answer = whenDone {
                LabeledContent("Al terminar", value: answer)
            }
        }
    }

    /// «Responder a Andrés · borrador para aprobar» si llegó por un canal que Argos responde.
    private var whenDone: String? {
        guard item.target == nil, let source = item.proposal.source, WorkReplies.channels.contains(source.kind) else { return nil }
        let who = source.from ?? source.chat ?? WorkTaskStyle.channelName(source.kind)
        if reply?.auto == true {
            return String(localized: "Responder a \(who) · se envía sola")
        }
        return String(localized: "Responder a \(who) · borrador para aprobar")
    }
}

/// De dónde salió: los mensajes que la motivaron y sus seguimientos.
private struct WorkProposalOrigin: View {
    let item: WorkInboxItem

    var body: some View {
        Section("De dónde sale") {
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

/// Acuse de recibo que sugiere la oficina: se copia o se comparte (el que sale solo es el
/// texto fijo de la política de respuestas del chat).
private struct WorkProposalReply: View {
    let reply: String

    var body: some View {
        Section {
            Text(reply).textSelection(.enabled)
            ShareLink(item: reply) { Label("Compartir respuesta", systemImage: "square.and.arrow.up") }
        } header: {
            Text("Respuesta sugerida")
        } footer: {
            Text("Es una sugerencia: cópiala o compártela. Para que la oficina acuse recibo sola al aceptar, actívalo en las respuestas de este chat.")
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
