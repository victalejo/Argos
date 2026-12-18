//
//  WorkReplyView.swift
//  ArgosUI
//
//  Respuestas a quien pidió una tarea (Mac e iPhone/iPad, Argos 3.0 fase 4): «Respuestas por
//  enviar» arriba de la Bandeja, el detalle con el borrador editable (Enviar, Pedir otra, No
//  responder) y lo que se respondió en el detalle de la tarea. Nada sale sin que el usuario
//  pulse Enviar (lo envía el central, `OfficeReplyClient`, desde el WhatsApp del dueño; un
//  correo lo deja en la cola de la oficina, que responde desde el buzón donde llegó), salvo en
//  los chats con una política `trust.reply` firmada (`WorkReplyTrustView`).
//

import SwiftUI

/// Destino de navegación de una respuesta (por el id de su tarea).
struct WorkReplyRoute: Hashable {
    let id: ULID
}

/// «Respuestas por enviar», arriba de la Bandeja.
struct WorkReplySection: View {
    let store: WorkLogStore

    var body: some View {
        Section {
            ForEach(store.replies) { (item: WorkReplyItem) in
                NavigationLink(value: WorkReplyRoute(id: item.id)) {
                    WorkReplyRow(item: item, automatic: sendsAlone(item.task))
                }
                .swipeActions(edge: .trailing) {
                    Button("No responder", systemImage: "xmark", role: .destructive) { store.dismissReply(for: item.task) }
                }
                .contextMenu {
                    Button("No responder", systemImage: "xmark", role: .destructive) { store.dismissReply(for: item.task) }
                }
            }
        } header: {
            Text("Respuestas por enviar")
        } footer: {
            if store.replyPolicies.contains(where: { (policy: WorkReplyTrust) -> Bool in !policy.removed && policy.auto }) {
                Text("Comunicación las redacta cuando una tarea de WhatsApp o de correo queda hecha. Solo salen sin tu aprobación las de los chats que respondes sin preguntar.")
            } else {
                Text("Comunicación las redacta cuando una tarea de WhatsApp o de correo queda hecha. Nada se envía sin que lo apruebes.")
            }
        }
    }

    private func sendsAlone(_ task: WorkTask) -> Bool {
        store.replyTrust(for: task.source, project: task.project?.id)?.auto == true
    }
}

struct WorkReplyRow: View {
    let item: WorkReplyItem
    /// Su chat responde sin preguntar: el borrador saldrá solo.
    var automatic = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "arrowshape.turn.up.left")
                .foregroundStyle(.tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.task.title).lineLimit(2)
                if let source = item.task.source {
                    Text(WorkTaskStyle.sourceLabel(source))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                preview
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var preview: some View {
        if case .requested = item.reply.status {
            Label("Comunicación está redactando otra", systemImage: "ellipsis.bubble")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if case .failed = item.reply.status {
            Label("No se pudo enviar", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
        } else if let draft = item.reply.draft {
            Text(draft.text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if automatic {
                Label("Saldrá sola en unos minutos", systemImage: "paperplane.circle")
                    .font(.caption)
                    .foregroundStyle(.tint)
            }
        }
    }
}

/// Revisar el borrador y enviarlo, pedir otro o no responder.
struct WorkReplyDetailView: View {
    let store: WorkLogStore
    let taskID: ULID
    /// Conexión con el central (el servidor que lee WhatsApp); nil si no está en este
    /// dispositivo. Se pide al enviar: en el iPhone puede abrir la conexión.
    let replier: () -> (any WorkTransport)?
    let onOpenTask: (ULID) -> Void
    @State private var model: WorkReplyModel
    @State private var askingAnother = false
    @State private var hint = ""
    @State private var unavailable = false

    init(store: WorkLogStore, taskID: ULID, replier: @escaping () -> (any WorkTransport)?, onOpenTask: @escaping (ULID) -> Void) {
        self.store = store
        self.taskID = taskID
        self.replier = replier
        self.onOpenTask = onOpenTask
        _model = State(initialValue: WorkReplyModel(taskID: taskID))
    }

    var body: some View {
        if let task = store.task(taskID), let reply = task.reply {
            content(task, reply)
        } else {
            ContentUnavailableView("La respuesta ya no está", systemImage: "questionmark.circle")
        }
    }

    private func content(_ task: WorkTask, _ reply: WorkReply) -> some View {
        Form {
            WorkReplyOrigin(task: task)
            switch reply.status {
            case .drafted, .failed: editor(task, reply)
            case .requested: WorkReplyWaiting(previous: reply.draft?.text, onDismiss: { store.dismissReply(for: task) })
            case .queued(let at, let text): WorkReplyQueued(at: at, text: text, account: task.source?.account)
            case .sent, .dismissed: WorkReplyOutcome(reply: reply, onRequest: { askingAnother = true })
            }
            if WorkReplyTrustOffer.applies(to: task) {
                WorkReplyTrustOffer(store: store, task: task, replier: replier)
            }
            Section {
                Button("Ver la tarea") { onOpenTask(task.id) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text("Respuesta"))
        .onChange(of: reply.draft?.id, initial: true) { (_: ULID?, _: ULID?) in model.load(reply.draft) }
        .alert("¿Qué cambiarías?", isPresented: $askingAnother) {
            TextField("Indicación (opcional)", text: $hint)
            Button("Pedir otra") {
                store.requestReply(for: task, hint: hint)
                hint = ""
            }
            Button("Cancelar", role: .cancel) { hint = "" }
        } message: {
            Text("Comunicación redactará otra en unos minutos.")
        }
    }

    private func editor(_ task: WorkTask, _ reply: WorkReply) -> some View {
        Section {
            if case .failed(_, let reason) = reply.status {
                Label(WorkReplyFailure.text(reason), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            TextField("Respuesta", text: $model.text, axis: .vertical)
                .lineLimit(3...14)
            Button { send() } label: {
                Label(sendTitle(reply), systemImage: "paperplane")
            }
            .disabled(!model.canSend)
            Button { askingAnother = true } label: { Label("Pedir otra…", systemImage: "arrow.clockwise") }
                .disabled(model.sending)
            Button(role: .destructive) { store.dismissReply(for: task) } label: {
                Label("No responder", systemImage: "xmark.circle")
            }
            .disabled(model.sending)
        } header: {
            Text(model.isEdited ? "Borrador de Comunicación (editado)" : "Borrador de Comunicación")
        } footer: {
            WorkReplyFooter(source: task.source, error: model.error, unavailable: unavailable, tooLong: model.isTooLong)
        }
    }

    private func sendTitle(_ reply: WorkReply) -> String {
        if model.sending { return String(localized: "Enviando…") }
        if case .failed = reply.status { return String(localized: "Reintentar") }
        return String(localized: "Enviar")
    }

    private func send() {
        guard let transport = replier() else {
            unavailable = true
            return
        }
        unavailable = false
        Task { _ = await model.send(store: store, transport: transport) }
    }
}

/// Qué se pidió y lo que contó el agente que lo hizo.
private struct WorkReplyOrigin: View {
    let task: WorkTask

    var body: some View {
        Section {
            if let source = task.source {
                WorkSourceQuote(source: source)
            }
            if let summary = task.runs.last(where: { $0.summary != nil })?.summary {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Lo que se hizo").font(.caption).foregroundStyle(.secondary)
                    Text(summary).font(.callout).lineLimit(8).textSelection(.enabled)
                }
            }
        } header: {
            Text(task.title)
        }
    }
}

private struct WorkReplyFooter: View {
    let source: WorkTask.Source?
    let error: String?
    let unavailable: Bool
    let tooLong: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            if unavailable {
                Text("Para enviar, añade en este dispositivo el servidor de la oficina.").foregroundStyle(.orange)
            }
            if tooLong {
                Text("Es demasiado larga para enviarla.").foregroundStyle(.orange)
            }
            destination
        }
    }

    @ViewBuilder
    private var destination: some View {
        if source?.kind == "gmail" {
            if let account = source?.account {
                Text("Sale desde tu correo \(account) en el mismo hilo, solo a quien lo envió y con tu firma de Gmail. La oficina la envía en uno o dos minutos.")
            } else {
                Text("Sale desde tu correo en el mismo hilo, solo a quien lo envió y con tu firma de Gmail. La oficina la envía en uno o dos minutos.")
            }
        } else if let chat = source?.chat {
            Text("Sale desde tu WhatsApp al chat «\(chat)», como respuesta a su mensaje.")
        } else {
            Text("Sale desde tu WhatsApp al chat de origen, como respuesta a su mensaje.")
        }
    }
}

/// Por qué la oficina no pudo enviar una respuesta en cola (código de `reply.failed`).
enum WorkReplyFailure {
    static func text(_ reason: String) -> String {
        switch reason {
        case "expired": return String(localized: "La oficina no pudo enviarla en 24 horas.")
        case "unknown": return String(localized: "No se sabe si salió: mira el hilo en Gmail antes de reintentar.")
        case "mailbox": return String(localized: "La oficina no tiene acceso al buzón donde llegó el correo.")
        case "login": return String(localized: "La sesión de claude.ai de la oficina caducó: haz /login con el usuario de la oficina y reintenta.")
        case "limit": return String(localized: "La oficina llegó al límite de uso de la suscripción. Reintenta más tarde.")
        default: return String(localized: "Gmail no pudo enviarla.")
        }
    }
}

/// En la cola de la oficina (correo): sale en unos minutos.
private struct WorkReplyQueued: View {
    let at: Date
    let text: String
    let account: String?

    var body: some View {
        Section {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Se enviará en unos minutos desde tu correo.")
            }
            Text(text).foregroundStyle(.secondary).textSelection(.enabled)
        } header: {
            Text("Respuesta")
        } footer: {
            if let account {
                Text("En cola desde las \(at.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: WorkCalendar.zone))), para salir desde \(account).")
            }
        }
    }
}

/// Comunicación redacta otra (se pidió con «Pedir otra»).
private struct WorkReplyWaiting: View {
    let previous: String?
    let onDismiss: () -> Void

    var body: some View {
        Section {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Comunicación está redactando otra. Llegará en unos minutos.")
            }
            if let previous {
                Text(previous).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Button(role: .destructive, action: onDismiss) { Label("No responder", systemImage: "xmark.circle") }
        } header: {
            Text("Respuesta")
        }
    }
}

/// Lo que se respondió, o que se decidió no responder.
private struct WorkReplyOutcome: View {
    let reply: WorkReply
    let onRequest: () -> Void

    var body: some View {
        Section {
            switch reply.status {
            case .sent(let at, let text):
                LabeledContent(reply.automatic ? "Enviada sola" : "Enviada",
                               value: at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened,
                                                                    timeZone: WorkCalendar.zone)))
                Text(text).textSelection(.enabled)
                Button(action: onRequest) { Label("Responder otra vez…", systemImage: "arrowshape.turn.up.left") }
            case .dismissed:
                Text("Decidiste no responder.").foregroundStyle(.secondary)
                Button(action: onRequest) { Label("Redactar respuesta…", systemImage: "arrowshape.turn.up.left") }
            case .drafted, .requested, .queued, .failed:
                EmptyView()
            }
        } header: {
            Text("Respuesta")
        }
    }
}

/// En el detalle de una tarea de WhatsApp o de correo hecha: su respuesta, o pedir una.
struct WorkTaskReplySection: View {
    let task: WorkTask
    let onRequest: () -> Void

    var body: some View {
        Section {
            switch task.reply?.status {
            case nil:
                Button(action: onRequest) { Label("Redactar respuesta", systemImage: "arrowshape.turn.up.left") }
            case .drafted?:
                NavigationLink(value: WorkReplyRoute(id: task.id)) {
                    Label("Revisar la respuesta", systemImage: "text.bubble")
                }
            case .requested?:
                Label("Comunicación está redactando la respuesta", systemImage: "ellipsis.bubble")
                    .foregroundStyle(.secondary)
            case .queued?:
                NavigationLink(value: WorkReplyRoute(id: task.id)) {
                    Label("Se enviará en unos minutos", systemImage: "paperplane.circle")
                }
            case .failed?:
                NavigationLink(value: WorkReplyRoute(id: task.id)) {
                    Label("No se pudo enviar", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            case .sent?, .dismissed?:
                NavigationLink(value: WorkReplyRoute(id: task.id)) {
                    Label(sentLabel, systemImage: "checkmark.bubble")
                }
            }
        } header: {
            Text("Respuesta a quien la pidió")
        } footer: {
            if task.reply == nil {
                if task.source?.kind == "gmail" {
                    Text("Comunicación redacta una respuesta al correo de origen y tú la revisas antes de enviarla.")
                } else {
                    Text("Comunicación redacta un mensaje para el chat de origen y tú lo revisas antes de enviarlo.")
                }
            }
        }
    }

    private var sentLabel: String {
        if case .sent = task.reply?.status { return String(localized: "Respondida") }
        return String(localized: "Sin responder")
    }
}
