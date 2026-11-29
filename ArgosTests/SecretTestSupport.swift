//
//  SecretTestSupport.swift
//  ArgosTests
//
//  Dobles del gestor de secretos: bóveda en memoria, autenticador que se puede negar y un
//  ejecutor que anota las operaciones (o las ejecuta DE VERDAD con /bin/sh en un HOME
//  temporal, para recorrer el camino completo sin servidor).
//

import Foundation
@testable import Argos

final class InMemorySecretVault: SecretVaultStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var metadata: [String: SecretVaultItem] = [:]
    private let key = Data(repeating: 7, count: 32)
    let synchronizes = false

    func items() throws -> [SecretVaultItem] {
        lock.lock(); defer { lock.unlock() }
        return metadata.values.sorted { $0.name < $1.name }
    }

    func value(named name: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[name]
    }

    @discardableResult
    func save(name: String, value: String, note: String, generated: Bool, origin: String?) throws -> SecretVaultItem {
        guard SecretName.isValid(name) else { throw SecretVaultError.invalidName }
        guard !value.isEmpty else { throw SecretVaultError.emptyValue }
        let item = SecretVaultItem(
            name: name, note: note, createdAt: Date(), updatedAt: Date(), generated: generated, origin: origin,
            fingerprints: SecretLeakScanner.fingerprints(of: value, key: key)
        )
        lock.lock(); defer { lock.unlock() }
        values[name] = value
        metadata[name] = item
        return item
    }

    func delete(name: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[name] = nil
        metadata[name] = nil
    }

    func fingerprintKey() throws -> Data { key }
}

@MainActor
final class FakeAuthenticator: SecretAuthenticating {
    var allow = true
    private(set) var reasons: [String] = []

    func authenticate(reason: String) async -> Bool {
        reasons.append(reason)
        return allow
    }
}

/// Anota cada operación y responde lo que se le diga (por defecto, `ok`).
final class RecordingSecretRunner: SecretRemoteRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [SecretRemoteOperation] = []
    var responder: @Sendable (SecretRemoteOperation) -> SecretOperationResult = { _ in
        SecretOperationResult(status: "ok", detail: "")
    }
    var terminal: String?

    var operations: [SecretRemoteOperation] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func runSecretOperation(_ operation: SecretRemoteOperation) async throws -> SecretOperationResult {
        lock.lock()
        recorded.append(operation)
        lock.unlock()
        return responder(operation)
    }

    func installSecretTool() async throws {}

    func terminalText(session: String) async -> String? { terminal }
}

/// Ejecuta las operaciones con el `dash` local sobre un HOME temporal.
struct LocalShellSecretRunner: SecretRemoteRunning {
    let home: URL

    func runSecretOperation(_ operation: SecretRemoteOperation) async throws -> SecretOperationResult {
        let output = try SecretShell.run(operation.command, home: home, stdin: operation.stdinLine.map { $0 + "\n" })
        guard let result = SecretOperationResult.parse(output.stdout) else { throw SecretDeliveryError.noResponse }
        return result
    }

    func installSecretTool() async throws {
        _ = try SecretShell.run(SecretScripts.installCommand, home: home)
    }

    func terminalText(session: String) async -> String? { nil }
}

enum SecretShell {
    struct Output {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    /// Ejecuta `command` con `/bin/dash -c` (o `shell`), HOME temporal, sin `timeout` en el PATH
    /// del Mac. Corre en su propio grupo de procesos (`perl setpgrp`): pasado `limit` se manda
    /// TERM y luego KILL a TODO el grupo (también a vigilantes y `sleep` en segundo plano, que
    /// si no mantendrían abierta la tubería y colgarían la lectura).
    static func run(
        _ command: String, home: URL, cwd: URL? = nil, stdin: String? = nil, environment: [String: String] = [:],
        shell: String = "/bin/dash", limit: TimeInterval = 30
    ) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-e", "setpgrp(0, 0); exec @ARGV or die", shell, "-c", command]
        // `PWD` lógico, como lo dejaría un shell al hacer `cd` (en macOS /var es /private/var).
        let base = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "PWD": (cwd ?? home).path]
        process.environment = base.merging(environment) { _, new in new }
        process.currentDirectoryURL = cwd ?? home
        let input = Pipe(), out = Pipe(), err = Pipe()
        process.standardInput = input
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let group = process.processIdentifier
        if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
        try? input.fileHandleForWriting.close()
        let watchdog = DispatchWorkItem {
            kill(-group, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { kill(-group, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: watchdog)
        defer { watchdog.cancel() }
        let stdoutData = out.fileHandleForReading.readDataToEndOfFile()
        let stderrData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(
            status: process.terminationStatus,
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData, as: UTF8.self)
        )
    }
}
