//
//  WeeklyReport.swift
//  ArgosCore
//
//  Informe semanal (lógica pura): de los últimos 7 días, qué proyectos avanzaron (commits y
//  encargos terminados), qué costó más en tokens, qué agentes se atascaron y qué encargos
//  quedaron bloqueados, y un resumen corto redactado con reglas fijas (sin IA: el mismo dato
//  da siempre el mismo texto y no sale nada del dispositivo). El coste es el equivalente en
//  precios de API: con suscripción no es una factura.
//

import Foundation

struct WeeklyReport: Equatable, Sendable {

    struct Progress: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let commits: Int
        let doneTasks: Int
    }

    struct Cost: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let cost: Double
        /// Parte del coste total de la semana (0…1).
        let share: Double
    }

    struct Problem: Identifiable, Equatable, Sendable {
        let id: String
        let project: String
        let title: String
        let reason: ClaudeTaskReason?
    }

    let start: Date
    let end: Date
    /// Con filas de uso en la semana (si no, el índice de uso no existe o está vacío).
    let hasUsage: Bool
    let totalCost: Double
    let progressed: [Progress]
    let costs: [Cost]
    let stuckAgents: [Problem]
    let blockedTasks: [Problem]

    static let days = 7
    static let topCosts = 3
    static let listed = 3
    /// Un encargo en curso más tiempo que esto cuenta como atascado.
    static let stuckRunningHours = 6
    static let maxTitleLength = 80

    /// Razones por las que un encargo ESPERA a algo de fuera (revisor, límites, presupuesto…).
    static let blockingReasons: Set<ClaudeTaskReason> = [
        .review, .reviewInconclusive, .reviewWait, .limit, .budget, .noClaude, .noPane, .memory,
    ]
    /// Razones de un fallo del propio agente o de su cierre.
    static let stuckReasons: Set<ClaudeTaskReason> = [.agent, .timeout, .api, .tmux, .commit, .push, .check]

    static func make(
        projects: [Project],
        records: [ClaudeUsageRecord],
        tasks: [ClaudeTask],
        commits: [String: Int],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> WeeklyReport {
        let start = ClaudeUsageRange.week.start(now: now, calendar: calendar)
        let names = ClaudeUsageProjects.names(for: projects)
        func name(_ key: String) -> String { names[key] ?? ClaudeUsageProjects.fallbackName(key) }
        func inWeek(_ date: Date?) -> Bool { date.map { $0 >= start && $0 <= now } ?? false }

        // Avances: commits de la semana y encargos terminados.
        var done: [String: Int] = [:]
        for task in tasks where task.state == .done && inWeek(task.finished) { done[task.projectKey, default: 0] += 1 }
        let keys = Set(commits.filter { $0.value > 0 }.keys).union(done.keys)
        let progressed = keys.map { Progress(id: $0, name: name($0), commits: commits[$0] ?? 0, doneTasks: done[$0] ?? 0) }
            .sorted { ($0.commits + $0.doneTasks, $1.name) > ($1.commits + $1.doneTasks, $0.name) }

        // Coste.
        let usage = ClaudeUsageSummary.make(records, range: .week, projectNames: names, now: now, calendar: calendar)
        let costs = usage.projects.filter { $0.cost > 0 }.prefix(topCosts).map {
            Cost(id: $0.id, name: $0.name, cost: $0.cost, share: usage.cost > 0 ? $0.cost / usage.cost : 0)
        }

        // Bloqueados y atascados (disjuntos: lo bloqueado no se repite como atasco).
        let blocked = tasks.filter { task in
            (task.state == .pending || task.state == .paused) && task.reason.map(blockingReasons.contains) == true
        }
        let blockedIDs = Set(blocked.map(\.id))
        let runningLimit = now.addingTimeInterval(-Double(stuckRunningHours) * 3600)
        let stuck = tasks.filter { task in
            guard !blockedIDs.contains(task.id) else { return false }
            switch task.state {
            case .failed: return inWeek(task.finished ?? task.started)
            case .paused: return task.reason.map(stuckReasons.contains) == true
            case .running: return task.isAgent && (task.started.map { $0 < runningLimit } ?? false)
            default: return false
            }
        }
        func problem(_ task: ClaudeTask) -> Problem {
            Problem(id: task.id, project: name(task.projectKey), title: clean(task.title), reason: task.reason)
        }
        return WeeklyReport(
            start: start, end: now, hasUsage: usage.requests > 0, totalCost: usage.cost,
            progressed: progressed, costs: Array(costs),
            stuckAgents: stuck.map(problem), blockedTasks: blocked.map(problem)
        )
    }

    /// El título lo escribió el usuario (o lo redactó Claude): una línea y con tope.
    static func clean(_ title: String) -> String {
        let line = PromptText.singleLine(title).trimmingCharacters(in: .whitespaces)
        return line.count > maxTitleLength ? String(line.prefix(maxTitleLength - 1)) + "…" : line
    }

    var isEmpty: Bool { progressed.isEmpty && costs.isEmpty && stuckAgents.isEmpty && blockedTasks.isEmpty }
}
