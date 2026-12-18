//
//  ClaudeEnginesModel.swift
//  ArgosCore
//
//  La tabla de Motores: Claude Code en cada servidor conectado. Lee todos a la vez al abrir y
//  prueba (`claude -p`) solo cuando se pide. El resultado de la última prueba se recuerda en el
//  dispositivo, por servidor: el Doctor no escribe en el servidor.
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
