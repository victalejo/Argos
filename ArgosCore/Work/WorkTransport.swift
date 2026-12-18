//
//  WorkTransport.swift
//  ArgosCore
//
//  Lo que necesita el log de trabajo de una conexión: ejecutar un comando de `argos-work`
//  y escribirle eventos por stdin (nunca por argumentos). `SSHService` lo implementa sobre
//  la conexión compartida; los tests usan un `sh` local sobre un `$HOME` temporal, así que
//  `WorkLogClient` se prueba contra el script real.
//

import Foundation

struct WorkCommandOutput: Sendable, Equatable {
    let stdout: String
    let stderr: String
    let exitCode: Int
}

protocol WorkTransport: Sendable {
    /// No lanza por el código de salida.
    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput
    /// Escribe `input` por stdin y devuelve la primera línea de stdout que empiece por
    /// `ARGOS_WORK_`.
    func runWorkCommand(_ command: String, input: Data) async throws -> String
}

extension SSHService: WorkTransport {

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        try RemoteCommandLimit.check(command)
        let result = try await run(command)
        return WorkCommandOutput(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode)
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        let bounded = Self.boundedInput(command, byteCount: input.count)
        try RemoteCommandLimit.check(bounded)
        return try await AgentStdinExchange.firstLine(
            service: self, command: bounded, input: [UInt8](input), accept: { $0.hasPrefix("ARGOS_WORK_") }
        )
    }

    /// El canal no cierra stdin hasta tener la respuesta: una orden que lee hasta el final
    /// (`argos-work append`, las fuentes de la oficina) se quedaría esperando hasta el plazo.
    /// `head -c` lee exactamente lo enviado y le da el final en cuanto llega.
    static func boundedInput(_ command: String, byteCount: Int) -> String {
        "head -c \(max(0, byteCount)) | { \(command); }"
    }
}

enum WorkLogError: LocalizedError, Equatable {
    case failed(String)
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message):
            return String(localized: "El servidor no pudo guardar las tareas: \(message)")
        case .unexpected(let output):
            return String(localized: "Respuesta inesperada del log de tareas: \(output)")
        }
    }
}

/// Operaciones del log de trabajo sobre un servidor.
struct WorkLogClient: Sendable {
    let transport: any WorkTransport

    /// Escribe eventos (instala `argos-work` si falta). Devuelve cuántos eran nuevos.
    @discardableResult
    func append(_ events: [WorkEvent]) async throws -> Int {
        guard !events.isEmpty else { return 0 }
        let lines = try events.map(WorkScript.appendLine).joined(separator: "\n") + "\n"
        let command = "\(WorkScript.installCommand) && \(WorkScript.appendCommand)"
        let line = try await transport.runWorkCommand(command, input: Data(lines.utf8))
        let fields = line.split(separator: " ")
        guard fields.count == 4, fields[0] == "ARGOS_WORK_APPENDED", let new = Int(fields[1]), let bad = Int(fields[3]) else {
            throw WorkLogError.unexpected(String(line.prefix(200)))
        }
        if bad > 0 { Log.store.error("argos-work rechazó \(bad, privacy: .public) eventos") }
        return new
    }

    /// Una página de eventos desde `cursor`.
    func page(after cursor: Int, max: Int = 2000) async throws -> WorkLogPage {
        let output = try await transport.runWorkCommand(WorkScript.listCommand(cursor: cursor, max: max))
        guard output.exitCode == 0 else { throw WorkLogError.failed(Self.firstLine(output.stderr)) }
        guard let page = WorkLogReading.page(output.stdout) else {
            throw WorkLogError.unexpected(String(output.stdout.prefix(200)))
        }
        return page
    }

    /// Sube y baja del central. Sin central configurado no hace nada.
    func sync() async throws {
        let output = try await transport.runWorkCommand(WorkScript.syncCommand)
        guard output.exitCode == 0 else { throw WorkLogError.failed(Self.firstLine(output.stderr)) }
    }

    private static func firstLine(_ text: String) -> String {
        String(text.split(separator: "\n").first?.prefix(300) ?? "")
    }
}
