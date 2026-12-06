//
//  SSHWeeklyReport.swift
//  ArgosCore
//

import Foundation

extension SSHService {
    func weeklyCommitCounts(projects: [Project]) async throws -> [String: Int] {
        let paths = projects.map(\.path)
        guard !paths.isEmpty else { return [:] }
        let client = try await connectedClient()
        let result = try await capture(client, command: RemoteTimeout.wrap(WeeklyCommitScript.command(paths: paths)))
        return WeeklyCommitScript.parse(result.stdout, paths: paths)
    }
}

extension SSHServicing {
    /// Dobles de prueba: sin servidor no hay commits que contar.
    func weeklyCommitCounts(projects: [Project]) async throws -> [String: Int] { [:] }
}
