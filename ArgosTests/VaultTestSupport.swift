//
//  VaultTestSupport.swift
//  ArgosTests
//
//  `VaultTransport` local: ejecuta los comandos REALES de la bóveda con /bin/sh o dash
//  sobre un `$HOME` temporal, como lo haría el servidor. Así `VaultClient` y el script
//  `argos-secret` se prueban juntos y con la cripto de verdad (openssl del sistema).
//

import Foundation
@testable import Argos

final class LocalVaultTransport: VaultTransport, @unchecked Sendable {

    static var shells: [String] {
        ["/bin/sh", "/bin/dash"].filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    let shell: String
    let home: URL

    init(shell: String) throws {
        self.shell = shell
        home = try LocalShell.makeTemporaryDirectory()
    }

    deinit { LocalShell.remove(home) }

    /// Carpeta (creada) dentro del `$HOME` de la prueba.
    func folder(_ relativePath: String) throws -> URL {
        let url = home.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    var installedScript: String { home.appendingPathComponent(VaultScript.installedRelativePath).path }

    /// El comando de la app con el shell de la prueba en lugar de `sh`.
    private func adapted(_ command: String) -> String {
        command.hasPrefix("sh -c ") ? shell + " -c " + command.dropFirst(6) : command
    }

    func run(_ command: String, stdin: Data? = nil, cwd: URL? = nil,
             environment: [String: String] = [:]) throws -> VaultCommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", adapted(command)]
        var env = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        env.merge(environment) { _, new in new }
        process.environment = env
        process.currentDirectoryURL = cwd ?? home
        let out = Pipe(), err = Pipe(), input = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = input
        try process.run()
        if let stdin { input.fileHandleForWriting.write(stdin) }
        try input.fileHandleForWriting.close()
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return VaultCommandOutput(stdout: String(decoding: stdout, as: UTF8.self),
                                  stderr: String(decoding: stderr, as: UTF8.self),
                                  exitCode: Int(process.terminationStatus))
    }

    /// `argos-secret <args>` tal como lo usaría un agente (el script instalado, con el shell
    /// de la prueba) desde `cwd`.
    func cli(_ arguments: [String], cwd: URL? = nil, stdin: Data? = nil) throws -> VaultCommandOutput {
        let command = ([shell, installedScript] + arguments).map(ShellQuoting.singleQuoted).joined(separator: " ")
        return try run(command, stdin: stdin, cwd: cwd)
    }

    // MARK: VaultTransport

    func runVaultCommand(_ command: String) async throws -> VaultCommandOutput {
        try run(command)
    }

    func runVaultCommand(_ command: String, input: Data) async throws -> String {
        let output = try run(command, stdin: input)
        return output.stdout.split(separator: "\n").map(String.init).first { $0.contains("ARGOS_VAULT_") } ?? ""
    }

    func readVaultFile(_ relativePath: String) async throws -> String {
        let url = home.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        return try String(contentsOf: url, encoding: .utf8)
    }

    func writeVaultHeader(_ text: String, onlyIfAbsent: Bool) async throws -> Bool {
        let url = home.appendingPathComponent(VaultScript.headerRelativePath)
        if onlyIfAbsent, FileManager.default.fileExists(atPath: url.path) { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return true
    }

    func installVaultScript() async throws {
        let url = URL(fileURLWithPath: installedScript)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try VaultScript.source.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}

enum VaultTestData {
    /// Clave maestra fija (solo para pruebas y goldens).
    static let master = Data((0..<32).map { UInt8($0 * 7 + 3) })
    static let passphrase = "caballo correcto batería grapa"
    /// Iteraciones bajas para que las pruebas vayan rápido (el formato es el mismo).
    static let fastIterations: UInt32 = 1_000
}
