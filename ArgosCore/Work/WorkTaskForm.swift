//
//  WorkTaskForm.swift
//  ArgosCore
//
//  Estado del formulario de una tarea (crear o editar) y su paso a `WorkTaskDraft`, sin
//  SwiftUI: así se prueba y Mac e iPhone/iPad comparten exactamente lo mismo.
//

import Foundation

struct WorkTaskForm: Equatable, Sendable {

    enum Repeat: String, CaseIterable, Sendable {
        case none, daily, weekly, monthly
    }

    var title = ""
    var notes = ""
    var projectID: UUID?
    var priority: WorkTask.Priority?
    var hasDue = false
    var dueDate: Date
    var hasTime = false
    var repeatRule = Repeat.none
    /// Días con la numeración de `Calendar` (1 = domingo).
    var weekdays: Set<Int> = []
    var monthDay = 1
    var assignee = WorkTask.Assignee.me
    /// Se conserva al editar (no se cambia en el formulario).
    private var source: WorkTask.Source?

    /// Formulario nuevo (opcionalmente ya en un proyecto).
    init(projectID: UUID? = nil, now: Date = Date()) {
        self.projectID = projectID
        self.dueDate = now
    }

    /// Formulario con un borrador ya rellenado (p. ej. una propuesta de la Bandeja).
    init(draft: WorkTaskDraft, now: Date = Date()) {
        title = draft.title
        notes = draft.notes
        projectID = draft.project?.id
        priority = draft.priority
        assignee = draft.assignee
        source = draft.source
        dueDate = now
        if let due = draft.due, let deadline = WorkCalendar.deadline(of: due) {
            hasDue = true
            hasTime = due.time != nil
            dueDate = deadline
        }
    }

    /// Formulario con los datos de una tarea existente.
    init(task: WorkTask, now: Date = Date()) {
        title = task.title
        notes = task.notes
        projectID = task.project?.id
        priority = task.priority
        assignee = task.assignee
        source = task.source
        dueDate = now
        if let due = task.due, let deadline = WorkCalendar.deadline(of: due) {
            hasDue = true
            hasTime = due.time != nil
            dueDate = deadline
        }
        guard let recurrence = task.recurrence else { return }
        switch recurrence.rule {
        case .daily: repeatRule = .daily
        case .weekly(let days): repeatRule = .weekly; weekdays = days
        case .monthly(let day): repeatRule = .monthly; monthDay = day
        }
    }

    /// Cuándo se hace: sin fecha, un día concreto o repetida (lo que enseña el editor).
    enum When: String, CaseIterable, Sendable {
        case anytime, once, repeating
    }

    var when: When {
        get { repeatRule != .none ? .repeating : (hasDue ? .once : .anytime) }
        set {
            switch newValue {
            case .anytime:
                hasDue = false
                repeatRule = .none
            case .once:
                hasDue = true
                repeatRule = .none
            case .repeating:
                // La fecha que hubiera pasa a ser la primera vez.
                if repeatRule == .none { repeatRule = .daily }
            }
        }
    }

    var canSave: Bool { WorkFold.isLine(title.trimmingCharacters(in: .whitespacesAndNewlines), limit: WorkFold.titleLimit) }

    /// El borrador que se guarda. `projects`: los conocidos, para resolver `projectID`.
    func draft(projects: [WorkTask.ProjectRef], zone: TimeZone = WorkCalendar.zone, now: Date = Date()) -> WorkTaskDraft {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let clock = calendar.dateComponents([.hour, .minute], from: dueDate)
        let hour = hasDue && hasTime ? clock.hour ?? 9 : 9
        let minute = hasDue && hasTime ? clock.minute ?? 0 : 0
        let recurrence = makeRecurrence(hour: hour, minute: minute, zone: zone, calendar: calendar)

        var due: WorkTask.Due?
        if hasDue {
            due = WorkTask.Due(day: WorkCalendar.day(of: dueDate, in: zone),
                               time: hasTime ? String(format: "%02d:%02d", hour, minute) : nil, zone: zone.identifier)
        } else if let recurrence, let first = recurrence.next(after: now.addingTimeInterval(-60)) {
            // Una repetición sin fecha empieza en su siguiente vez.
            due = WorkTask.Due(day: WorkCalendar.day(of: first, in: zone), time: recurrence.timeText, zone: zone.identifier)
        }
        return WorkTaskDraft(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            project: projectID.flatMap { id in projects.first { $0.id == id } },
            priority: priority, due: due, recurrence: recurrence, assignee: assignee, source: source
        )
    }

    private func makeRecurrence(hour: Int, minute: Int, zone: TimeZone, calendar: Calendar) -> WorkRecurrence? {
        switch repeatRule {
        case .none:
            return nil
        case .daily:
            return WorkRecurrence(rule: .daily, hour: hour, minute: minute, zone: zone)
        case .weekly:
            let days = weekdays.isEmpty ? [calendar.component(.weekday, from: dueDate)] : weekdays
            return WorkRecurrence(rule: .weekly(days), hour: hour, minute: minute, zone: zone)
        case .monthly:
            return WorkRecurrence(rule: .monthly(min(max(monthDay, 1), 31)), hour: hour, minute: minute, zone: zone)
        }
    }
}
