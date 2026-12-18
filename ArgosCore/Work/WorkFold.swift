//
//  WorkFold.swift
//  ArgosCore
//
//  Pliega el log de eventos en tareas. Los eventos se ordenan por `(ts, id)` y, por campo,
//  gana el último: el resultado es el mismo en cualquier dispositivo y con los eventos
//  llegados en cualquier orden (unir conjuntos no tiene conflictos). Un valor no válido se
//  ignora sin borrar el anterior; un tipo de evento desconocido se ignora; una tarea sin
//  `task.created` (aún no llegó) no aparece hasta que llegue. Lógica pura.
//

import Foundation

enum WorkFold {

    static let titleLimit = 300
    static let notesLimit = 20_000
    static let reasonLimit = 500
    static let commentLimit = 5_000
    static let shortLimit = 120
    static let quoteLimit = 600

    /// Tareas plegadas, de la más reciente a la más antigua por creación.
    static func tasks(from events: [WorkEvent]) -> [WorkTask] {
        var drafts: [ULID: Draft] = [:]
        for event in events.sorted(by: WorkEvent.precedes) {
            guard let taskID = event.task else { continue }
            switch event.kind {
            case .taskCreated:
                drafts[taskID, default: Draft()].create(event)
            case .taskUpdated:
                drafts[taskID, default: Draft()].update(event)
            case .taskComment:
                drafts[taskID, default: Draft()].comment(event)
            case .runRequested, .runStarted, .runFinished:
                drafts[taskID, default: Draft()].run(event)
            case .replyDrafted, .replyRequested, .replyDismissed, .replySent, .replyQueued, .replyFailed:
                // No cuenta como cambio de la tarea (no la sube en las listas).
                WorkReplyFold.apply(event, to: &drafts[taskID, default: Draft()].reply)
            case .replyAcked:
                if drafts[taskID]?.ack == nil, let ack = WorkReplyFold.ack(event) { drafts[taskID, default: Draft()].ack = ack }
            case .proposalCreated, .proposalAccepted, .proposalRejected, .proposalMerged, .proposalResolved,
                 .proposalReopened, .officeSummary, .policySet, .policyRemoved, .other:
                continue
            }
        }
        let tasks: [WorkTask] = drafts.compactMap { (entry: (key: ULID, value: Draft)) -> WorkTask? in
            entry.value.task(id: entry.key)
        }
        return tasks.sorted(by: newestFirst)
    }

    private static func newestFirst(_ lhs: WorkTask, _ rhs: WorkTask) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id > rhs.id
    }

    // MARK: - Borrador por tarea

    private struct Draft {
        var created: (at: Date, by: WorkEvent.Actor)?
        var updatedAt: Date?
        var title: String?
        var notes = ""
        var project: WorkTask.ProjectRef?
        var state = WorkTask.State.pending
        var blockedReason: String?
        var priority: WorkTask.Priority?
        var due: WorkTask.Due?
        var recurrence: WorkRecurrence?
        var assignee = WorkTask.Assignee.me
        var source: WorkTask.Source?
        var comments: [WorkTask.Comment] = []
        var runs: [ULID: WorkRun] = [:]
        var reply: WorkReply?
        var ack: WorkAck?

        mutating func create(_ event: WorkEvent) {
            if created == nil { created = (event.ts, event.by) }
            apply(event)
        }

        mutating func update(_ event: WorkEvent) {
            apply(event)
        }

        mutating func comment(_ event: WorkEvent) {
            guard let text = event.data["text"]?.stringValue, WorkFold.isText(text, limit: WorkFold.commentLimit) else { return }
            comments.append(WorkTask.Comment(id: event.id, at: event.ts, by: event.by, text: text))
            touch(event)
        }

        mutating func run(_ event: WorkEvent) {
            WorkRunFold.apply(event, to: &runs)
            touch(event)
        }

        private mutating func touch(_ event: WorkEvent) {
            updatedAt = max(updatedAt ?? event.ts, event.ts)
        }

        /// Cada campo presente y válido se aplica; `null` borra los opcionales.
        private mutating func apply(_ event: WorkEvent) {
            let data = event.data
            if let value = data["title"]?.stringValue, WorkFold.isLine(value, limit: WorkFold.titleLimit) { title = value }
            if let value = data["notes"] {
                if value == .null {
                    notes = ""
                } else if let text = value.stringValue, text.isEmpty || WorkFold.isText(text, limit: WorkFold.notesLimit) {
                    notes = text
                }
            }
            if let value = data["project"] { WorkFold.set(&project, value, WorkFold.project) }
            if let value = data["state"]?.stringValue, let parsed = WorkTask.State(rawValue: value) { state = parsed }
            if let value = data["blocked_reason"] {
                WorkFold.set(&blockedReason, value) { $0.stringValue.flatMap { WorkFold.isLine($0, limit: WorkFold.reasonLimit) ? $0 : nil } }
            }
            if let value = data["priority"] { WorkFold.set(&priority, value) { $0.stringValue.flatMap(WorkTask.Priority.init(rawValue:)) } }
            if let value = data["due"] { WorkFold.set(&due, value, WorkFold.due) }
            if let value = data["recurrence"] { WorkFold.set(&recurrence, value, WorkFold.recurrence) }
            if let value = data["assignee"]?.stringValue, let parsed = WorkTask.Assignee(rawValue: value) { assignee = parsed }
            if let value = data["source"] { WorkFold.set(&source, value, WorkFold.source) }
            touch(event)
        }

        func task(id: ULID) -> WorkTask? {
            guard let created, let title else { return nil }
            return WorkTask(
                id: id, title: title, notes: notes, project: project, state: state,
                blockedReason: state == .blocked ? blockedReason : nil, priority: priority, due: due,
                recurrence: recurrence, assignee: assignee, source: source, createdAt: created.at,
                createdBy: created.by, updatedAt: updatedAt ?? created.at, comments: comments,
                runs: WorkRunFold.ordered(runs), reply: reply, ack: ack
            )
        }
    }

    // MARK: - Lectura de campos

    /// `null` borra; un valor válido sustituye; uno no válido no cambia nada.
    private static func set<T>(_ field: inout T?, _ value: JSONValue, _ parse: (JSONValue) -> T?) {
        if value == .null { field = nil } else if let parsed = parse(value) { field = parsed }
    }

    static func isLine(_ text: String, limit: Int) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && text.count <= limit && !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }

    static func isText(_ text: String, limit: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= limit
            && !text.unicodeScalars.contains { ($0.value < 0x20 && $0 != "\n" && $0 != "\t") || $0.value == 0x7f }
    }

    private static func optionalLine(_ value: JSONValue?, limit: Int) -> String?? {
        guard let value, value != .null else { return .some(nil) }
        guard let text = value.stringValue, isLine(text, limit: limit) else { return nil }
        return .some(text)
    }

    static func project(_ value: JSONValue) -> WorkTask.ProjectRef? {
        guard let id = value["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let node = value["node"]?.stringValue, isLine(node, limit: 64),
              let name = value["name"]?.stringValue, isLine(name, limit: shortLimit)
        else { return nil }
        return WorkTask.ProjectRef(id: id, node: node, name: name)
    }

    static func due(_ value: JSONValue) -> WorkTask.Due? {
        guard let day = value["day"]?.stringValue, isDay(day),
              let zone = value["tz"]?.stringValue, TimeZone(identifier: zone) != nil,
              let time = optionalLine(value["time"], limit: 5)
        else { return nil }
        if let time, !isClock(time) { return nil }
        return WorkTask.Due(day: day, time: time, zone: zone)
    }

    static func recurrence(_ value: JSONValue) -> WorkRecurrence? {
        guard let rule = value["rule"]?.stringValue, let time = value["time"]?.stringValue,
              let zone = value["tz"]?.stringValue else { return nil }
        return WorkRecurrence(rule: rule, time: time, zone: zone)
    }

    static func source(_ value: JSONValue) -> WorkTask.Source? {
        guard let kind = value["kind"]?.stringValue, isLine(kind, limit: 32),
              let ref = optionalLine(value["ref"], limit: 256),
              let from = optionalLine(value["from"], limit: shortLimit),
              let chat = optionalLine(value["chat"], limit: shortLimit),
              let chatID = optionalLine(value["chat_id"], limit: 256),
              let account = optionalLine(value["account"], limit: 254)
        else { return nil }
        var quote: String?
        if let raw = value["quote"], raw != .null {
            guard let text = raw.stringValue, isText(text, limit: quoteLimit) else { return nil }
            quote = text
        }
        return WorkTask.Source(kind: kind, ref: ref, from: from, quote: quote, chat: chat, chatID: chatID, account: account)
    }

    /// `AAAA-MM-DD` de un día que existe.
    static func isDay(_ text: String) -> Bool {
        let parts = text.split(separator: "-")
        guard text.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components) else { return false }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day
    }

    /// `HH:MM` de 00:00 a 23:59.
    static func isClock(_ text: String) -> Bool {
        let parts = text.split(separator: ":")
        guard text.count == 5, parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]) else { return false }
        return (0...23).contains(hour) && (0...59).contains(minute)
    }
}
