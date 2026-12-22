//
//  ClaudeEnginesModel.swift
//  ArgosCore
//
//  La tabla de Motores: Claude Code y los demás CLI (`EngineInventory`) en cada servidor
//  conectado. Lee todos a la vez al abrir y prueba (`claude -p`, `codex exec`, `opencode run`,
//  `muse exec`) solo cuando se pide. El resultado de la última prueba se recuerda en el dispositivo, por servidor y motor:
//  el Doctor no escribe en el servidor. Lo único que se escribe allí son los frenos de encargos
//  por uso de cada motor (`ClaudeLimitBrake`), cuando el usuario los cambia.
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
        /// Freno de encargos de cada motor; vacío hasta leerlos.
        var brakes: [AgentEngine: ClaudeLimitBrake] = [:]
        /// El motor cuyo freno se está guardando.
        var savingBrake: AgentEngine?
        var brakeError: String?
        /// El de Claude (`nil` hasta leerlo).
        var brake: ClaudeLimitBrake? { brakes[.claude] }
        /// Los demás CLI; `nil` hasta leerlos.
        var engines: [EngineCLI: EngineCLIStatus]?
        var enginesError: String?
        /// Los CLI cuya prueba está en marcha.
        var cliTesting: Set<EngineCLI> = []
        /// La última prueba de cada CLI.
        var cliTests: [EngineCLI: ClaudeEngineTest] = [:]

        var summary: ClaudeEngineSummary { ClaudeEngineSummary(status: error == nil ? status : nil, test: test) }

        func summary(for cli: EngineCLI) -> EngineCLISummary {
            let status = enginesError == nil ? engines?[cli] : nil
            return EngineCLISummary(cli: cli, status: status, test: cliTests[cli])
        }
    }

    private(set) var servers: [Server]
    private let transports: [UUID: any WorkTransport]
    private let defaults: UserDefaults

    init(candidates: [WorkHubCandidate], defaults: UserDefaults = .standard) {
        self.defaults = defaults
        servers = candidates.map { (candidate: WorkHubCandidate) -> Server in
            var tests: [EngineCLI: ClaudeEngineTest] = [:]
            for cli in EngineCLI.allCases {
                tests[cli] = Self.storedTest(candidate.id, engine: cli.rawValue, in: defaults)
            }
            return Server(id: candidate.id, name: candidate.name, test: Self.storedTest(candidate.id, in: defaults),
                          cliTests: tests)
        }
        transports = Dictionary(candidates.map { ($0.id, $0.transport) }, uniquingKeysWith: { first, _ in first })
    }

    var isTesting: Bool { servers.contains { $0.testing || !$0.cliTesting.isEmpty } }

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
        async let claude: Void = readClaude(id, transport: transport)
        async let engines: Void = readEngines(id, transport: transport)
        async let brake: Void = readBrake(id, transport: transport)
        _ = await (claude, engines, brake)
    }

    private func readClaude(_ id: UUID, transport: any WorkTransport) async {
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

    private func readEngines(_ id: UUID, transport: any WorkTransport) async {
        do {
            let output = try await transport.runWorkCommand(EngineInventory.command)
            guard let i = index(of: id) else { return }
            if let engines = EngineInventory.parse(output.stdout) {
                servers[i].engines = engines
                servers[i].enginesError = nil
            } else {
                servers[i].enginesError = String(localized: "La respuesta del servidor llegó cortada.")
            }
        } catch {
            Log.store.error("Motores: no se pudieron leer los CLI de un servidor: \(error.userMessage, privacy: .private)")
            if let i = index(of: id) { servers[i].enginesError = error.userMessage }
        }
    }

    private func readBrake(_ id: UUID, transport: any WorkTransport) async {
        do {
            let output = try await transport.runWorkCommand(ClaudeLimitBrake.readAllCommand)
            guard let i = index(of: id) else { return }
            var brakes: [AgentEngine: ClaudeLimitBrake] = [:]
            for engine in AgentEngine.allCases {
                brakes[engine] = ClaudeLimitBrake.parseRead(output.stdout, engine: engine)
            }
            if brakes.count == AgentEngine.allCases.count {
                servers[i].brakes = brakes
                servers[i].brakeError = nil
            } else {
                servers[i].brakeError = String(localized: "No se pudo leer el freno de encargos.")
            }
        } catch {
            Log.store.error("Motores: no se pudo leer el freno de encargos: \(error.userMessage, privacy: .private)")
            if let i = index(of: id) { servers[i].brakeError = error.userMessage }
        }
    }

    /// Cambia el freno de encargos de un motor en el servidor (lo respetan todos los dispositivos).
    func setBrake(_ brake: ClaudeLimitBrake, engine: AgentEngine = .claude, for id: UUID) async {
        guard let transport = transports[id], let index = index(of: id), servers[index].savingBrake == nil,
              servers[index].brakes[engine] != brake
        else { return }
        let previous = servers[index].brakes[engine]
        servers[index].brakes[engine] = brake
        servers[index].savingBrake = engine
        defer { if let index = self.index(of: id) { servers[index].savingBrake = nil } }
        do {
            let output = try await transport.runWorkCommand(ClaudeLimitBrake.writeCommand(brake, engine: engine))
            guard let i = self.index(of: id) else { return }
            if output.stdout.contains(ClaudeLimitBrake.savedMarker) {
                servers[i].brakeError = nil
            } else {
                servers[i].brakes[engine] = previous
                servers[i].brakeError = String(localized: "No se pudo guardar el freno de encargos.")
            }
        } catch {
            Log.store.error("Motores: no se pudo guardar el freno de encargos: \(error.userMessage, privacy: .private)")
            guard let i = self.index(of: id) else { return }
            servers[i].brakes[engine] = previous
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

    /// Hace a ese CLI la pregunta corta de prueba en ese servidor y recuerda el resultado.
    func test(_ cli: EngineCLI, on id: UUID) async {
        guard let transport = transports[id], let index = index(of: id), !servers[index].cliTesting.contains(cli) else { return }
        servers[index].cliTesting.insert(cli)
        defer { if let index = self.index(of: id) { servers[index].cliTesting.remove(cli) } }
        do {
            let output = try await transport.runWorkCommand(EngineInventory.testCommand(cli))
            let result = ClaudeEngineProbe.parseTest(output.stdout)
                ?? ClaudeEngineTest(ok: false, at: Date(), seconds: 0)
            guard let i = self.index(of: id) else { return }
            servers[i].cliTests[cli] = result
            Self.store(result, for: id, engine: cli.rawValue, in: defaults)
        } catch {
            Log.store.error("Motores: la prueba de un CLI no terminó: \(error.userMessage, privacy: .private)")
            if let i = self.index(of: id) { servers[i].enginesError = error.userMessage }
        }
    }

    /// Prueba los servidores donde Claude Code y cada CLI tienen sesión.
    func testAll() async {
        let claude = servers.filter { $0.status?.installed == true && $0.status?.loggedIn != false }.map(\.id)
        let clis: [(EngineCLI, UUID)] = servers.flatMap { (server: Server) -> [(EngineCLI, UUID)] in
            EngineCLI.allCases.filter { server.summary(for: $0).testable }.map { ($0, server.id) }
        }
        await withTaskGroup(of: Void.self) { group in
            for id in claude {
                group.addTask { await self.test(id) }
            }
            for (cli, id) in clis {
                group.addTask { await self.test(cli, on: id) }
            }
        }
    }

    private func index(of id: UUID) -> Int? {
        servers.firstIndex { $0.id == id }
    }

    // MARK: - Última prueba (en el dispositivo)

    static func storageKey(_ id: UUID, engine: String = "claude") -> String { "engines.\(engine).test.\(id.uuidString)" }

    static func storedTest(_ id: UUID, engine: String = "claude", in defaults: UserDefaults) -> ClaudeEngineTest? {
        guard let data = defaults.data(forKey: storageKey(id, engine: engine)) else { return nil }
        return try? JSONDecoder().decode(ClaudeEngineTest.self, from: data)
    }

    static func store(_ test: ClaudeEngineTest, for id: UUID, engine: String = "claude", in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(test) else { return }
        defaults.set(data, forKey: storageKey(id, engine: engine))
    }
}
