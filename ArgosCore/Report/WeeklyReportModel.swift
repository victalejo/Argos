//
//  WeeklyReportModel.swift
//  ArgosCore
//
//  Apartado «Informe semanal» (Mac e iPhone/iPad): junta el uso de tokens, los encargos y
//  los commits de la semana. Todo son lecturas de fondo; no recalcula el índice de uso (si
//  no hay datos, lo dice y remite a «Uso»).
//

import Foundation
import Observation

@MainActor
@Observable
final class WeeklyReportModel {

    private(set) var report: WeeklyReport?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// Algo de lo leído falló: el informe sale con lo que hubo.
    private(set) var isPartial = false

    @ObservationIgnored private let service: any SSHServicing
    @ObservationIgnored private let projects: [Project]

    init(service: any SSHServicing, projects: [Project]) {
        self.service = service
        self.projects = projects
    }

    func load(now: Date = Date()) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        var failures = 0
        let records = await read(&failures) { try await self.service.readClaudeUsage().records } ?? []
        let tasks = await read(&failures) { try await self.service.listTasks() } ?? []
        let commits = await read(&failures) { try await self.service.weeklyCommitCounts(projects: self.projects) } ?? [:]
        if failures == 3 {
            errorMessage = String(localized: "No se pudo leer nada del servidor para el informe.")
            return
        }
        errorMessage = nil
        isPartial = failures > 0
        report = WeeklyReport.make(projects: projects, records: records, tasks: tasks, commits: commits, now: now)
    }

    private func read<T>(_ failures: inout Int, _ operation: () async throws -> T) async -> T? {
        do {
            return try await ConnectionPriority.background(operation)
        } catch {
            Log.ssh.notice("Informe semanal: \(error.userMessage, privacy: .public)")
            failures += 1
            return nil
        }
    }
}
