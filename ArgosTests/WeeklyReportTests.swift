//
//  WeeklyReportTests.swift
//  ArgosTests
//
//  Informe semanal: qué avanzó, qué costó, qué se atascó y qué quedó bloqueado.
//

import Foundation
import Testing
@testable import Argos

@Suite("Informe semanal")
@MainActor
struct WeeklyReportTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    let alpha = Project(name: "Alfa", path: "/srv/alfa")
    let beta = Project(name: "Beta", path: "/srv/beta")

    func task(_ project: Project, _ folder: String, _ state: ClaudeTaskState, reason: ClaudeTaskReason? = nil,
              started: TimeInterval? = nil, finished: TimeInterval? = nil, agent: Bool = false, title: String = "T") -> ClaudeTask {
        ClaudeTask(
            projectKey: ClaudeUsageProjects.key(forPath: project.path), folder: folder, state: state, reason: reason,
            started: started.map { Self.now.addingTimeInterval($0) }, finished: finished.map { Self.now.addingTimeInterval($0) },
            title: title, promptPreview: "", cleanContext: false, commit: false, window: nil, isAgent: agent, branch: nil
        )
    }

    func record(_ project: Project, hoursAgo: Double, output: Int) -> ClaudeUsageRecord {
        let hour = Self.now.addingTimeInterval(-hoursAgo * 3600)
        let aligned = Date(timeIntervalSince1970: (hour.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
        return ClaudeUsageRecord(
            hour: aligned, projectKey: ClaudeUsageProjects.key(forPath: project.path), model: "claude-sonnet-4-5",
            tokens: ClaudeTokenCounts(input: 1000, output: output, cacheWrite5m: 0, cacheWrite1h: 0, cacheRead: 0), requests: 3
        )
    }

    func make(tasks: [ClaudeTask] = [], records: [ClaudeUsageRecord] = [], commits: [String: Int] = [:]) -> WeeklyReport {
        WeeklyReport.make(projects: [alpha, beta], records: records, tasks: tasks, commits: commits, now: Self.now, calendar: Self.calendar)
    }

    @Test("Avanzan los proyectos con commits o encargos terminados esta semana, ordenados por actividad")
    func progress() {
        let report = make(
            tasks: [
                task(alpha, "1-a", .done, finished: -3600), task(alpha, "2-b", .done, finished: -86400),
                task(beta, "3-c", .done, finished: -20 * 86400),   // fuera de la semana
            ],
            commits: [ClaudeUsageProjects.key(forPath: beta.path): 5, ClaudeUsageProjects.key(forPath: alpha.path): 0]
        )
        #expect(report.progressed.map(\.name) == ["Beta", "Alfa"])
        #expect(report.progressed[0].commits == 5 && report.progressed[1].doneTasks == 2)
        #expect(make().progressed.isEmpty)
    }

    @Test("Lo que más costó: por proyecto, con su parte del total, solo la semana")
    func costs() {
        let report = make(records: [
            record(alpha, hoursAgo: 5, output: 2_000_000), record(beta, hoursAgo: 30, output: 500_000),
            record(alpha, hoursAgo: 24 * 20, output: 9_000_000),   // fuera
        ])
        #expect(report.hasUsage && report.costs.map(\.name) == ["Alfa", "Beta"])
        #expect(report.costs[0].share > 0.7 && abs(report.costs.map(\.share).reduce(0, +) - 1) < 0.0001)
        #expect(report.totalCost > 0)
        #expect(!make().hasUsage && make().costs.isEmpty)
    }

    @Test("Atascados y bloqueados son disjuntos; lo viejo terminado no cuenta")
    func problems() {
        let report = make(tasks: [
            task(alpha, "1-a", .failed, reason: .agent, finished: -3600, agent: true, title: "Falló en la rama"),
            task(alpha, "2-b", .paused, reason: .review, title: "Bloqueado por el revisor"),
            task(beta, "3-c", .pending, reason: .budget, title: "Espera presupuesto"),
            task(beta, "4-d", .paused, reason: .timeout, title: "Pasó de tiempo"),
            task(beta, "5-e", .running, started: -7 * 3600, agent: true, title: "Lleva horas"),
            task(beta, "6-f", .running, started: -3600, agent: true, title: "Reciente"),
            task(beta, "7-g", .failed, finished: -30 * 86400, title: "Fallo antiguo"),
            task(beta, "8-h", .done, finished: -60, title: "Bien"),
        ])
        #expect(report.blockedTasks.map(\.title) == ["Bloqueado por el revisor", "Espera presupuesto"])
        #expect(Set(report.stuckAgents.map(\.title)) == ["Falló en la rama", "Pasó de tiempo", "Lleva horas"])
        #expect(Set(report.stuckAgents.map(\.id)).isDisjoint(with: report.blockedTasks.map(\.id)))
    }

    @Test("El resumen cuenta cada tema en una frase y los títulos largos o con saltos se acortan")
    func summary() {
        let empty = make()
        #expect(empty.summaryLines.count == 4 && empty.isEmpty)
        #expect(empty.stuckLine.contains("Ningún agente") && empty.blockedLine.contains("No hay encargos bloqueados"))
        let long = String(repeating: "x", count: 200) + "\nsegunda línea"
        let report = make(
            tasks: [task(alpha, "1-a", .paused, reason: .review, title: long)],
            records: [record(alpha, hoursAgo: 2, output: 1_000_000)],
            commits: [ClaudeUsageProjects.key(forPath: alpha.path): 2]
        )
        #expect(report.blockedTasks[0].title.count <= WeeklyReport.maxTitleLength && !report.blockedTasks[0].title.contains("\n"))
        #expect(report.progressLine.contains("Alfa") && report.costLine.contains("Alfa") && report.costLine.contains("100"))
        #expect(report.blockedLine.contains("1 encargo"))
        #expect(report.plainText.contains("Alfa"))
    }

    @Test("Muchos proyectos: se listan tres y el resto se resume")
    func manyProjects() {
        let projects = (1...5).map { Project(name: "P\($0)", path: "/srv/p\($0)") }
        let commits = Dictionary(uniqueKeysWithValues: projects.enumerated().map { (ClaudeUsageProjects.key(forPath: $1.path), 10 - $0) })
        let report = WeeklyReport.make(projects: projects, records: [], tasks: [], commits: commits, now: Self.now, calendar: Self.calendar)
        #expect(report.progressed.count == 5 && report.progressLine.contains("2 más") && report.progressLine.contains("P1"))
        #expect(!report.progressLine.contains("P5"))
    }

    @Test("Commits del servidor: la orden es de solo lectura y la salida no fiable se descarta")
    func commitScript() {
        let paths = ["/srv/a b", "/srv/it's"]
        let command = WeeklyCommitScript.command(paths: paths)
        #expect(command.contains("'/srv/a b'") && command.contains("--since='7 days ago'") && command.hasSuffix("exit 0"))
        #expect(!command.contains("push") && !command.contains("rm "))
        let parsed = WeeklyCommitScript.parse("ARGOS_WEEK 0 12\nARGOS_WEEK 1 x\nARGOS_WEEK 9 3\nbasura\nARGOS_WEEK 1 -4\nARGOS_WEEK 1 7", paths: paths)
        #expect(parsed == [ClaudeUsageProjects.key(forPath: "/srv/a b"): 12, ClaudeUsageProjects.key(forPath: "/srv/it's"): 7])
    }

    @Test("El modelo junta uso, encargos y commits; si todo falla lo dice")
    func model() async {
        let service = MockSSHService()
        let model = WeeklyReportModel(service: service, projects: [alpha])
        await model.load(now: Self.now)
        #expect(model.report != nil && model.report?.isEmpty == true && !model.isPartial)
    }
}
