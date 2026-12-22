//
//  WorkTaskDetailView.swift
//  ArgosUI
//
//  Una tarea: su estado y las acciones principales arriba, el resumen del agente, la línea de
//  tiempo (de dónde salió, ejecuciones, comentarios, respuesta) y los detalles; en un Mac ancho,
//  los detalles van al lado. Lanzarla, pedir un cambio, confiar en ella y editarla. Lee la
//  tarea viva del almacén por id.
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
    @State private var askingChange = false
    @State private var change = ""
    @State private var answer = ""
    @State private var answering = false
    @State private var answerNote: String?

    /// A partir de este ancho, en el Mac, los detalles van en una columna al lado.
    static let sideBySideWidth: CGFloat = 860

    var body: some View {
        if let task = store.task(taskID) {
            content(task)
        } else {
            ContentUnavailableView("La tarea ya no está", systemImage: "questionmark.circle")
        }
    }

    private func content(_ task: WorkTask) -> some View {
        layout(task)
            .navigationTitle(Text(task.title))
            #if os(iOS)
            // El título ya va en la cabecera: arriba, pequeño.
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { toolbar(task) }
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
            .alert("¿Qué quieres que cambie?", isPresented: $askingChange) {
                TextField("Lo que hay que cambiar", text: $change, axis: .vertical)
                Button("Seguir") { requestChange(task) }
                Button("Cancelar", role: .cancel) { change = "" }
            } message: {
                Text("Se lo lleva al mismo agente, que sigue en su rama. Si ya no está, queda como comentario y lanzas uno nuevo que lo lee.")
            }
    }

    @ViewBuilder
    private func layout(_ task: WorkTask) -> some View {
        #if os(macOS)
        GeometryReader { (proxy: GeometryProxy) in
            if proxy.size.width >= Self.sideBySideWidth {
                HStack(spacing: 0) {
                    Form { mainSections(task) }.formStyle(.grouped)
                    Divider()
                    Form { sideSections(task) }
                        .formStyle(.grouped)
                        .frame(width: 330)
                }
            } else {
                Form {
                    mainSections(task)
                    sideSections(task)
                }
                .formStyle(.grouped)
            }
        }
        #else
        Form {
            mainSections(task)
            sideSections(task)
        }
        .formStyle(.grouped)
        #endif
    }

    @ViewBuilder
    private func mainSections(_ task: WorkTask) -> some View {
        WorkTaskHeader(task: task, launchUnavailable: launchUnavailable,
                       onDone: { store.setState(.done, of: task) },
                       onReopen: { store.setState(.pending, of: task) },
                       onLaunch: canLaunch(task) ? { launch(task) } : nil,
                       onChange: canAskChange(task) ? { askingChange = true } : nil)
        if let run = task.runs.last(where: { $0.summary?.isEmpty == false }), let summary = run.summary {
            WorkTaskSummarySection(summary: summary, number: (task.runs.firstIndex(of: run) ?? 0) + 1,
                                   engine: run.engine)
        }
        if task.state == .review, WorkRunContinuation.target(task) != nil {
            WorkTaskAnswerSection(answer: $answer, busy: answering, note: answerNote,
                                  onAnswer: { send(answer, to: task) },
                                  onDone: { store.setState(.done, of: task) })
        }
        timeline(task)
    }

    @ViewBuilder
    private func sideSections(_ task: WorkTask) -> some View {
        WorkTaskFacts(task: task)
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
    }

    private func timeline(_ task: WorkTask) -> some View {
        Section("Línea de tiempo") {
            ForEach(WorkTaskTimeline.entries(task)) { (entry: WorkTimelineEntry) in
                WorkTimelineRow(entry: entry, task: task)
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

    @ToolbarContentBuilder
    private func toolbar(_ task: WorkTask) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Editar…") { editing = true }
                if task.state.isOpen {
                    if task.state != .running {
                        Button("Empezar") { store.setState(.running, of: task) }
                    }
                    if task.state == .blocked {
                        Button("Desbloquear") { store.setState(.pending, of: task) }
                    } else {
                        Button("Bloquear…") { blocking = true }
                    }
                    Divider()
                    Button("Descartar", role: .destructive) { store.setState(.dropped, of: task) }
                }
            } label: {
                Label("Más", systemImage: "ellipsis.circle")
            }
        }
    }

    /// Abierta, con proyecto y sin otra ejecución en marcha.
    private func canLaunch(_ task: WorkTask) -> Bool {
        task.state.isOpen && task.project != nil && !task.runs.contains { $0.phase != .finished }
    }

    /// Ya la trabajó un agente y no hay otra ejecución en marcha.
    private func canAskChange(_ task: WorkTask) -> Bool {
        task.project != nil && !task.runs.isEmpty && !task.runs.contains { $0.phase != .finished }
    }

    /// Se lo lleva al mismo agente (`send`); si estaba cerrada, la reabre antes.
    private func requestChange(_ task: WorkTask) {
        let text = change.trimmingCharacters(in: .whitespacesAndNewlines)
        change = ""
        guard !text.isEmpty else { return }
        if let fresh = store.task(task.id), !fresh.state.isOpen { store.setState(.pending, of: fresh) }
        send(text, to: store.task(task.id) ?? task)
    }

    /// «Responder al agente»: el mismo agente sigue con la respuesta en su worktree y su rama. Si
    /// ya no está, la respuesta queda como comentario y se abre la hoja de lanzar uno nuevo,
    /// que la lee junto al resumen anterior. Pulsar es la confirmación: el agente sigue con los
    /// permisos de siempre.
    private func send(_ text: String, to task: WorkTask) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !answering else { return }
        guard let target = launcher(task) else {
            launchUnavailable = true
            return
        }
        answering = true
        answerNote = nil
        let model = WorkTaskLaunchModel(target: target, store: store)
        Task { @MainActor in
            let outcome = await model.answer(text)
            answering = false
            switch outcome {
            case .continued:
                answer = ""
            case .relaunch:
                answer = ""
                if let fresh = store.task(task.id) { launch(fresh) }
            case .failed:
                answerNote = model.error
            }
        }
    }

    private func launch(_ task: WorkTask) {
        let target = launcher(task)
        launchUnavailable = target == nil
        launching = target
    }
}

/// Estado, título, cuándo se creó y cerró, y las acciones principales.
private struct WorkTaskHeader: View {
    let task: WorkTask
    let launchUnavailable: Bool
    let onDone: () -> Void
    let onReopen: () -> Void
    let onLaunch: (() -> Void)?
    let onChange: (() -> Void)?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(WorkTaskStyle.stateName(task.state))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WorkTaskStyle.color(for: task.state))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(WorkTaskStyle.color(for: task.state).opacity(0.12), in: Capsule())
                    if let reason = task.blockedReason {
                        Text(WorkRunStyle.blockedReason(reason))
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                }
                Text(task.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                actions
            }
            .padding(.vertical, 4)
        } footer: {
            if launchUnavailable, let project = task.project {
                Text("Para lanzarla, añade en este dispositivo el servidor «\(project.node)».")
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if task.state.isOpen {
                Button("Marcar como hecha", systemImage: "checkmark.circle", action: onDone)
            } else {
                Button("Reabrir", systemImage: "arrow.uturn.backward.circle", action: onReopen)
            }
            if let onChange {
                Button("Pedir un cambio a Claude…", systemImage: "arrow.triangle.2.circlepath", action: onChange)
            } else if let onLaunch {
                Button("Lanzar con agente…", systemImage: "sparkles", action: onLaunch)
                    .buttonStyle(.borderedProminent)
            }
        }
        .buttonStyle(.bordered)
        .padding(.top, 4)
    }

    /// «Creada 15 dic, 16:02 · cerrada 16 dic, 9:41 · 2 ejecuciones».
    private var meta: String {
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: WorkCalendar.zone)
        var parts = [String(localized: "Creada \(task.createdAt.formatted(style))")]
        if !task.state.isOpen { parts.append(String(localized: "cerrada \(task.updatedAt.formatted(style))")) }
        if !task.runs.isEmpty { parts.append(String(localized: "\(task.runs.count) ejecuciones")) }
        return parts.joined(separator: " · ")
    }
}

/// «Responder al agente»: lo que contestas a lo que dijo al terminar (una duda, una pregunta,
/// algo pendiente) va al mismo agente, que sigue; o la das por buena.
private struct WorkTaskAnswerSection: View {
    @Binding var answer: String
    let busy: Bool
    let note: String?
    let onAnswer: () -> Void
    let onDone: () -> Void

    var body: some View {
        Section {
            TextField("Tu respuesta", text: $answer, axis: .vertical)
                .lineLimit(2...8)
            buttons
            if let note {
                Text(note).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Te toca")
        } footer: {
            Text("Si el agente pregunta algo o dejó algo pendiente, contéstale aquí: el mismo agente sigue en su rama, con todo lo que ya sabe.")
        }
    }

    private var buttons: some View {
        HStack {
            Button("Responder y que siga", action: onAnswer)
                .buttonStyle(.borderedProminent)
                .disabled(busy || answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if busy { ProgressView().controlSize(.small) }
            Spacer()
            Button("Está bien: dar por hecha", action: onDone)
                .disabled(busy)
        }
    }
}

/// Lo que escribió el agente al terminar su última ejecución con resumen.
private struct WorkTaskSummarySection: View {
    let summary: String
    let number: Int
    let engine: String

    var body: some View {
        Section {
            Text(WorkSummaryText.attributed(summary))
                .textSelection(.enabled)
        } header: {
            Text("Resumen")
        } footer: {
            let name = CodingAgent(rawValue: engine)?.displayName ?? engine
            Text("De \(name), al terminar la ejecución \(number).")
        }
    }
}

/// Proyecto, quién la hace, fechas, origen, respuesta, rama y notas.
private struct WorkTaskFacts: View {
    let task: WorkTask

    var body: some View {
        Section("Detalles") {
            if let project = task.project {
                LabeledContent("Proyecto", value: "\(project.name) · \(project.node)")
            }
            LabeledContent("La hace", value: assignee)
            if let due = task.due, let label = WorkTaskStyle.dueLabel(due) {
                LabeledContent("Vence", value: label)
            }
            if let recurrence = task.recurrence {
                LabeledContent("Repetición", value: WorkTaskStyle.repeatLabel(recurrence))
            }
            if let priority = task.priority {
                LabeledContent("Prioridad", value: WorkTaskStyle.priorityName(priority))
            }
            WorkTaskSourceView(task: task)
            if let branch = task.runs.last(where: { $0.branch != nil })?.branch {
                LabeledContent("Rama") { Text(branch).textSelection(.enabled) }
            }
            if !task.notes.isEmpty {
                Text(task.notes).textSelection(.enabled)
            }
        }
    }

    private var assignee: String {
        switch task.assignee {
        case .me: return String(localized: "Tú")
        case .agent:
            let engine = task.runs.last?.engine ?? "claude"
            return CodingAgent(rawValue: engine)?.displayName ?? engine
        }
    }
}

/// Un momento de la línea de tiempo: cuándo, quién y qué.
private struct WorkTimelineRow: View {
    let entry: WorkTimelineEntry
    let task: WorkTask

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.medium))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let quote {
                    Text("«\(quote)»")
                        .font(.callout)
                        .italic()
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(4)
                }
            }
            Spacer(minLength: 8)
            Text(entry.at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: WorkCalendar.zone)))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 2)
    }

    private var symbol: String {
        switch entry.kind {
        case .created(_, let source): return source == nil ? "plus.circle" : "tray.and.arrow.down"
        case .comment: return "text.bubble"
        case .runRequested: return "paperplane"
        case .runStarted: return "gearshape.2"
        case .runFinished(let run, _): return WorkRunStyle.symbol(run)
        case .acked: return "checkmark.message"
        case .replyDrafted: return "square.and.pencil"
        case .replyQueued: return "paperplane.circle"
        case .replyFailed: return "exclamationmark.triangle"
        case .replySent: return "arrowshape.turn.up.left.fill"
        case .replyDismissed: return "xmark.bubble"
        case .closed(let state): return state == .done ? "checkmark.circle.fill" : "xmark.circle"
        }
    }

    private var tint: Color {
        switch entry.kind {
        case .runFinished(let run, _): return WorkRunStyle.color(run)
        case .replyFailed: return .orange
        case .closed(let state): return state == .done ? .green : .secondary
        default: return .secondary
        }
    }

    private var title: String {
        switch entry.kind {
        case .created(_, let source):
            guard let source, source.kind != "manual" else { return String(localized: "Creada") }
            return String(localized: "Llegó de \(WorkTaskStyle.channelName(source.kind))")
        case .comment(let comment):
            return WorkActorStyle.name(comment.by)
        case .runRequested(let run, let number):
            if run.policy != nil { return String(localized: "Ejecución \(number): se lanzó sola") }
            return String(localized: "Ejecución \(number): pedida")
        case .runStarted(_, let number):
            return String(localized: "Ejecución \(number): empezó")
        case .runFinished(let run, let number):
            return String(localized: "Ejecución \(number): \(WorkRunStyle.status(run))")
        case .acked:
            return String(localized: "Se envió el acuse de recibo")
        case .replyDrafted:
            return String(localized: "Comunicación redactó la respuesta")
        case .replyQueued:
            return String(localized: "Respuesta en cola para salir")
        case .replyFailed:
            return String(localized: "No se pudo enviar la respuesta")
        case .replySent:
            return String(localized: "Respuesta enviada")
        case .replyDismissed:
            return String(localized: "Se decidió no responder")
        case .closed(let state):
            return state == .done ? String(localized: "Cerrada como hecha") : String(localized: "Descartada")
        }
    }

    private var detail: String? {
        switch entry.kind {
        case .created(let by, let source):
            let who = WorkActorStyle.name(by)
            guard let source, source.kind != "manual" else { return who }
            return "\(who) · \(WorkTaskStyle.sourceLabel(source))"
        case .runRequested(let run, _):
            var parts = [run.policy == nil ? run.requestedBy.map(WorkActorStyle.name) ?? "" : "", run.node]
            if case .at(let date) = run.launch {
                let when = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: WorkCalendar.zone))
                parts.append(String(localized: "programada para el \(when)"))
            }
            return parts.filter { !$0.isEmpty }.joined(separator: " · ")
        case .runStarted(let run, _):
            let name = CodingAgent(rawValue: run.engine)?.displayName ?? run.engine
            return [name, run.node].filter { !$0.isEmpty }.joined(separator: " · ")
        case .runFinished(let run, _):
            var parts: [String] = []
            if let seconds = WorkTaskTimeline.duration(of: run) {
                parts.append(String(localized: "\(max(1, Int(seconds / 60))) min"))
            }
            if let branch = run.branch { parts.append(String(localized: "rama \(branch)")) }
            if run.pushed { parts.append(String(localized: "subida a main")) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case .replyFailed(let reason):
            return reason
        default:
            return nil
        }
    }

    private var quote: String? {
        switch entry.kind {
        case .created(_, let source): return source?.quote
        case .comment(let comment): return comment.text
        case .acked(let ack): return ack.text
        case .replyQueued(let text), .replySent(let text): return text
        default: return nil
        }
    }
}

/// Quién hizo algo, en palabras: tú (desde qué dispositivo), un puesto de la oficina o el servidor.
enum WorkActorStyle {
    static func name(_ actor: WorkEvent.Actor) -> String {
        switch actor.kind {
        case "device":
            if actor.id.hasPrefix("mac-") { return String(localized: "Tú, desde el Mac") }
            if actor.id.hasPrefix("ios-") { return String(localized: "Tú, desde el iPhone o iPad") }
            return String(localized: "Tú")
        case "office":
            if actor.id.hasPrefix("recepcion") { return String(localized: "Recepción") }
            if actor.id == "coordinacion" { return String(localized: "Coordinación") }
            if actor.id == "comunicacion" { return String(localized: "Comunicación") }
            return String(localized: "La oficina")
        default:
            return String(localized: "El servidor")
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
