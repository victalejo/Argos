//
//  ClaudeBudgetOverviewModel.swift
//  ArgosCore
//
//  «Presupuestos» de la hoja de consumo de un servidor (Mac e iPhone/iPad): de un vistazo,
//  qué proyectos tienen tope, cuánto llevan y si están en pausa. Solo lectura, un comando
//  (`readBudgetOverview`); se editan en los encargos de cada proyecto.
//

import Foundation
import Observation

@MainActor
@Observable
final class ClaudeBudgetOverviewModel {

    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    struct Row: Identifiable, Equatable {
        let projectKey: String
        let name: String
        /// El proyecto de esa clave en este servidor (para abrir sus encargos).
        let project: Project?
        let evaluation: ClaudeBudgetEvaluation
        let block: ClaudeBudgetBlock?
        /// Lo guardó una versión más nueva de Argos (no se sabe leer).
        let isNewerFormat: Bool
        var id: String { projectKey }
    }

    private(set) var phase: Phase = .loading
    private(set) var rows: [Row] = []

    @ObservationIgnored private let service: any SSHServicing
    @ObservationIgnored private let projects: [Project]

    init(service: any SSHServicing, projects: [Project]) {
        self.service = service
        self.projects = projects
    }

    func load(now: Date = Date()) async {
        do {
            let overview = try await ConnectionPriority.background { try await self.service.readBudgetOverview() }
            rows = Self.rows(overview, projects: projects, now: now)
            phase = .ready
        } catch is CancellationError {
            return
        } catch {
            Log.ssh.error("Presupuestos: \(error.userMessage, privacy: .public)")
            phase = .failed(error.userMessage)
        }
    }

    /// Filas por nombre; las de proyectos que ya no están en `projects.json` van al final.
    static func rows(_ overview: ClaudeBudgetOverview, projects: [Project], now: Date) -> [Row] {
        let byKey = Dictionary(projects.map { (ClaudeUsageProjects.key(forPath: $0.path), $0) }, uniquingKeysWith: { first, _ in first })
        let rows = overview.entries.map { (entry: ClaudeBudgetOverview.Entry) -> Row in
            let project = byKey[entry.projectKey]
            return Row(
                projectKey: entry.projectKey,
                name: project?.name ?? ClaudeUsageProjects.fallbackName(entry.projectKey),
                project: project,
                evaluation: overview.evaluation(of: entry, now: now),
                block: entry.block.flatMap { $0.isActive(now: now) ? $0 : nil },
                isNewerFormat: entry.budget.isNewerFormat
            )
        }
        return rows.sorted { (lhs: Row, rhs: Row) -> Bool in
            if (lhs.project == nil) != (rhs.project == nil) { return lhs.project != nil }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
