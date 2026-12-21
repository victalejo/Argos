//
//  WorkPendingListing.swift
//  ArgosCore
//
//  Pendientes (Mac e iPhone/iPad): lo abierto, filtrado por texto, proyecto, servidor, origen y
//  quién lo hace, y repartido en Vencidas · Hoy · Próximas · Sin fecha, en hora de Colombia.
//  Lógica pura.
//

import Foundation

struct WorkPendingFilter: Hashable, Sendable {
    /// De dónde salió la tarea.
    enum Origin: String, CaseIterable, Identifiable, Sendable {
        case manual, whatsapp, gmail, meet, agent, recurrence
        var id: String { rawValue }
    }

    var text = ""
    var projectID: UUID?
    var node: String?
    var origin: Origin?
    var assignee: WorkTask.Assignee?

    var isEmpty: Bool { self == WorkPendingFilter() }

    func matches(_ task: WorkTask) -> Bool {
        if let projectID, task.project?.id != projectID { return false }
        if let node, task.project?.node != node { return false }
        if let origin, Self.originKind(of: task) != origin { return false }
        if let assignee, task.assignee != assignee { return false }
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let haystack: [String] = [task.title, task.notes, task.project?.name ?? "", task.source?.from ?? "", task.source?.chat ?? ""]
        return haystack.contains { $0.localizedStandardContains(needle) }
    }

    /// Una repetición cuenta como recurrente aunque la creara el nodo; sin fuente, es manual.
    static func originKind(of task: WorkTask) -> Origin {
        if task.recurrence != nil { return .recurrence }
        switch task.source?.kind {
        case "whatsapp"?: return .whatsapp
        case "gmail"?: return .gmail
        case "meet"?: return .meet
        case "agent"?: return .agent
        case "recurrence"?: return .recurrence
        default: return .manual
        }
    }
}

struct WorkPendingSection: Identifiable, Hashable, Sendable {
    enum Kind: Int, CaseIterable, Sendable {
        case overdue, today, upcoming, undated
    }

    let kind: Kind
    let tasks: [WorkTask]

    var id: Int { kind.rawValue }
}

enum WorkPendingListing {

    /// Las secciones con algo, en orden; dentro, por urgencia (fecha, prioridad, antigüedad).
    static func sections(_ all: [WorkTask], filter: WorkPendingFilter, now: Date = Date(),
                         zone: TimeZone = WorkCalendar.zone) -> [WorkPendingSection] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        var buckets: [WorkPendingSection.Kind: [WorkTask]] = [:]
        for task in all where task.state.isOpen && filter.matches(task) {
            buckets[kind(of: task, now: now, endOfToday: endOfToday), default: []].append(task)
        }
        return WorkPendingSection.Kind.allCases.compactMap { (kind: WorkPendingSection.Kind) -> WorkPendingSection? in
            guard let tasks = buckets[kind], !tasks.isEmpty else { return nil }
            return WorkPendingSection(kind: kind, tasks: tasks.sorted { WorkTaskListing.byUrgency($0, $1, now: now) })
        }
    }

    private static func kind(of task: WorkTask, now: Date, endOfToday: Date) -> WorkPendingSection.Kind {
        guard let due = task.due, let deadline = WorkCalendar.deadline(of: due) else { return .undated }
        if deadline < now { return .overdue }
        return deadline < endOfToday ? .today : .upcoming
    }

    /// «23 abiertas en 5 proyectos · 3 servidores».
    static func scope(_ all: [WorkTask]) -> (tasks: Int, projects: Int, nodes: Int) {
        let open = all.filter(\.state.isOpen)
        let projects = Set(open.compactMap { $0.project?.id })
        let nodes = Set(open.compactMap { $0.project?.node })
        return (open.count, projects.count, nodes.count)
    }

    /// Servidores de los proyectos de las tareas abiertas, por nombre (para el filtro).
    static func nodes(_ all: [WorkTask]) -> [String] {
        Set(all.filter(\.state.isOpen).compactMap { $0.project?.node })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
