//
//  WorkTaskActions.swift
//  ArgosCore
//
//  Qué eventos escribe cada acción sobre una tarea (lógica pura). Las vistas nunca escriben
//  eventos a mano: piden una acción y `WorkLogStore` guarda lo que devuelve aquí.
//

import Foundation

/// Lo que se rellena al crear una tarea.
struct WorkTaskDraft: Equatable, Sendable {
    var title: String
    var notes = ""
    var project: WorkTask.ProjectRef?
    var priority: WorkTask.Priority?
    var due: WorkTask.Due?
    var recurrence: WorkRecurrence?
    var assignee = WorkTask.Assignee.me
    var source: WorkTask.Source?
}

enum WorkTaskActions {

    /// `nil` si el título está vacío o no cabe. `id`: el de la tarea (al aceptar una propuesta,
    /// el de la propuesta); sin él, uno nuevo.
    static func create(_ draft: WorkTaskDraft, id: ULID? = nil, by actor: WorkEvent.Actor, now: Date = Date()) -> WorkEvent? {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WorkFold.isLine(title, limit: WorkFold.titleLimit) else { return nil }
        var data: [String: JSONValue] = ["title": .string(title), "state": .string(WorkTask.State.pending.rawValue),
                                         "assignee": .string(draft.assignee.rawValue)]
        let notes = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { data["notes"] = .string(String(notes.prefix(WorkFold.notesLimit))) }
        if let project = draft.project { data["project"] = value(project) }
        if let priority = draft.priority { data["priority"] = .string(priority.rawValue) }
        if let due = draft.due { data["due"] = value(due) }
        if let recurrence = draft.recurrence { data["recurrence"] = value(recurrence) }
        if let source = draft.source { data["source"] = value(source) }
        return WorkEvent(ts: now, task: id ?? ULID(date: now), kind: .taskCreated, by: actor, data: data)
    }

    /// Cambia el estado. Al cerrar una recurrente, crea también la siguiente.
    static func setState(_ state: WorkTask.State, of task: WorkTask, reason: String? = nil,
                         by actor: WorkEvent.Actor, now: Date = Date()) -> [WorkEvent] {
        var data: [String: JSONValue] = ["state": .string(state.rawValue)]
        if state == .blocked {
            let text = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            data["blocked_reason"] = WorkFold.isLine(text, limit: WorkFold.reasonLimit) ? .string(text) : .null
        }
        var events = [WorkEvent(ts: now, task: task.id, kind: .taskUpdated, by: actor, data: data)]
        if state == .done, task.state != .done, let recurrence = task.recurrence, let next = recurrence.next(after: now),
           let following = create(nextDraft(of: task, recurrence: recurrence, at: next), by: actor, now: now) {
            events.append(following)
        }
        return events
    }

    /// Cambia campos sueltos (título, notas, prioridad, fecha, proyecto, repetición). Solo
    /// escribe los que cambian; `nil` si no cambia nada.
    static func edit(_ task: WorkTask, to draft: WorkTaskDraft, by actor: WorkEvent.Actor, now: Date = Date()) -> WorkEvent? {
        var data: [String: JSONValue] = [:]
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title != task.title, WorkFold.isLine(title, limit: WorkFold.titleLimit) { data["title"] = .string(title) }
        let notes = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if notes != task.notes { data["notes"] = notes.isEmpty ? .null : .string(String(notes.prefix(WorkFold.notesLimit))) }
        if draft.project != task.project { data["project"] = draft.project.map(value) ?? .null }
        if draft.priority != task.priority { data["priority"] = draft.priority.map { .string($0.rawValue) } ?? .null }
        if draft.due != task.due { data["due"] = draft.due.map(value) ?? .null }
        if draft.recurrence != task.recurrence { data["recurrence"] = draft.recurrence.map(value) ?? .null }
        if draft.assignee != task.assignee { data["assignee"] = .string(draft.assignee.rawValue) }
        guard !data.isEmpty else { return nil }
        return WorkEvent(ts: now, task: task.id, kind: .taskUpdated, by: actor, data: data)
    }

    static func comment(_ text: String, on task: WorkTask, by actor: WorkEvent.Actor, now: Date = Date()) -> WorkEvent? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WorkFold.isText(trimmed, limit: WorkFold.commentLimit) else { return nil }
        return WorkEvent(ts: now, task: task.id, kind: .taskComment, by: actor, data: ["text": .string(trimmed)])
    }

    /// Borrador de una tarea existente (para editarla).
    static func draft(of task: WorkTask) -> WorkTaskDraft {
        WorkTaskDraft(title: task.title, notes: task.notes, project: task.project, priority: task.priority, due: task.due,
                      recurrence: task.recurrence, assignee: task.assignee, source: task.source)
    }

    // MARK: - Recurrentes

    private static func nextDraft(of task: WorkTask, recurrence: WorkRecurrence, at date: Date) -> WorkTaskDraft {
        var draft = draft(of: task)
        draft.due = WorkTask.Due(day: WorkCalendar.day(of: date, in: recurrence.zone), time: recurrence.timeText,
                                 zone: recurrence.zone.identifier)
        draft.source = WorkTask.Source(kind: "recurrence", ref: task.id.string, from: nil, quote: nil)
        return draft
    }

    // MARK: - Valores del log

    static func value(_ project: WorkTask.ProjectRef) -> JSONValue {
        .object(["id": .string(project.id.uuidString), "node": .string(project.node), "name": .string(project.name)])
    }

    static func value(_ due: WorkTask.Due) -> JSONValue {
        var object: [String: JSONValue] = ["day": .string(due.day), "tz": .string(due.zone)]
        if let time = due.time { object["time"] = .string(time) }
        return .object(object)
    }

    static func value(_ recurrence: WorkRecurrence) -> JSONValue {
        .object(["rule": .string(recurrence.ruleText), "time": .string(recurrence.timeText), "tz": .string(recurrence.zone.identifier)])
    }

    static func value(_ source: WorkTask.Source) -> JSONValue {
        var object: [String: JSONValue] = ["kind": .string(source.kind)]
        if let ref = source.ref { object["ref"] = .string(ref) }
        if let from = source.from { object["from"] = .string(from) }
        if let quote = source.quote { object["quote"] = .string(quote) }
        if let chat = source.chat { object["chat"] = .string(chat) }
        if let chatID = source.chatID { object["chat_id"] = .string(chatID) }
        if let account = source.account { object["account"] = .string(account) }
        return .object(object)
    }
}

/// Días de calendario de las tareas (lógica pura).
enum WorkCalendar {

    /// Zona de todas las tareas y de la oficina: la hora de Colombia, sea cual sea el huso del
    /// dispositivo o del servidor (decisión del usuario). Las tareas guardan su zona, así que
    /// las creadas antes con otra siguen venciendo a su hora.
    static let zone: TimeZone = TimeZone(identifier: "America/Bogota") ?? TimeZone(secondsFromGMT: -5 * 3600) ?? .current

    /// Calendario gregoriano en `zone`.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// `AAAA-MM-DD` de `date` en `zone`.
    static func day(of date: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    /// Momento en que vence: la hora dada o, sin hora, el final de ese día, en su zona.
    static func deadline(of due: WorkTask.Due) -> Date? {
        guard let zone = TimeZone(identifier: due.zone) else { return nil }
        let parts = due.day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        if let time = due.time, WorkFold.isClock(time) {
            let clock = time.split(separator: ":").compactMap { Int($0) }
            components.hour = clock[0]
            components.minute = clock[1]
        } else {
            components.hour = 23
            components.minute = 59
            components.second = 59
        }
        return calendar.date(from: components)
    }
}
