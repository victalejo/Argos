//
//  SSHWorkspacePoll.swift
//  ArgosCore
//
//  La vuelta del sondeador por la conexión compartida: un solo `exec` con todas las
//  secciones pedidas (ver `WorkspacePollCommand`), con plazo también en el servidor.
//

import Foundation

extension SSHService {

    func workspacePoll(_ sections: Set<WorkspacePollSection>) async throws -> WorkspacePollOutput {
        guard !sections.isEmpty else { return WorkspacePollOutput() }
        let client = try await connectedClient()
        let presence = duePresence()
        let command = RemoteTimeout.wrap((presence.map { $0.command + "; " } ?? "") + WorkspacePollCommand.script(for: sections))
        let result = try await capture(client, command: command)
        if let presence { presenceWritten = (presence.mode, Date()) }
        if result.exitCode == RemoteTimeout.expiredExitCode {
            Log.ssh.notice("Sondeo agrupado cortado por el plazo remoto: se usa lo que llegó completo.")
        }
        return WorkspacePollCommand.parse(result.stdout, requested: sections)
    }

    func notePresence(_ mode: ClaudePresence.Mode?) {
        presenceMode = mode
    }

    /// Latido que toca escribir con esta vuelta (como mucho uno por minuto).
    private func duePresence() -> (mode: ClaudePresence.Mode, command: String)? {
        guard let mode = presenceMode,
              ClaudePresence.isDue(mode: mode, lastMode: presenceWritten?.mode, lastWrite: presenceWritten?.at, now: Date())
        else { return nil }
        return (mode, ClaudePresence.writeCommand(deviceID: PortForwardDevice.id, deviceName: PortForwardDevice.name, mode: mode))
    }
}

extension SSHServicing {

    /// Dobles de prueba: sin latido.
    func notePresence(_ mode: ClaudePresence.Mode?) async {}

    /// Para los dobles de prueba (y cualquier servicio que no tenga el comando agrupado):
    /// la misma vuelta con las llamadas sueltas de siempre.
    func workspacePoll(_ sections: Set<WorkspacePollSection>) async throws -> WorkspacePollOutput {
        var output = WorkspacePollOutput()
        if sections.contains(.claude) {
            output.claude = try await claudeActivity()
        }
        if sections.contains(.sessions) {
            do {
                output.sessions = .sessions(try await listSessions())
            } catch SSHService.SSHServiceError.tmuxNotInstalled {
                output.sessions = .tmuxMissing
            }
        }
        if sections.contains(.ports) {
            output.portRequests = try await pendingPortForwardRequests()
        }
        return output
    }
}
