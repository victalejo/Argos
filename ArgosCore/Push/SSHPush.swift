//
//  SSHPush.swift
//  ArgosCore
//
//  Instalar y quitar los avisos push en un servidor: el script, la línea de este
//  dispositivo en `push.conf` (0600) y el hook en `~/.claude/settings.json`. Solo cuando el
//  usuario activa el relay en Ajustes y elige ese servidor.
//

import Foundation

extension SSHService {
    private static let pushSettingsPath = ".claude/settings.json"

    /// Script y credenciales antes que el hook: un hook sin script no hace nada.
    func installPush(_ credentials: PushRelayCredentials) async throws {
        try await writeHomeFilePrivately(Data(PushScript.source.utf8), to: PushScript.installedRelativePath)
        let conf = try await readHomeFile(PushScript.configRelativePath)
        try await writeHomeFilePrivately(
            Data(PushRelayRules.addingDevice(credentials, to: conf).utf8), to: PushScript.configRelativePath
        )
        let merged = PushHookInstaller.installing(into: try ClaudeHookInstaller.parseSettings(try await readHomeFile(Self.pushSettingsPath)))
        try await writeHomeFilePrivately(Data(try ClaudeHookInstaller.serialize(merged).utf8), to: Self.pushSettingsPath, backup: true)
    }

    /// Quita este dispositivo; si no queda ninguno, también el hook, el script y el estado.
    func uninstallPush(deviceID: String) async throws {
        let conf = try await readHomeFile(PushScript.configRelativePath)
        guard let remaining = PushRelayRules.removingDevice(deviceID, from: conf) else {
            let settings = try ClaudeHookInstaller.parseSettings(try await readHomeFile(Self.pushSettingsPath))
            if PushHookInstaller.hasAny(in: settings) {
                let cleaned = PushHookInstaller.removing(from: settings)
                try await writeHomeFilePrivately(Data(try ClaudeHookInstaller.serialize(cleaned).utf8), to: Self.pushSettingsPath, backup: true)
            }
            _ = try await run("rm -f \"$HOME/\(PushScript.configRelativePath)\" \"$HOME/\(PushScript.installedRelativePath)\" \"$HOME/.config/argos/push.last\"", timeout: .standard)
            return
        }
        try await writeHomeFilePrivately(Data(remaining.utf8), to: PushScript.configRelativePath)
    }

    /// ¿Está este dispositivo en `push.conf` y el hook puesto? (solo lectura).
    func pushInstalled(deviceID: String) async throws -> Bool {
        let conf = try await readHomeFile(PushScript.configRelativePath)
        guard PushRelayRules.containsDevice(deviceID, in: conf) else { return false }
        let settings = try ClaudeHookInstaller.parseSettings(try await readHomeFile(Self.pushSettingsPath))
        return PushHookInstaller.isInstalled(in: settings)
    }
}
