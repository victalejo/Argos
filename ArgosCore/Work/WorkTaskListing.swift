//
//  WorkTaskListing.swift
//  ArgosCore
//
//  Qué tareas muestra cada vista y en qué orden (lógica pura): Hoy, Pendientes (por
//  proyecto), un proyecto y Hechas.
//

import Foundation

enum WorkTaskFilter: Hashable, Sendable {
    /// Propuestas por aceptar (no son tareas: las lista `WorkInbox`).
    case inbox
    /// Vencen hoy o ya vencieron, y las que están en marcha o bloqueadas.
    case today
    /// Todo lo abierto.
    case open
    case project(UUID)
    /// Hechas y descartadas, lo más reciente primero.
    case done
}

/// Un grupo de la lista (un proyecto, o «sin proyecto» con `project == nil`).
struct WorkTaskGroup: Identifiable, Equatable, Sendable {
    let project: WorkTask.ProjectRef?
    let tasks: [WorkTask]
    var id: String { project?.id.uuidString ?? "none" }
}

enum WorkTaskListing {

    static let doneLimit = 300

    static func tasks(_ all: [WorkTask], filter: WorkTaskFilter, now: Date = Date(), zone: TimeZone = WorkCalendar.zone) -> [WorkTask] {
        switch filter {
        case .inbox:
            return []
        case .today:
            return all.filter { isForToday($0, now: now, zone: zone) }.sorted { byUrgency($0, $1, now: now) }
        case .open:
            return all.filter(\.state.isOpen).sorted { byUrgency($0, $1, now: now) }
        case .project(let id):
            let mine: [WorkTask] = all.filter { $0.project?.id == id }
            let open: [WorkTask] = mine.filter(\.state.isOpen).sorted { byUrgency($0, $1, now: now) }
            let closed: [WorkTask] = mine.filter { !$0.state.isOpen }.sorted { $0.updatedAt > $1.updatedAt }
            return open + closed
        case .done:
            return Array(all.filter { !$0.state.isOpen }.sorted { $0.updatedAt > $1.updatedAt }.prefix(doneLimit))
        }
    }

    /// Lo abierto agrupado por proyecto (por nombre; sin proyecto al final).
    static func groups(_ tasks: [WorkTask]) -> [WorkTaskGroup] {
        var order: [String] = []
        var buckets: [String: (WorkTask.ProjectRef?, [WorkTask])] = [:]
        for task in tasks {
            let key = task.project?.id.uuidString ?? "none"
            if buckets[key] == nil { order.append(key); buckets[key] = (task.project, []) }
            buckets[key]?.1.append(task)
        }
        return order.compactMap { key in buckets[key].map { WorkTaskGroup(project: $0.0, tasks: $0.1) } }
            .sorted { lhs, rhs in
                switch (lhs.project, rhs.project) {
                case (nil, nil): return false
                case (nil, _): return false
                case (_, nil): return true
                case (let a?, let b?): return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
            }
    }

    /// Proyectos de los servidores cargados para elegir en una tarea (por nombre, sin repetir).
    static func projectRefs(_ servers: [(node: String, projects: [Project])]) -> [WorkTask.ProjectRef] {
        var seen: Set<UUID> = []
        var refs: [WorkTask.ProjectRef] = []
        for server in servers {
            for project in server.projects where seen.insert(project.id).inserted {
                refs.append(WorkTask.ProjectRef(id: project.id, node: server.node, name: project.name))
            }
        }
        return refs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func isOverdue(_ task: WorkTask, now: Date) -> Bool {
        guard task.state.isOpen, let due = task.due, let deadline = WorkCalendar.deadline(of: due) else { return false }
        return deadline < now
    }

    static func isForToday(_ task: WorkTask, now: Date, zone: TimeZone) -> Bool {
        guard task.state.isOpen else { return false }
        if task.state == .running || task.state == .blocked || task.state == .review { return true }
        guard let due = task.due, let deadline = WorkCalendar.deadline(of: due) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let endOfToday = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return false }
        return deadline < endOfToday
    }

    /// Vencidas primero; luego por fecha, prioridad y antigüedad.
    static func byUrgency(_ lhs: WorkTask, _ rhs: WorkTask, now: Date) -> Bool {
        let left = lhs.due.flatMap(WorkCalendar.deadline(of:)) ?? .distantFuture
        let right = rhs.due.flatMap(WorkCalendar.deadline(of:)) ?? .distantFuture
        if left != right { return left < right }
        let lp = rank(lhs.priority), rp = rank(rhs.priority)
        if lp != rp { return lp < rp }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id < rhs.id
    }

    private static func rank(_ priority: WorkTask.Priority?) -> Int {
        switch priority {
        case .high: return 0
        case .normal, nil: return 1
        case .low: return 2
        }
    }
}
