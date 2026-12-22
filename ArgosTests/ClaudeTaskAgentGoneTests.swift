//
//  ClaudeTaskAgentGoneTests.swift
//  ArgosTests
//
//  Un encargo cuyo agente ya no existe no se queda «trabajando» para siempre (y frenando la
//  cola de su proyecto), y el temporizador no mata los agentes que lanza una vuelta.
//

import Foundation
import Testing
@testable import Argos

extension ClaudeBudgetDispatcherTests.Box {

    struct MissingAgent: Error {}

    /// Id del agente del encargo (de su `meta`).
    func agentID(of task: ClaudeTask, project: String = "proyecto") throws -> String {
        let meta = try String(contentsOf: tasks.appendingPathComponent("\(project)/\(task.folder)/meta"), encoding: .utf8)
        guard let line = meta.split(separator: "\n").first(where: { $0.hasPrefix("agent=") }) else { throw MissingAgent() }
        return String(line.dropFirst("agent=".count))
    }

    /// Hace que el encargo arrancara hace `seconds` segundos.
    func backdate(_ task: ClaudeTask, seconds: Int, project: String = "proyecto") throws {
        let started = tasks.appendingPathComponent("\(project)/\(task.folder)/started")
        try "\(Int(Date().timeIntervalSince1970) - seconds)\n".write(to: started, atomically: true, encoding: .utf8)
    }

    /// Carpeta del agente `id` (la crea).
    func agentDirectory(_ id: String) throws -> URL {
        let dir = home.appendingPathComponent("\(PersistentAgentScript.rootRelativePath)/\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Un proceso vivo con `marker` en su línea de comandos, apuntado como el PID del agente
    /// `id`. Quien lo pide lo termina.
    func process(forAgent id: String, marker: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // `; :` evita que el shell se sustituya por `sleep` (y pierda el marcador).
        process.arguments = ["-c", "sleep 60; : \(marker)"]
        try process.run()
        try "\(process.processIdentifier)\n".write(
            to: try agentDirectory(id).appendingPathComponent("pid"), atomically: true, encoding: .utf8)
        return process
    }

    func tick(shell: String) throws { try sh("\(shell) \"$HOME/.config/argos/tasks/dispatch.sh\" tick") }

    func task(_ prefix: String) throws -> ClaudeTask? { try list().first { $0.folder.hasPrefix(prefix) } }
}

@Suite("Encargo cuyo agente ya no existe", .serialized)
struct ClaudeTaskAgentGoneTests {

    static let shells = ["/bin/sh", "/bin/dash"]

    @Test(arguments: shells)
    func siSuAgenteMurioFallaYLaColaSigue(shell: String) throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        try box.enqueue("aaa")
        try box.enqueue("bbbb")
        let first = try #require(try box.task("000001"))
        #expect(first.state == .running)
        #expect(try box.task("000002")?.state == .pending)
        try box.backdate(first, seconds: 300)

        try box.tick(shell: shell)
        let gone = try #require(try box.task("000001"))
        #expect(gone.state == .failed && gone.reason == .agentGone && gone.finished != nil)
        #expect(try box.task("000002")?.state == .running, "el siguiente del proyecto arranca")
    }

    @Test(arguments: shells)
    func unAgenteVivoSigueTrabajando(shell: String) throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        try box.enqueue("aaa")
        let task = try #require(try box.list().first)
        try box.backdate(task, seconds: 7200)
        let agent = try box.agentID(of: task)
        let process = try box.process(forAgent: agent, marker: agent)
        defer { process.terminate() }

        try box.tick(shell: shell)
        let still = try #require(try box.list().first)
        #expect(still.state == .running && still.reason == nil)
    }

    @Test(arguments: shells)
    func unAgenteHibernadoNoSeDaPorMuerto(shell: String) throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        try box.enqueue("aaa")
        let task = try #require(try box.list().first)
        try box.backdate(task, seconds: 7200)
        let dir = try box.agentDirectory(try box.agentID(of: task))
        try #"{"createdAt":"2026-12-21T19:22:00Z","hibernatedAt":"2026-12-21T21:00:00Z"}"#
            .write(to: dir.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8)

        try box.tick(shell: shell)
        #expect(try box.list().first?.state == .running)
    }

    @Test(arguments: shells)
    func unPIDQueAhoraEsDeOtroProcesoNoCuentaComoVivo(shell: String) throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        try box.enqueue("aaa")
        let task = try #require(try box.list().first)
        try box.backdate(task, seconds: 300)
        let process = try box.process(forAgent: try box.agentID(of: task), marker: "otro-proceso")
        defer { process.terminate() }

        try box.tick(shell: shell)
        let gone = try #require(try box.list().first)
        #expect(gone.state == .failed && gone.reason == .agentGone)
    }

    @Test(arguments: shells)
    func alArrancarSeLeDaTiempo(shell: String) throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        try box.enqueue("aaa")
        let task = try #require(try box.list().first)
        try box.backdate(task, seconds: 60)

        try box.tick(shell: shell)
        #expect(try box.list().first?.state == .running, "aún no hay proceso: está arrancando")
    }

    @Test func elTiempoMaximoSigueMandandoSobreElAgenteMuerto() throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        var request = ClaudeTaskRequest(prompt: "Encargo con tope", session: "proj", window: 0)
        request.target = .agent(id: "11111111-2222-4333-8444-555555555559", worktree: box.home.path, branch: "argos/encargo-tope")
        request.extraMeta = ["max_minutes": "1"]
        let incoming = box.tasks.appendingPathComponent("incoming")
        try "Encargo con tope".write(to: incoming.appendingPathComponent("tope.prompt"), atomically: true, encoding: .utf8)
        try request.metaText(directory: box.home.path).write(to: incoming.appendingPathComponent("tope.meta"), atomically: true, encoding: .utf8)
        try "read -r token\n".write(to: incoming.appendingPathComponent("tope.launch.sh"), atomically: true, encoding: .utf8)
        try "true\n".write(to: incoming.appendingPathComponent("tope.send.sh"), atomically: true, encoding: .utf8)
        try box.sh("sh \"$HOME/.config/argos/tasks/dispatch.sh\" enqueue proyecto tope")
        let task = try #require(try box.list().first)
        try box.backdate(task, seconds: 300)

        try box.tick()
        #expect(try box.list().first?.reason == .timeout)
    }
}

@Suite("Temporizador que no mata los agentes", .serialized)
struct ClaudeTaskTimerKillTests {

    static let oldUnit = "[Unit]\nDescription=Argos: encargos programados\n\n[Service]\nType=oneshot\nExecStart=/bin/sh /x/dispatch.sh tick\n"

    @Test func instalaElTemporizadorSinMatarLoQueLanzaUnaVuelta() {
        #expect(ClaudeTaskTimer.installCommand.contains(#"Type=oneshot\nKillMode=process\n"#))
        #expect(ClaudeTaskTimer.installCommand.contains("<key>AbandonProcessGroup</key><true/>"))
    }

    @Test(arguments: ClaudeTaskAgentGoneTests.shells)
    func elDespachadorCorrigeLaUnidadDeSystemdAnterior(shell: String) throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        let units = box.home.appendingPathComponent(".config/systemd/user", isDirectory: true)
        try FileManager.default.createDirectory(at: units, withIntermediateDirectories: true)
        let unit = units.appendingPathComponent("argos-tasks.service")
        try Self.oldUnit.write(to: unit, atomically: true, encoding: .utf8)

        try box.tick(shell: shell)
        let fixed = try String(contentsOf: unit, encoding: .utf8)
        #expect(fixed == Self.oldUnit.replacingOccurrences(of: "Type=oneshot\n", with: "Type=oneshot\nKillMode=process\n"))

        try box.tick(shell: shell)
        #expect(try String(contentsOf: unit, encoding: .utf8) == fixed, "solo una vez")
    }

    @Test func sinUnidadDeSystemdNoCreaNada() throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        try box.tick()
        #expect(!FileManager.default.fileExists(atPath: box.home.appendingPathComponent(".config/systemd").path))
    }
}
