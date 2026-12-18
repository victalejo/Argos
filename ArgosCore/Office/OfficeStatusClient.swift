//
//  OfficeStatusClient.swift
//  ArgosCore
//
//  Leer cómo está la oficina, pausarla y reanudarla (Argos 3.0, fase 6c) desde el Mac o el
//  iPhone/iPad, con el usuario del central (el que llega a WAHA): `argos-office-fetch status`,
//  `pause` y `resume`. Pausar deja `paused` en la carpeta compartida de la oficina; mientras
//  exista, sus puestos no leen correo, no proponen, no redactan ni envían, y el central tampoco
//  envía nada. El lector de WhatsApp sigue leyendo para no perder mensajes.
//

import Foundation

enum OfficeStatusError: LocalizedError, Equatable {
    /// El central tiene un `argos-office-fetch` anterior a la fase 6c.
    case outdated
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .outdated:
            return String(localized: "Los scripts de la oficina de este servidor son de una versión anterior: actualízalos para ver su estado.")
        case .failed(let detail):
            return String(localized: "No se pudo leer la oficina: \(detail)")
        }
    }
}

struct OfficeStatusClient: Sendable {
    let transport: any WorkTransport

    private static var script: String { "python3 \"$HOME/\(OfficeFetchScript.installedRelativePath)\"" }
    static var statusCommand: String { "\(script) status" }
    static var resumeCommand: String { "\(script) resume" }
    static func pauseCommand(device: String) -> String {
        let clean = device.filter { $0.isASCII && !$0.isWhitespace && !$0.isNewline }.prefix(128)
        return "\(script) pause \(ShellQuoting.singleQuoted(String(clean)))"
    }

    func read(now: @Sendable () -> Date = { Date() }) async throws -> OfficeStatusReading {
        let output = try await transport.runWorkCommand(Self.statusCommand)
        if let reading = OfficeStatusReading.parse(output.stdout, receivedAt: now()) { return reading }
        if output.exitCode == 64 { throw OfficeStatusError.outdated }
        throw OfficeStatusError.failed(Self.detail(output))
    }

    func setPaused(_ paused: Bool, device: String) async throws {
        let command = paused ? Self.pauseCommand(device: device) : Self.resumeCommand
        let output = try await transport.runWorkCommand(command)
        let marker = paused ? "ARGOS_OFFICE_PAUSED" : "ARGOS_OFFICE_RESUMED"
        guard output.stdout.split(separator: "\n").contains(where: { $0 == marker }) else {
            throw output.exitCode == 64 ? OfficeStatusError.outdated : OfficeStatusError.failed(Self.detail(output))
        }
    }

    private static func detail(_ output: WorkCommandOutput) -> String {
        let text = output.stderr.isEmpty ? output.stdout : output.stderr
        let line = text.split(separator: "\n").last.map(String.init) ?? String(localized: "sin respuesta")
        return OfficeStatusReading.clean(line, limit: 200)
    }
}

/// El estado de la oficina para la pantalla Oficina: lo lee al abrirla y cada minuto mientras
/// se ve, y pausa o reanuda.
@MainActor
@Observable
final class OfficeStatusModel {
    private(set) var reading: OfficeStatusReading?
    private(set) var loadedAt: Date?
    private(set) var error: String?
    private(set) var isChangingPause = false

    func load(_ transport: (any WorkTransport)?) async {
        guard let transport else {
            reading = nil
            error = nil
            return
        }
        do {
            reading = try await OfficeStatusClient(transport: transport).read()
            loadedAt = Date()
            error = nil
        } catch {
            Log.store.error("Oficina: no se pudo leer su estado: \(error.localizedDescription, privacy: .private)")
            self.error = error.userMessage
        }
    }

    func setPaused(_ paused: Bool, device: String, transport: (any WorkTransport)?) async {
        guard let transport, !isChangingPause else { return }
        isChangingPause = true
        defer { isChangingPause = false }
        do {
            try await OfficeStatusClient(transport: transport).setPaused(paused, device: device)
            error = nil
        } catch {
            Log.store.error("Oficina: no se pudo cambiar la pausa: \(error.localizedDescription, privacy: .private)")
            self.error = error.userMessage
        }
        await load(transport)
    }
}
