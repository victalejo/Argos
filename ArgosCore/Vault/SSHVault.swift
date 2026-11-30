//
//  SSHVault.swift
//  ArgosCore
//
//  `VaultTransport` sobre la conexión compartida de `SSHService`.
//

import Foundation

extension SSHService: VaultTransport {

    func runVaultCommand(_ command: String) async throws -> VaultCommandOutput {
        try RemoteCommandLimit.check(command)
        let result = try await run(command)
        return VaultCommandOutput(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode)
    }

    func runVaultCommand(_ command: String, input: Data) async throws -> String {
        try RemoteCommandLimit.check(command)
        return try await AgentStdinExchange.firstLine(
            service: self, command: command, input: [UInt8](input), accept: { $0.contains("ARGOS_VAULT_") }
        )
    }

    func readVaultFile(_ relativePath: String) async throws -> String {
        try await readHomeFile(relativePath)
    }

    func writeVaultHeader(_ text: String, onlyIfAbsent: Bool) async throws -> Bool {
        let outcome = try await writeHomeFile(
            Data(text.utf8), to: VaultScript.headerRelativePath,
            expecting: onlyIfAbsent ? .absentOrEmpty : .any,
            backupSuffix: onlyIfAbsent ? nil : ".argos-backup"
        )
        return outcome == .written
    }

    func installVaultScript() async throws {
        try await writeHomeFilePrivately(Data(VaultScript.source.utf8), to: VaultScript.installedRelativePath)
        _ = try await runChecked(VaultCommands.markInstalledExecutable(),
                                 failureMessage: String(localized: "No se pudo instalar argos-secret en el servidor."))
    }
}
