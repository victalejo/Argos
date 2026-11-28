//
//  SessionsViewModel+Secrets.swift
//  ArgosCore
//
//  En iPhone/iPad el sondeo de primer plano lee el estado de Claude; con esto lee también la
//  sección de secretos EN EL MISMO comando (`WorkspacePollCommand`), sin un sondeo aparte.
//

import Foundation

extension SessionsViewModel {

    /// Estado de Claude (con sus transiciones) y lo del gestor de secretos, en un solo `exec`.
    func refreshClaudeActivityAndSecrets() async -> (transitions: [ClaudeTransition], secrets: SecretPollReading?) {
        guard case .loaded = state else { return ([], nil) }
        let output: WorkspacePollOutput
        do {
            output = try await ConnectionPriority.background { try await service.workspacePoll([.claude, .secrets]) }
        } catch {
            noteBackgroundFailure(error, during: "leer el estado de Claude")
            return ([], nil)
        }
        var transitions: [ClaudeTransition] = []
        if let claude = output.claude { transitions = await absorbClaudeActivity(claude) }
        return (transitions, output.secrets)
    }

    /// Lo que el gestor de secretos necesita de este servidor.
    func secretContext(serverID: UUID, serverName: String) -> SecretServerContext {
        SecretServerContext(serverID: serverID, serverName: serverName, projects: projects, runner: SSHSecretRunner(service: service))
    }
}
