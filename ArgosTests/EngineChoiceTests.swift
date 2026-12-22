//
//  EngineChoiceTests.swift
//  ArgosTests
//
//  Reparto automático de encargos entre motores (Argos 3.0, fase 5, paso 3): la elección en
//  la app, los motores permitidos por proyecto, la cuota de Codex y el despachador real (sh y
//  dash) eligiendo con cuotas y frenos de mentira.
//

import Foundation
import Testing
@testable import Argos

@Suite("Elección de motor")
struct EngineChoiceTests {

    @Test func lasOpcionesSalenDeLosMotoresDelProyecto() {
        #expect(EngineChoice.options(allowed: [.codex]) == [.engine(.codex)])
        #expect(EngineChoice.options(allowed: [.codex, .claude]) == [.automatic, .engine(.claude), .engine(.codex)])
        #expect(EngineChoice.options(allowed: []) == [.engine(.claude)], "nunca sin motor")
    }

    @Test func unaEleccionQueYaNoSePermiteCaeEnLaPrimeraOpcion() {
        #expect(EngineChoice.engine(.codex).effective(allowed: [.claude]) == .engine(.claude))
        #expect(EngineChoice.automatic.effective(allowed: [.codex]) == .engine(.codex))
        #expect(EngineChoice.engine(.claude).effective(allowed: AgentEngine.allCases) == .engine(.claude))
        #expect(EngineChoice.automatic.candidates(allowed: [.codex, .claude]) == [.claude, .codex], "Claude primero")
        #expect(EngineChoice.engine(.codex).candidates(allowed: AgentEngine.allCases) == [.codex])
    }

    @Test func elMetaDeUnEncargoAutomatico() {
        var request = ClaudeTaskRequest(prompt: "Arregla el login", session: "p", window: 0)
        request.target = .agent(id: "a", worktree: "/srv/p-encargo-x", branch: "argos/encargo-x")
        request.engines = [.claude, .codex]
        let meta = request.metaText(directory: "/srv/p")
        #expect(meta.contains("\nengines=claude,codex\n"))
        #expect(!meta.contains("\nengine="), "launch.sh es el de Claude: lo que lanza un despachador anterior")

        request.engines = [.codex]
        request.engine = .codex
        #expect(!request.isAutomatic)
        #expect(!request.metaText(directory: "/srv/p").contains("engines="))
    }

    @Test func laListaDiceElMotorElegido() {
        let pending = ClaudeTask.parse(listOutput: "@@task p/000001-a\nstate pending\nmeta target=agent\nmeta engines=claude,codex\n")
        #expect(pending.first?.automaticEngine == true)
        #expect(pending.first?.engineLabel == "Motor automático")
        let running = ClaudeTask.parse(listOutput: "@@task p/000001-a\nstate running\nstarted 1797878948\nmeta target=agent\nmeta engines=claude,codex\nmeta engine=codex\n")
        #expect(running.first?.engine == .codex)
        #expect(running.first?.engineLabel == "Codex (automático)")
        let manual = ClaudeTask.parse(listOutput: "@@task p/000001-a\nstate running\nmeta target=agent\nmeta engine=codex\n")
        #expect(manual.first?.engineLabel == "Codex")
        let claude = ClaudeTask.parse(listOutput: "@@task p/000001-a\nstate running\nmeta target=agent\n")
        #expect(claude.first?.engineLabel == nil)
    }

    @Test func losMotivosNuevosSeEntienden() {
        let tasks = ClaudeTask.parse(listOutput: "@@task p/000001-a\nstate pending\nreason limit-codex\n@@task p/000002-b\nstate pending\nreason engines\n")
        #expect(tasks.map(\.reason) == [.limitCodex, .engines])
    }
}

@Suite("Motores permitidos por proyecto")
struct ProjectEnginesTests {

    static let projectID = ProjectMemoryFormatTests.projectID

    static func document(engines: String) -> ProjectsDocument {
        let text = """
            {"version":1,"projects":[{"id":"\(projectID.uuidString)","name":"P","path":"/srv/p","createdAt":"2026-01-01T00:00:00Z","futuro":7,"engines":\(engines)}]}
            """
        return try! ProjectsDocument.parse(text)
    }

    @Test func sinClaveTodos() {
        let doc = ProjectMemoryFormatTests.document()
        #expect(doc.allProjectEngines.isEmpty)
        #expect(ProjectEngines.parse(nil) == .all)
        #expect(ProjectEngines.all.json == nil, "todos: sin clave")
    }

    @Test func conservaLosQueNoConoceYNuncaQuedaSinMotor() throws {
        let doc = Self.document(engines: #"["codex","grok"]"#)
        let engines = try #require(doc.allProjectEngines[Self.projectID])
        #expect(engines.allowed == [AgentEngine.codex] && engines.unknown == ["grok"])

        let onlyFuture = ProjectEngines.parse(.array([.string("hermes")]))
        #expect(onlyFuture.allowed == AgentEngine.allCases, "sin ninguno conocido vale como todos")
        #expect(onlyFuture.unknown == ["hermes"])
        #expect(throws: ProjectEnginesError.noEngine) { try engines.setting(.codex, allowed: false) }
    }

    @Test func seGuardaEnSuEntradaSinTocarLoDemas() throws {
        let doc = Self.document(engines: #"["codex","grok"]"#)
        let updated = try doc.updatingEngines(projectID: Self.projectID) { try $0.setting(.claude, allowed: true) }
        let data = try updated.encoded()
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entry = try #require((root["projects"] as? [[String: Any]])?.first)
        #expect(entry["futuro"] as? Int == 7, "las claves que no conoce se conservan")
        let text = String(decoding: data, as: UTF8.self)
        let reread = try ProjectsDocument.parse(text)
        let engines = try #require(reread.allProjectEngines[Self.projectID])
        #expect(engines.allowed == [AgentEngine.claude, .codex] && engines.unknown == ["grok"])

        // Todos y sin desconocidos: la clave desaparece.
        let plain = Self.document(engines: #"["codex","opencode","muse"]"#)
        let all = try plain.updatingEngines(projectID: Self.projectID) { try $0.setting(.claude, allowed: true) }
        #expect(!String(decoding: try all.encoded(), as: UTF8.self).contains("engines"))
    }

    @Test func unFormatoRaroNoSeReescribe() throws {
        let doc = Self.document(engines: #"{"claude":true}"#)
        #expect(doc.allProjectEngines[Self.projectID]?.isWritable == false)
        #expect(throws: ProjectEnginesError.unreadable) {
            try doc.updatingEngines(projectID: Self.projectID) { $0 }
        }
        #expect(throws: ProjectEnginesError.projectNotFound) {
            try doc.updatingEngines(projectID: UUID()) { $0 }
        }
    }

    @Test func elInformeDeProyectosLosLleva() {
        let report = ProjectsLoadReport(document: Self.document(engines: #"["claude"]"#))
        #expect(report.engines[Self.projectID]?.allowed == [AgentEngine.claude])
    }
}

@Suite("Freno por motor")
struct EngineBrakeTests {

    @Test func cadaMotorTieneSuArchivoYSuMarcador() throws {
        #expect(ClaudeLimitBrake.relativePath == ".config/argos/claude-brake", "el de siempre")
        #expect(ClaudeLimitBrake.relativePath(for: .codex) == ".config/argos/codex-brake")
        #expect(ClaudeLimitBrake.standard == .percent(90))

        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let saved = try LocalShell.run(ClaudeLimitBrake.writeCommand(.off, engine: .codex), home: home)
        #expect(saved.stdout.contains(ClaudeLimitBrake.savedMarker))
        let read = try LocalShell.run(ClaudeLimitBrake.readAllCommand, home: home).stdout
        #expect(ClaudeLimitBrake.parseRead(read, engine: .codex) == .off)
        #expect(ClaudeLimitBrake.parseRead(read) == .standard, "el de Claude no cambia")
        #expect(ClaudeLimitBrake.parseRead("ARGOS_BRAKE_CODEX 80\n") == nil, "no se confunden")
    }
}

@Suite("Cuota de Codex")
struct CodexQuotaTests {

    static let now = Int(Date().timeIntervalSince1970)

    /// Una línea `token_count` como las de codex-cli 0.179.
    static func event(primary: (Double, Int)?, secondary: (Double, Int)? = nil) -> String {
        func window(_ value: (Double, Int)?) -> String {
            guard let value else { return "null" }
            return #"{"used_percent":\#(value.0),"window_minutes":10080,"resets_at":\#(value.1)}"#
        }
        return #"{"timestamp":"2026-12-21T17:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10}},"rate_limits":{"limit_id":"codex","limit_name":null,"primary":\#(window(primary)),"secondary":\#(window(secondary)),"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"individual_limit":null,"plan_type":"prolite","rate_limit_reached_type":null}}}"#
    }

    static func session(_ home: URL, _ lines: [String], day: String = "2026/12/21", name: String = "rollout-a.jsonl") throws {
        let dir = home.appendingPathComponent(".codex/sessions/\(day)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    static func used(_ home: URL, shell: String) throws -> String {
        let script = EngineQuotaScript.codexUsed + "\ncodex_used\n"
        let command = "\(shell) -c \(ShellQuoting.singleQuoted(script))"
        return try LocalShell.run(command, home: home).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test("La ventana más llena que aún no se reinició", arguments: LocalVaultTransport.shells)
    func laVentanaMasLlena(shell: String) throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        #expect(try Self.used(home, shell: shell) == "", "sin sesiones no se sabe")
        try Self.session(home, [
            Self.event(primary: (60, Self.now + 600)),
            Self.event(primary: (17.5, Self.now + 3600), secondary: (40.9, Self.now + 7200)),
            #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":null}}"#,
        ])
        #expect(try Self.used(home, shell: shell) == "40", "la última anotada, y su ventana más llena")

        try Self.session(home, [Self.event(primary: (17, Self.now + 3600), secondary: (95, Self.now - 60))],
                         day: "2026/12/22", name: "rollout-b.jsonl")
        #expect(try Self.used(home, shell: shell) == "17", "una ventana ya reiniciada no cuenta")

        try Self.session(home, [Self.event(primary: (99, Self.now - 60))], day: "2026/12/23", name: "rollout-c.jsonl")
        #expect(try Self.used(home, shell: shell) == "0")
    }

    @Test("Motores la enseña junto a la sesión", arguments: LocalVaultTransport.shells)
    func enMotores(shell: String) throws {
        let home = try EngineInventoryTests.home()
        defer { LocalShell.remove(home) }
        try Self.session(home, [Self.event(primary: (17, Self.now + 3600))])
        let command = EngineInventoryTests.environment(home)
            + EngineInventory.command.replacingOccurrences(of: "sh -c ", with: "\(shell) -c ")
        let engines = try #require(EngineInventory.parse(try LocalShell.run(command, home: home).stdout))
        let codex = try #require(engines[.codex])
        #expect(codex.quota == 17)
        #expect(EngineCLISummary(cli: .codex, status: codex, test: nil).session == "clave de API · 17 % de cuota")
    }
}

/// El despachador real eligiendo motor (encargos en agente con scripts de mentira: cada uno
/// apunta en `$HOME/launched` qué motor lo lanzó).
@Suite("Reparto automático (despachador)", .serialized)
struct EngineAutoDispatchTests {

    typealias Box = ClaudeBudgetDispatcherTests.Box

    static let now = Int(Date().timeIntervalSince1970)

    /// Encola con `engines` (automático): `launch.sh` de Claude y `codex.launch.sh` de Codex.
    static func enqueue(_ box: Box, _ id: String, project: String = "proyecto",
                        engines: [AgentEngine] = [.claude, .codex], shell: String = "sh") throws {
        var request = ClaudeTaskRequest(prompt: "Encargo \(id)", session: "proj", window: 0)
        request.target = .agent(id: "11111111-2222-4333-8444-55555555555\(id.count)", worktree: box.home.path, branch: "argos/encargo-\(id)")
        request.engine = engines[0]
        request.engines = engines.count > 1 ? engines : []
        let incoming = box.tasks.appendingPathComponent("incoming")
        try "Encargo \(id)".write(to: incoming.appendingPathComponent("\(id).prompt"), atomically: true, encoding: .utf8)
        try request.metaText(directory: box.home.path).write(to: incoming.appendingPathComponent("\(id).meta"), atomically: true, encoding: .utf8)
        for (index, engine) in engines.enumerated() {
            let prefix = index == 0 ? id : "\(id).\(engine.rawValue)"
            try "read -r token; echo \(engine.rawValue) \(id) >> \"$HOME/launched\"\n"
                .write(to: incoming.appendingPathComponent("\(prefix).launch.sh"), atomically: true, encoding: .utf8)
            try "true\n".write(to: incoming.appendingPathComponent("\(prefix).send.sh"), atomically: true, encoding: .utf8)
        }
        try box.sh("\(shell) \"$HOME/.config/argos/tasks/dispatch.sh\" enqueue \(project) \(id)")
    }

    static func launched(_ box: Box) -> [String] {
        let text = (try? String(contentsOf: box.home.appendingPathComponent("launched"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    static func codex(_ box: Box, used: Double?, loggedIn: Bool = true) throws {
        if let used { try CodexQuotaTests.session(box.home, [CodexQuotaTests.event(primary: (used, now + 3600))]) }
        if loggedIn {
            try FileManager.default.createDirectory(at: box.home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
            try box.write("{}\n", ".codex/auth.json")
        }
    }

    static func task(_ box: Box, _ project: String = "proyecto") throws -> ClaudeTask {
        try #require(try box.list().first { $0.projectKey == project })
    }

    @Test("Va al motor con menos cuota gastada y lo deja anotado", arguments: LocalVaultTransport.shells)
    func menosCuota(shell: String) throws {
        let box = try Box()
        defer { box.close() }
        try box.limits(used: 30, resetsAt: Self.now + 3600)
        try Self.codex(box, used: 17)
        try Self.enqueue(box, "aaa", shell: shell)
        #expect(Self.launched(box) == ["codex aaa"])
        let task = try Self.task(box)
        #expect(task.state == .running && task.engine == .codex && task.automaticEngine)
        let folder = box.tasks.appendingPathComponent("proyecto/\(task.folder)")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("claude.launch.sh").path),
                "el de Claude queda para un reintento")
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("codex.launch.sh").path))
        let incoming = try FileManager.default.contentsOfDirectory(atPath: box.tasks.appendingPathComponent("incoming").path)
        #expect(incoming.isEmpty, "el despachador se llevó todos los scripts")
    }

    @Test("Con menos uso, Claude", arguments: LocalVaultTransport.shells)
    func claudeConMenosUso(shell: String) throws {
        let box = try Box()
        defer { box.close() }
        try box.limits(used: 10, resetsAt: Self.now + 3600)
        try Self.codex(box, used: 17)
        try Self.enqueue(box, "aaa", shell: shell)
        #expect(Self.launched(box) == ["claude aaa"])
        let task = try Self.task(box)
        #expect(task.engine == .claude && task.automaticEngine && task.engineLabel == "Claude Code (automático)")
    }

    @Test func aIgualUsoElDeMenosEncargosYLuegoClaude() throws {
        let box = try Box()
        defer { box.close() }
        try Self.codex(box, used: nil)
        try Self.enqueue(box, "aaa", project: "uno")
        #expect(Self.launched(box) == ["claude aaa"], "empate total: Claude")
        try Self.enqueue(box, "bbbb", project: "dos")
        #expect(Self.launched(box) == ["claude aaa", "codex bbbb"], "Claude ya tiene uno en curso")
    }

    @Test func sinSesionDeCodexNoLoElige() throws {
        let box = try Box()
        defer { box.close() }
        try box.limits(used: 50, resetsAt: Self.now + 3600)
        try Self.codex(box, used: 5, loggedIn: false)
        try Self.enqueue(box, "aaa")
        #expect(Self.launched(box) == ["claude aaa"])
    }

    @Test func cadaMotorConSuFreno() throws {
        let box = try Box()
        defer { box.close() }
        try box.limits(used: 40, resetsAt: Self.now + 3600)
        try Self.codex(box, used: 20)
        try box.write("15\n", ClaudeLimitBrake.relativePath(for: .codex))
        try Self.enqueue(box, "aaa", project: "uno")
        #expect(Self.launched(box) == ["claude aaa"], "Codex pasa de su freno")

        try box.write("35\n", ClaudeLimitBrake.relativePath)
        try box.write("off\n", ClaudeLimitBrake.relativePath(for: .codex))
        try Self.enqueue(box, "bbbb", project: "dos")
        #expect(Self.launched(box) == ["claude aaa", "codex bbbb"], "ahora el frenado es Claude")
    }

    @Test("Sin ningún motor libre espera, y arranca con el primero que se libera", arguments: LocalVaultTransport.shells)
    func ningunoLibre(shell: String) throws {
        let box = try Box()
        defer { box.close() }
        try box.limits(used: 95, resetsAt: Self.now + 3600)
        try Self.codex(box, used: 10)
        try Self.enqueue(box, "aaa", project: "uno", engines: [.codex], shell: shell)
        try Self.enqueue(box, "bbbb", project: "dos", shell: shell)
        let waiting = try Self.task(box, "dos")
        #expect(waiting.state == .pending && waiting.reason == .engines, "Claude frenado y Codex ocupado")
        #expect(waiting.engineLabel == "Motor automático")

        try "done\n".write(to: box.tasks.appendingPathComponent("uno/000001-aaa/state"), atomically: true, encoding: .utf8)
        try box.sh("\(shell) \"$HOME/.config/argos/tasks/dispatch.sh\" tick")
        #expect(Self.launched(box) == ["codex aaa", "codex bbbb"])
    }

    @Test("Un encargo de Codex a mano espera a que baje su uso", arguments: LocalVaultTransport.shells)
    func codexAManoConSuFreno(shell: String) throws {
        let box = try Box()
        defer { box.close() }
        try Self.codex(box, used: 92)
        try Self.enqueue(box, "aaa", engines: [.codex], shell: shell)
        let waiting = try Self.task(box)
        #expect(waiting.state == .pending && waiting.reason == .limitCodex)

        _ = try LocalShell.run(ClaudeLimitBrake.writeCommand(.percent(95), engine: .codex), home: box.home)
        try box.sh("\(shell) \"$HOME/.config/argos/tasks/dispatch.sh\" tick")
        #expect(try Self.task(box).state == .running)
    }

    @Test func elFrenoPorDefectoEsEl90() throws {
        let box = try Box()
        defer { box.close() }
        try box.limits(used: 87, resetsAt: Self.now + 3600)
        try box.enqueue("aaa")
        #expect(try Self.task(box).state == .running, "al 87 % ya no frena (antes, al 85 %)")
    }

    @Test func unDespachadorAnteriorLanzaClaude() throws {
        let box = try Box()
        defer { box.close() }
        // Nadie libre: el encargo espera sin que se elija motor.
        try box.limits(used: 95, resetsAt: Self.now + 3600)
        try Self.codex(box, used: 95)
        try Self.enqueue(box, "aaa")
        let task = try Self.task(box)
        #expect(task.state == .pending && task.reason == .engines && task.engine == .claude)
        // Uno anterior lanza `launch.sh` tal cual, sin elegir: es el de Claude.
        let folder = box.tasks.appendingPathComponent("proyecto/\(task.folder)")
        let launch = try String(contentsOf: folder.appendingPathComponent("launch.sh"), encoding: .utf8)
        #expect(launch.contains("echo claude aaa"))
        let codex = try String(contentsOf: folder.appendingPathComponent("codex.launch.sh"), encoding: .utf8)
        #expect(codex.contains("echo codex aaa"))
    }
}
