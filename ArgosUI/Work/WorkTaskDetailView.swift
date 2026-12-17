//
//  WorkTaskDetailView.swift
//  ArgosUI
//
//  Una tarea: sus datos, los cambios de estado (empezar, bloquear, hecha, descartar,
//  reabrir), lanzarla con un agente y sus ejecuciones, la respuesta a quien la pidió, los
//  comentarios y editarla. Lee la tarea viva del almacén por id.
//

import SwiftUI

struct WorkTaskDetailView: View {
    let store: WorkLogStore
    let taskID: ULID
    let projects: [WorkTask.ProjectRef]
    /// Servidor y conexión para lanzarla (nil si su servidor no está en este dispositivo). Se
    /// pide al pulsar, no al pintar: en el iPhone puede abrir la conexión de ese servidor.
    var launcher: (WorkTask) -> WorkTaskLaunchTarget? = { _ in nil }
    /// Abre la hoja de lanzar al entrar (tras «Aceptar y lanzar»).
    var launchOnAppear = false
    /// Conexión con el servidor que lee WhatsApp (para responder solo en un chat).
    var replier: () -> (any WorkTransport)? = { nil }
    @State private var launching: WorkTaskLaunchTarget?
    @State private var askedToLaunch = false
    @State private var launchUnavailable = false
    @State private var editing = false
    @State private var blocking = false
    @State private var blockReason = ""
    @State private var newComment = ""

    var body: some View {
        if let task = store.task(taskID) {
            content(task)
        } else {
            ContentUnavailableView("La tarea ya no está", systemImage: "questionmark.circle")
        }
    }

    private func content(_ task: WorkTask) -> some View {
        Form {
            summary(task)
            WorkTaskStateSection(task: task, onState: { setState($0, of: task) }, onBlock: { blocking = true })
            launchSection(task)
            if let policy = store.trust(covering: task) {
                WorkTaskTrustSection(task: task, policy: policy, onRemove: { (policy: WorkTaskTrust) in store.removeTrust(policy) })
            }
            if let policy = store.sourceTrust(for: task.source, project: task.project?.id) {
                WorkChatTrustSection(policy: policy, projectName: task.project?.name ?? policy.node,
                                     onRemove: { (policy: WorkSourceTrust) in store.removeSourceTrust(policy) })
            }
            WorkTaskRunsSection(runs: task.runs, onCancel: { (run: WorkRun) in store.cancelScheduled(run, of: task) })
            if WorkReplies.canReply(task) {
                WorkTaskReplySection(task: task, onRequest: { store.requestReply(for: task) })
            }
            if WorkReplyTrustOffer.applies(to: task) {
                WorkReplyTrustOffer(store: store, task: task, replier: replier)
            }
            comments(task)
        }
        .formStyle(.grouped)
        .navigationTitle(Text(task.title))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Editar") { editing = true }
            }
        }
        .sheet(item: $launching) { (target: WorkTaskLaunchTarget) in
            WorkTaskLaunchSheet(target: target, store: store)
        }
        .onAppear {
            guard launchOnAppear, !askedToLaunch else { return }
            askedToLaunch = true
            launch(task)
        }
        .sheet(isPresented: $editing) {
            WorkTaskEditor(form: WorkTaskForm(task: task), isNew: false, projects: projects) { form in
                store.edit(task, to: form.draft(projects: projects))
            }
        }
        .alert("¿Qué la bloquea?", isPresented: $blocking) {
            TextField("Motivo", text: $blockReason)
            Button("Bloquear") {
                store.setState(.blocked, of: task, reason: blockReason)
                blockReason = ""
            }
            Button("Cancelar", role: .cancel) { blockReason = "" }
        }
    }

    @ViewBuilder
    private func launchSection(_ task: WorkTask) -> some View {
        if task.state.isOpen, let project = task.project, !task.runs.contains(where: { $0.phase != .finished }) {
            Section {
                Button { launch(task) } label: {
                    Label(task.runs.isEmpty ? "Lanzar con agente…" : "Lanzar de nuevo…", systemImage: "sparkles")
                }
            } footer: {
                if launchUnavailable {
                    Text("Para lanzarla, añade en este dispositivo el servidor «\(project.node)».")
                }
            }
        }
    }

    private func summary(_ task: WorkTask) -> some View {
        Section {
            LabeledContent("Estado", value: WorkTaskStyle.stateName(task.state))
            if let reason = task.blockedReason {
                LabeledContent("Bloqueada por", value: WorkRunStyle.blockedReason(reason))
            }
            if let project = task.project {
                LabeledContent("Proyecto", value: project.name)
            }
            if let due = task.due, let label = WorkTaskStyle.dueLabel(due) {
                LabeledContent("Vence", value: label)
            }
            if let recurrence = task.recurrence {
                LabeledContent("Repetición", value: WorkTaskStyle.repeatLabel(recurrence))
            }
            if let priority = task.priority {
                LabeledContent("Prioridad", value: WorkTaskStyle.priorityName(priority))
            }
            if !task.notes.isEmpty {
                Text(task.notes).textSelection(.enabled)
            }
            WorkTaskSourceView(task: task)
        }
    }

    private func comments(_ task: WorkTask) -> some View {
        Section("Comentarios") {
            ForEach(task.comments, id: \.id) { comment in
                VStack(alignment: .leading, spacing: 2) {
                    Text(comment.text).textSelection(.enabled)
                    Text(comment.at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: WorkCalendar.zone)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                TextField("Añadir un comentario", text: $newComment, axis: .vertical)
                Button("Enviar") {
                    store.comment(newComment, on: task)
                    newComment = ""
                }
                .disabled(newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func launch(_ task: WorkTask) {
        let target = launcher(task)
        launchUnavailable = target == nil
        launching = target
    }

    private func setState(_ state: WorkTask.State, of task: WorkTask) {
        store.setState(state, of: task)
    }
}

/// Botones de estado según el estado actual.
private struct WorkTaskStateSection: View {
    let task: WorkTask
    let onState: (WorkTask.State) -> Void
    let onBlock: () -> Void

    var body: some View {
        Section {
            if task.state.isOpen {
                Button { onState(.done) } label: { Label("Marcar como hecha", systemImage: "checkmark.circle") }
                if task.state != .running {
                    Button { onState(.running) } label: { Label("Empezar", systemImage: "play.circle") }
                }
                if task.state == .blocked {
                    Button { onState(.pending) } label: { Label("Desbloquear", systemImage: "lock.open") }
                } else {
                    Button(action: onBlock) { Label("Bloquear…", systemImage: "hand.raised") }
                }
                Button(role: .destructive) { onState(.dropped) } label: { Label("Descartar", systemImage: "xmark.circle") }
            } else {
                Button { onState(.pending) } label: { Label("Reabrir", systemImage: "arrow.uturn.backward.circle") }
            }
        }
    }
}

/// De dónde salió la tarea (WhatsApp, Gmail, repetición…), si no es manual.
private struct WorkTaskSourceView: View {
    let task: WorkTask

    var body: some View {
        if let source = task.source, source.kind != "manual" {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Origen", value: WorkTaskStyle.sourceLabel(source))
                if let quote = source.quote {
                    Text("«\(quote)»")
                        .font(.callout)
                        .italic()
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }
}
