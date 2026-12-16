//
//  SSHClaudeOrphans.swift
//  ArgosCore
//
//  Procesos de Claude huérfanos por el canal de comandos: listarlos y matarlos. Los
//  comandos los construye `ClaudeOrphanScript`.
//

import Foundation

extension SSHService {

    func claudeProcessSurvey() async throws -> ClaudeProcessSurvey {
        let output = try await runChecked(
            RemoteTimeout.wrap(ClaudeOrphanScript.listCommand),
            failureMessage: String(localized: "No se pudieron leer los procesos de Claude.")
        )
        return ClaudeProcessSurvey.parse(output)
    }

    func killClaudeOrphans(_ orphans: [ClaudeOrphan]) async throws -> [Int: ClaudeOrphanKillOutcome] {
        let output = try await runChecked(
            RemoteTimeout.wrap(ClaudeOrphanScript.killCommand(orphans.map { ($0.pid, $0.fingerprint) })),
            failureMessage: String(localized: "No se pudieron cerrar los procesos.")
        )
        return ClaudeOrphanScript.parseKill(output)
    }
}
