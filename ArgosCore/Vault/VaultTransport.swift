//
//  VaultTransport.swift
//  ArgosCore
//
//  Transporte de la bóveda: las primitivas que necesita `VaultClient`. La conexión
//  compartida de `SSHService` lo implementa (`SSHVault.swift`); los tests usan un `sh`
//  local sobre un `$HOME` temporal (`LocalVaultTransport`), así que la lógica se prueba
//  contra el script real.
//

import Foundation

struct VaultCommandOutput: Sendable, Equatable {
    let stdout: String
    let stderr: String
    let exitCode: Int
}

protocol VaultTransport: Sendable {
    /// Ejecuta un comando de `VaultCommands`. No lanza por el código de salida.
    func runVaultCommand(_ command: String) async throws -> VaultCommandOutput
    /// Ejecuta `command` escribiéndole `input` por stdin (nunca por argumentos) y devuelve
    /// la primera línea de stdout que contenga `ARGOS_VAULT_`.
    func runVaultCommand(_ command: String, input: Data) async throws -> String
    /// Contenido de un archivo de la bóveda (relativo a `$HOME`), o `""` si no existe.
    func readVaultFile(_ relativePath: String) async throws -> String
    /// Escribe `vault.json` de forma privada y atómica; con `onlyIfAbsent`, devuelve
    /// `false` sin escribir si ya existe (otra app creó la bóveda a la vez).
    func writeVaultHeader(_ text: String, onlyIfAbsent: Bool) async throws -> Bool
    /// Sube `argos-secret` a `~/.config/argos/bin/` (700).
    func installVaultScript() async throws
    /// Deja los hooks de la bóveda (`VaultHookInstaller`) en `~/.claude/settings.json`,
    /// conservando todo lo demás. No escribe si ya están al día.
    func installVaultHooks() async throws
}
