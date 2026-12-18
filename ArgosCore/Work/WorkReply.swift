//
//  WorkReply.swift
//  ArgosCore
//
//  La respuesta a quien pidió una tarea (Argos 3.0, fase 4). Cuando una tarea que llegó por
//  WhatsApp o por correo queda hecha, Comunicación (un puesto de la oficina) redacta un
//  borrador (`reply.drafted`); el usuario lo envía tal cual o editado, pide otro con una
//  indicación (`reply.requested`) o decide no responder (`reply.dismissed`). El central toma
//  el destino de la tarea y nunca del borrador. Por WhatsApp lo envía él mismo y lo apunta
//  (`reply.sent`); por correo lo deja en la cola de la oficina (`reply.queued`), que lo envía
//  desde el buzón donde llegó y apunta `reply.sent`, o `reply.failed` si no pudo. Lógica pura.
//
//  Cada petición abre un ciclo nuevo; enviar o no responder lo cierran, y un borrador que
//  llega a un ciclo cerrado se ignora. Encolar cierra el ciclo y un fallo lo reabre para que
//  el usuario reintente, pida otro o no responda. Los scripts que envían
//  (`argos-office-fetch reply`) y redactan (`argos-office-reply`) pliegan con las mismas reglas.
//

import Foundation

struct WorkReply: Hashable, Sendable {

    enum Status: Hashable, Sendable {
        /// Se pidió (otra) respuesta: Comunicación la está redactando.
        case requested(hint: String?)
        /// Hay un borrador esperando al usuario.
        case drafted
        /// En la cola de la oficina (correo): sale en unos minutos.
        case queued(at: Date, text: String)
        /// La oficina no la pudo enviar (`reason`: código de `reply.failed`); el borrador sigue.
        case failed(at: Date, reason: String)
        case sent(at: Date, text: String)
        case dismissed(at: Date)

        /// Espera algo del usuario o de Comunicación (sale en la Bandeja).
        var isPending: Bool {
            switch self {
            case .requested, .drafted, .failed: return true
            case .queued, .sent, .dismissed: return false
            }
        }

        /// Se puede enviar el borrador (o reintentarlo).
        var canSend: Bool {
            switch self {
            case .drafted, .failed: return true
            case .requested, .queued, .sent, .dismissed: return false
            }
        }
    }

    struct Draft: Hashable, Sendable {
        let id: ULID
        var text: String
        var at: Date
    }

    var status: Status
    /// El último borrador (en un ciclo nuevo, el del anterior: lo que no gustó).
    var draft: Draft?
    /// Lo envió sola una política `trust.reply` (sin que nadie lo aprobara).
    var automatic = false
}

enum WorkReplyFold {

    /// Tope del texto de un borrador o de lo enviado (WhatsApp admite mucho más).
    static let textLimit = 4_000
    static let hintLimit = 500
    static let reasonLimit = 64

    /// Aplica un evento `reply.*` de la tarea, en orden `(ts, id)`.
    static func apply(_ event: WorkEvent, to reply: inout WorkReply?) {
        let data = event.data
        switch event.kind {
        case .replyRequested:
            let hint = data["hint"]?.stringValue.flatMap { WorkFold.isText($0, limit: hintLimit) ? $0 : nil }
            reply = WorkReply(status: .requested(hint: hint), draft: reply?.draft)
        case .replyDrafted:
            guard let text = data["text"]?.stringValue, WorkFold.isText(text, limit: textLimit) else { return }
            if let status = reply?.status, !status.isPending { return }
            reply = WorkReply(status: .drafted, draft: WorkReply.Draft(id: event.id, text: text, at: event.ts))
        case .replyDismissed:
            guard let current = reply, current.status.isPending else {
                if reply == nil { reply = WorkReply(status: .dismissed(at: event.ts), draft: nil) }
                return
            }
            reply = WorkReply(status: .dismissed(at: event.ts), draft: current.draft)
        case .replySent:
            // Es un hecho: se apunta aunque el ciclo se hubiera cerrado aquí.
            guard let text = data["text"]?.stringValue, WorkFold.isText(text, limit: textLimit) else { return }
            reply = WorkReply(status: .sent(at: event.ts, text: text), draft: reply?.draft,
                              automatic: data["auto"]?.stringValue.flatMap(ULID.init) != nil)
        case .replyQueued:
            // También un hecho: la oficina la enviará pase lo que pase en el log.
            guard let text = data["text"]?.stringValue, WorkFold.isText(text, limit: textLimit) else { return }
            reply = WorkReply(status: .queued(at: event.ts, text: text), draft: reply?.draft)
        case .replyFailed:
            guard let current = reply, case .queued = current.status else { return }
            let reason = data["reason"]?.stringValue.flatMap { WorkFold.isLine($0, limit: reasonLimit) ? $0 : nil }
            reply = WorkReply(status: .failed(at: event.ts, reason: reason ?? "error"), draft: current.draft)
        default:
            return
        }
    }
}

/// Acuse de recibo enviado por una política `trust.reply` al aceptar la tarea.
struct WorkAck: Hashable, Sendable {
    let text: String
    let at: Date
}

extension WorkReplyFold {

    /// El acuse de un `reply.acked` (el primero que se apunta es el que vale).
    static func ack(_ event: WorkEvent) -> WorkAck? {
        guard event.kind == .replyAcked, let text = event.data["text"]?.stringValue,
              WorkFold.isText(text, limit: WorkReplyTrust.ackLimit) else { return nil }
        return WorkAck(text: text, at: event.ts)
    }
}

/// Una respuesta en la Bandeja: la tarea hecha y su borrador (o que se está redactando).
struct WorkReplyItem: Identifiable, Hashable, Sendable {
    let task: WorkTask
    let reply: WorkReply

    var id: ULID { task.id }
}

enum WorkReplies {

    /// Canales por los que el central sabe responder.
    static let channels: Set<String> = ["whatsapp", "gmail"]

    /// La tarea se puede responder: vino de un chat de WhatsApp o de un correo y está hecha.
    static func canReply(_ task: WorkTask) -> Bool {
        task.state == .done && task.source.map { channels.contains($0.kind) } == true
    }

    /// Las respuestas pendientes, la más reciente primero.
    static func items(tasks: [WorkTask]) -> [WorkReplyItem] {
        let items: [WorkReplyItem] = tasks.compactMap { (task: WorkTask) -> WorkReplyItem? in
            guard let reply = task.reply, reply.status.isPending, canReply(task) else { return nil }
            return WorkReplyItem(task: task, reply: reply)
        }
        return items.sorted { (lhs: WorkReplyItem, rhs: WorkReplyItem) -> Bool in
            let left = lhs.reply.draft?.at ?? lhs.task.updatedAt
            let right = rhs.reply.draft?.at ?? rhs.task.updatedAt
            return left != right ? left > right : lhs.id > rhs.id
        }
    }

    /// Pedir (otra) respuesta, con una indicación opcional para Comunicación.
    static func request(for task: WorkTask, hint: String?, by actor: WorkEvent.Actor, now: Date = Date()) -> WorkEvent {
        let text = hint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var data: [String: JSONValue] = [:]
        if WorkFold.isText(text, limit: WorkReplyFold.hintLimit) { data["hint"] = .string(text) }
        return WorkEvent(ts: now, task: task.id, kind: .replyRequested, by: actor, data: data)
    }

    /// No responder (el borrador, si lo hay, queda en la tarea).
    static func dismiss(_ task: WorkTask, by actor: WorkEvent.Actor, now: Date = Date()) -> WorkEvent {
        var data: [String: JSONValue] = [:]
        if let draft = task.reply?.draft { data["draft"] = .string(draft.id.string) }
        return WorkEvent(ts: now, task: task.id, kind: .replyDismissed, by: actor, data: data)
    }
}
