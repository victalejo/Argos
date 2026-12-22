//
//  ClaudeLimitBrakeTests.swift
//  ArgosTests
//

import Foundation
import Testing
@testable import Argos

@Suite("Freno de encargos por uso de Claude")
struct ClaudeLimitBrakeTests {

    @Test(arguments: [
        (nil, ClaudeLimitBrake.standard), ("", .standard), ("90", .percent(90)), (" 95 \n", .percent(95)),
        ("off\n", .off), ("0", .standard), ("101", .standard), ("1000", .standard), ("abc", .standard),
        ("007", .percent(7)), ("90\r\n", .percent(90)), ("70\nresto", .percent(70)), ("-5", .standard),
        ("8 0", .percent(80)), ("OFF", .standard),
    ] as [(String?, ClaudeLimitBrake)])
    func leeComoElDespachador(text: String?, expected: ClaudeLimitBrake) {
        #expect(ClaudeLimitBrake.parse(text) == expected)
    }

    @Test func laRespuestaDelServidor() {
        #expect(ClaudeLimitBrake.parseRead("ARGOS_BRAKE 95\n") == .percent(95))
        #expect(ClaudeLimitBrake.parseRead("ARGOS_BRAKE \n") == .standard)
        #expect(ClaudeLimitBrake.parseRead("ARGOS_BRAKE\n") == .standard)
        #expect(ClaudeLimitBrake.parseRead("ARGOS_BRAKE off\n") == .off)
        #expect(ClaudeLimitBrake.parseRead("") == nil, "salida cortada")
    }

    @Test func seGuardaYSeLeeEnElServidor() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        #expect(ClaudeLimitBrake.parseRead(try LocalShell.run(ClaudeLimitBrake.readCommand, home: home).stdout) == .standard)
        for brake in ClaudeLimitBrake.choices {
            let saved = try LocalShell.run(ClaudeLimitBrake.writeCommand(brake), home: home)
            #expect(saved.stdout.contains(ClaudeLimitBrake.savedMarker))
            #expect(ClaudeLimitBrake.parseRead(try LocalShell.run(ClaudeLimitBrake.readCommand, home: home).stdout) == brake)
        }
        let file = home.appendingPathComponent(ClaudeLimitBrake.relativePath)
        #expect(try String(contentsOf: file, encoding: .utf8) == "off\n")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func cadaOpcionTieneTitulo() {
        #expect(ClaudeLimitBrake.choices.contains(.standard))
        #expect(Set(ClaudeLimitBrake.choices.map(\.title)).count == ClaudeLimitBrake.choices.count)
    }
}

/// El despachador real con el freno del servidor (encargos en agente con scripts de mentira).
@Suite("Freno de encargos (despachador)", .serialized)
struct ClaudeLimitBrakeDispatcherTests {

    private static func box(used: Double) throws -> ClaudeBudgetDispatcherTests.Box {
        let box = try ClaudeBudgetDispatcherTests.Box()
        try box.limits(used: used, resetsAt: Int(Date().timeIntervalSince1970) + 3600)
        return box
    }

    @Test func sinAjusteFrenaAl90YAlSubirloArranca() throws {
        let box = try Self.box(used: 92)
        defer { box.close() }
        try box.enqueue("aaa")
        let waiting = try #require(try box.list().first)
        #expect(waiting.state == .pending && waiting.reason == .limit)

        try box.write("95\n", ClaudeLimitBrake.relativePath)
        try box.tick()
        #expect(try box.list().first?.state == .running)
    }

    @Test(arguments: [("off\n", true), ("90\n", false), ("basura\n", false), ("93", true)])
    func respetaElValorDelServidor(value: String, launches: Bool) throws {
        let box = try Self.box(used: 92)
        defer { box.close() }
        try box.write(value, ClaudeLimitBrake.relativePath)
        try box.enqueue("aaa")
        let task = try #require(try box.list().first)
        #expect((task.state == .running) == launches)
        if !launches { #expect(task.reason == .limit) }
    }
}

/// Un encargo en agente sin tiempo máximo (tareas de la oficina, lo que pide Claude) no vence.
@Suite("Encargos sin tiempo máximo", .serialized)
struct ClaudeTaskNoTimeLimitTests {

    @Test func unEncargoEnAgenteSinTopeNoVenceEnLaSiguienteVuelta() throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        try box.enqueue("aaa")
        let task = try #require(try box.list().first)
        #expect(task.state == .running)
        // Arrancó hace dos horas y su agente sigue vivo.
        try box.backdate(task, seconds: 7200)
        let agent = try box.agentID(of: task)
        let process = try box.process(forAgent: agent, marker: agent)
        defer { process.terminate() }
        try box.tick()
        let still = try #require(try box.list().first)
        #expect(still.state == .running && still.reason == nil)
    }
}

@Suite("Servidor de la oficina recordado")
struct OfficeServerMemoryTests {

    @Test func recuerdaElUltimoYNoLoOlvidaPorUnSondeoFallido() throws {
        let suite = "argos-tests-office-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vic = Server(name: "vic", host: "10.0.0.1", port: 22, username: "u", authMethod: .password)
        let dev = Server(name: "dev", host: "10.0.0.2", port: 22, username: "u", authMethod: .password)
        #expect(OfficeServerMemory.server(in: [vic, dev], defaults: defaults) == nil)

        OfficeServerMemory.remember(vic.id, in: defaults)
        OfficeServerMemory.remember(nil, in: defaults)
        #expect(OfficeServerMemory.server(in: [vic, dev], defaults: defaults)?.id == vic.id)

        OfficeServerMemory.remember(dev.id, in: defaults)
        #expect(OfficeServerMemory.remembered(in: defaults) == dev.id)
        #expect(OfficeServerMemory.server(in: [vic], defaults: defaults) == nil, "un servidor borrado no se conecta")
    }
}
