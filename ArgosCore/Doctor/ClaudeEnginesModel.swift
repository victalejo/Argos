//
//  ClaudeEnginesModel.swift
//  ArgosCore
//
//  La tabla de Motores: Claude Code en cada servidor conectado. Lee todos a la vez al abrir y
//  prueba (`claude -p`) solo cuando se pide. El resultado de la última prueba se recuerda en el
//  dispositivo, por servidor: el Doctor no escribe en el servidor. Lo único que se escribe allí
//  es el freno de encargos por uso (`ClaudeLimitBrake`), cuando el usuario lo cambia.
//

import Foundation
import os

@MainActor
@Observable
final class ClaudeEnginesModel {

    struct Server: Identifiable {
        let id: UUID
        let name: String
        var status: ClaudeEngineStatus?
        var error: String?
        var loading = false
        var testing = false
        var test: ClaudeEngineTest?
        /// `nil` hasta leerlo.
        var brake: ClaudeLimitBrake?
        var savingBrake = false
        var brakeError: String?

        var summary: ClaudeEngineSummary { ClaudeEngineSummary(status: error == nil ? status : nil, test: test) }
    }

    private(set) var servers: [Server]
    private let transports: [UUID: any WorkTransport]
    private let defaults: UserDefaults

    init(candidates: [WorkHubCandidate], defaults: UserDefaults = .standard) {
        self.defaults = defaults
        servers = candidates.map { Server(id: $0.id, name: $0.name, test: Self.storedTest($0.id, in: defaults)) }
        transports = Dictionary(candidates.map { ($0.id, $0.transport) }, uniquingKeysWith: { first, _ in first })
    }

    var isTesting: Bool { servers.contains { $0.testing } }

    func load() async {
        await withTaskGroup(of: Void.self) { group in
            for id in servers.map(\.id) {
                group.addTask { await self.read(id) }
            }
        }
    }

    func read(_ id: UUID) async {
        guard let transport = transports[id], let index = index(of: id), !servers[index].loading else { return }
        servers[index].loading = true
        defer { if let index = self.index(of: id) { servers[index].loading = false } }
        do {
            let output = try await transport.runWorkCommand(ClaudeEngineProbe.command)
            guard let i = self.index(of: id) else { return }
            if let status = ClaudeEngineProbe.parse(output.stdout) {
                servers[i].status = status
                servers[i].error = nil
            } else {
                servers[i].error = String(localized: "La respuesta del servidor llegó cortada.")
            }
        } catch {
            Log.store.error("Motores: no se pudo leer un servidor: \(error.userMessage, privacy: .private)")
            if let i = self.index(of: id) { servers[i].error = error.userMessage }
        }
        await readBrake(id, transport: transport)
    }

    private func readBrake(_ id: UUID, transport: any WorkTransport) async {
        do {
            let output = try await transport.runWorkCommand(ClaudeLimitBrake.readCommand)
            guard let i = index(of: id) else { return }
            if let brake = ClaudeLimitBrake.parseRead(output.stdout) {
                servers[i].brake = brake
                servers[i].brakeError = nil
            } else {
                servers[i].brakeError = String(localized: "No se pudo leer el freno de encargos.")
            }
        } catch {
            Log.store.error("Motores: no se pudo leer el freno de encargos: \(error.userMessage, privacy: .private)")
            if let i = index(of: id) { servers[i].brakeError = error.userMessage }
        }
    }

    /// Cambia el freno de encargos del servidor (lo respetan todos los dispositivos).
    func setBrake(_ brake: ClaudeLimitBrake, for id: UUID) async {
        guard let transport = transports[id], let index = index(of: id), !servers[index].savingBrake,
              servers[index].brake != brake
        else { return }
        let previous = servers[index].brake
        servers[index].brake = brake
        servers[index].savingBrake = true
        defer { if let index = self.index(of: id) { servers[index].savingBrake = false } }
        do {
            let output = try await transport.runWorkCommand(ClaudeLimitBrake.writeCommand(brake))
            guard let i = self.index(of: id) else { return }
            if output.stdout.contains(ClaudeLimitBrake.savedMarker) {
                servers[i].brakeError = nil
            } else {
                servers[i].brake = previous
                servers[i].brakeError = String(localized: "No se pudo guardar el freno de encargos.")
            }
        } catch {
            Log.store.error("Motores: no se pudo guardar el freno de encargos: \(error.userMessage, privacy: .private)")
            guard let i = self.index(of: id) else { return }
            servers[i].brake = previous
            servers[i].brakeError = String(localized: "No se pudo guardar el freno: \(error.userMessage)")
        }
    }

    /// Hace la pregunta corta de prueba en ese servidor y recuerda el resultado.
    func test(_ id: UUID) async {
        guard let transport = transports[id], let index = index(of: id), !servers[index].testing else { return }
        servers[index].testing = true
        defer { if let index = self.index(of: id) { servers[index].testing = false } }
        do {
            let output = try await transport.runWorkCommand(ClaudeEngineProbe.testCommand)
            let result = ClaudeEngineProbe.parseTest(output.stdout)
                ?? ClaudeEngineTest(ok: false, at: Date(), seconds: 0)
            guard let i = self.index(of: id) else { return }
            servers[i].test = result
            Self.store(result, for: id, in: defaults)
        } catch {
            Log.store.error("Motores: la prueba no terminó: \(error.userMessage, privacy: .private)")
            if let i = self.index(of: id) { servers[i].error = error.userMessage }
        }
    }

    /// Prueba los servidores donde Claude Code tiene sesión.
    func testAll() async {
        let ready = servers.filter { $0.status?.installed == true && $0.status?.loggedIn != false }.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in ready {
                group.addTask { await self.test(id) }
            }
        }
    }

    private func index(of id: UUID) -> Int? {
        servers.firstIndex { $0.id == id }
    }

    // MARK: - Última prueba (en el dispositivo)

    static func storageKey(_ id: UUID) -> String { "engines.claude.test.\(id.uuidString)" }

    static func storedTest(_ id: UUID, in defaults: UserDefaults) -> ClaudeEngineTest? {
        guard let data = defaults.data(forKey: storageKey(id)) else { return nil }
        return try? JSONDecoder().decode(ClaudeEngineTest.self, from: data)
    }

    static func store(_ test: ClaudeEngineTest, for id: UUID, in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(test) else { return }
        defaults.set(data, forKey: storageKey(id))
    }
}
