//
//  OpenCodeMuseAgentTests.swift
//  ArgosTests
//
//  Motores (paso 4): los agentes persistentes de OpenCode y Muse Code (`OpenCodeAgentScript`,
//  `MuseAgentScript`) ejecutados DE VERDAD con un CLI simulado, en sh y en dash; la traducción
//  de sus eventos (`OpenCodeEvents`, `MuseEvents`) con líneas reales; y el despachador real
//  repartiendo encargos entre ellos. Los simulados imitan el JSONL de `opencode run --format
//  json` 2.6 y de `muse exec --json` 1.5 (dev-pro, 2026-12-21); lo que no reproducen (el modelo,
//  las cuentas, el aislamiento de Muse) queda sin probar aquí.
//

import Foundation
import Testing
@testable import Argos

@Suite("Motores: eventos de OpenCode y Muse")
struct OpenCodeMuseEventsTests {

    private func events(_ lines: [String]) -> AgentConversationState {
        var state = AgentConversationState()
        for line in lines {
            if let event = AgentProtocol.decode(line: line) {
                AgentReducer.apply(event, to: &state, echoesUserMessages: true)
            }
        }
        return state
    }

    /// Líneas reales de `opencode run --format json` 2.6 con el tipo que les pone el script.
    @Test func unTurnoDeOpenCodeSePintaComoElDeClaude() {
        let state = events([
            AgentProtocol.encodeUserMessage(text: "crea d.txt", engine: .opencode),
            #"{"type":"opencode.step_start","timestamp":1797908288805,"sessionID":"ses_d644c0737","part":{"id":"prt_1","type":"step-start"}}"#,
            #"{"type":"opencode.tool_use","timestamp":1,"sessionID":"ses_d644c0737","part":{"id":"prt_2","callID":"call_1","tool":"shell","state":{"status":"completed","input":{"command":"ls -la","workdir":"/w"},"output":"total 0","title":"shell","metadata":{"metadata":{"status":"completed","truncated":false,"exit":0}}}}}"#,
            #"{"type":"opencode.tool_use","timestamp":2,"sessionID":"ses_d644c0737","part":{"id":"prt_3","callID":"call_2","tool":"write","state":{"status":"completed","input":{"path":"/w/d.txt","content":"cuatro"},"output":"Created file successfully: d.txt","title":"write","metadata":{"metadata":{"truncated":false}}}}}"#,
            #"{"type":"opencode.tool_use","timestamp":3,"sessionID":"ses_d644c0737","part":{"id":"prt_4","callID":"call_3","tool":"shell","state":{"status":"completed","input":{"command":"false"},"output":"","metadata":{"metadata":{"exit":1}}}}}"#,
            #"{"type":"opencode.text","timestamp":4,"sessionID":"ses_d644c0737","part":{"id":"prt_5","type":"text","text":"Listo: creé d.txt.","time":{"start":1,"end":2}}}"#,
            #"{"type":"opencode.step_finish","timestamp":5,"sessionID":"ses_d644c0737","part":{"reason":"stop","tokens":{"input":1},"cost":0}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"Listo: creé d.txt.","session_id":"x","argos_engine":"opencode"}"#,
        ])
        #expect(state.status == .idle)
        let items = state.items.map(\.kind)
        #expect(items.contains(.userText("crea d.txt")))
        #expect(items.contains(.toolUse(name: "Bash", input: .object(["command": .string("ls -la")]))))
        #expect(items.contains(.toolResult(text: "total 0", isError: false)))
        #expect(items.contains(.toolUse(name: "Write", input: .object(["file_path": .string("/w/d.txt"), "content": .string("cuatro")]))))
        #expect(items.contains(.toolResult(text: "", isError: true)), "un código de salida distinto de 0 es un fallo")
        #expect(items.contains(.assistantText("Listo: creé d.txt.")))
    }

    @Test func lasHerramientasDeOpenCodeSeLlamanComoLasDeClaude() {
        let edit = OpenCodeEvents.claudeTool("edit", input: ["path": .string("/a"), "oldString": .string("x"), "newString": .string("y")])
        #expect(edit.name == "Edit" && edit.input == ["file_path": .string("/a"), "old_string": .string("x"), "new_string": .string("y")])
        #expect(OpenCodeEvents.claudeTool("read", input: ["path": .string("/a")]).name == "Read")
        #expect(OpenCodeEvents.claudeTool("glob", input: ["pattern": .string("**/*")]).input == ["pattern": .string("**/*")])
        let other = OpenCodeEvents.claudeTool("lsp", input: ["x": .int(1)])
        #expect(other.name == "lsp" && other.input == ["x": .int(1)])
        // Un error y lo que no se pinta se ignoran: el `result` del script dice cómo acabó.
        #expect(AgentProtocol.decode(line: #"{"type":"opencode.error","sessionID":"ses_1","error":{"type":"provider.no-route","message":"Model unavailable"}}"#)
            == .ignored(type: "opencode.error", subtype: nil))
        #expect(AgentProtocol.decode(line: #"{"type":"opencode.text","part":{"text":""}}"#) == .ignored(type: "opencode.text", subtype: nil))
    }

    /// Registros reales de `muse exec --json` 1.5 con el tipo que les pone el script.
    @Test func unTurnoDeMuseSePintaComoElDeClaude() {
        let state = events([
            AgentProtocol.encodeUserMessage(text: "cuenta los archivos", engine: .muse),
            #"{"type":"muse","schema_version":1,"id":"01a29bae","stream":{"kind":"session","id":"f7c9ac0f"},"sequence":23,"record_type":"event","payload_type":"tool.result","payload_schema_version":1,"payload":{"kind":"tool_result","command_id":"01a29bae-17","call_id":"call_01a29bae2334","text":"{\n  \"chunk_id\": \"exec-1-1\",\n  \"command\": \"ls | wc -l\",\n  \"exit_code\": 0,\n  \"output\": \"5\\n\",\n  \"truncated\": false\n}","correlation_facts":{"tool_name":"bash","outcome":"success"}}}"#,
            #"{"type":"muse","schema_version":1,"payload_type":"tool.result","payload":{"kind":"tool_result","call_id":"call_2","text":"wrote 4 bytes to /w/c.txt","correlation_facts":{"tool_name":"write_file","outcome":"success"}}}"#,
            #"{"type":"muse","schema_version":1,"payload_type":"tool.result","payload":{"kind":"tool_result","call_id":"call_3","text":"tool failed: environment failure: bubblewrap setup failed","correlation_facts":{"tool_name":"bash","outcome":"failure"}}}"#,
            #"{"type":"muse","schema_version":1,"payload_type":"run.terminal.completed","payload":{"kind":"run_terminal","terminal":"completed","text":"5","reason":null}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"5","session_id":"x","argos_engine":"muse"}"#,
        ])
        #expect(state.status == .idle)
        let items = state.items.map(\.kind)
        #expect(items.contains(.userText("cuenta los archivos")))
        #expect(items.contains(.toolUse(name: "Bash", input: .object(["command": .string("ls | wc -l")]))))
        #expect(items.contains(.toolResult(text: "5\n", isError: false)), "de un bash, su salida")
        #expect(items.contains(.toolUse(name: "Write", input: .object([:]))))
        #expect(items.contains(.toolResult(text: "wrote 4 bytes to /w/c.txt", isError: false)))
        #expect(items.contains(.toolResult(text: "tool failed: environment failure: bubblewrap setup failed", isError: true)))
        #expect(items.contains(.assistantText("5")))
        #expect(AgentProtocol.decode(line: #"{"type":"muse","payload_type":"run.terminal.failed","payload":{"text":"","reason":"x"}}"#)
            == .ignored(type: "muse", subtype: "run.terminal.failed"))
    }

    @Test func elMensajeLlevaElTextoEnBase64() throws {
        for engine in [AgentEngine.opencode, .muse] {
            let line = AgentProtocol.encodeUserMessage(text: "hola \"mundo\"\ncon ñ", engine: engine)
            let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let b64 = try #require(object["argos_b64"] as? String)
            #expect(String(decoding: try #require(Data(base64Encoded: b64)), as: UTF8.self) == "hola \"mundo\"\ncon ñ")
        }
    }

    @Test func losPermisosNuncaDanMasDeLoPedido() {
        #expect(OpenCodeAgentScript.Permissions(.bypassPermissions) == .bypass)
        #expect(OpenCodeAgentScript.Permissions(.acceptEdits) == .read, "OpenCode no tiene aislamiento: solo lee")
        #expect(OpenCodeAgentScript.Permissions(.default) == .read)
        #expect(OpenCodeAgentScript.Permissions(.plan) == .read)
        #expect(MuseAgentScript.Permissions(.bypassPermissions) == .bypass)
        #expect(MuseAgentScript.Permissions(.acceptEdits) == .write)
        #expect(MuseAgentScript.Permissions(.default) == .read)
        #expect(MuseAgentScript.Permissions(.plan) == .read)
    }

    @Test func losMotoresGuardadosYSuCuota() {
        #expect(AgentEngine(storedValue: "opencode") == .opencode)
        #expect(AgentEngine(storedValue: "muse") == .muse)
        #expect(AgentEngine.allCases.filter(\.measuresQuota) == [.claude, .codex, .muse])
        #expect(AgentEngine.opencode.cli == .opencode && AgentEngine.claude.cli == nil)
        #expect(AgentEngine.muse.missingError == .museMissing)
    }

    @Test func unEncargoDeOpenCodeOMuseUsaSuScript() throws {
        let agent = "6a55640d-ac70-41ab-8426-6eb72d4fb5eb"
        for (engine, runner) in [(AgentEngine.opencode, OpenCodeAgentScript.runnerRelativePath),
                                 (.muse, MuseAgentScript.runnerRelativePath)] {
            var request = ClaudeTaskRequest(prompt: "hazlo", session: "s", window: 0)
            request.target = .agent(id: agent, worktree: "/r-encargo-x", branch: "argos/encargo-x")
            request.engine = engine
            request.modelChoice = ClaudeTaskModelChoice(modelText: "opus", effortText: "high")
            #expect(request.metaText(directory: "/r").contains("\nengine=\(engine.rawValue)\n"))
            let scripts = try ClaudeTaskAgentScripts.make(
                request: request, agentID: agent, worktree: "/r-encargo-x", branch: "argos/encargo-x",
                projectPath: "/r", enginePath: "/usr/bin/\(engine.rawValue)"
            )
            #expect(scripts.launch.contains(runner))
            #expect(!scripts.launch.contains("--session-id") && !scripts.launch.contains("opus"), "el modelo de Claude no viaja")
            let line = AgentProtocol.encodeUserMessage(text: "hazlo", engine: engine)
            #expect(line.contains("argos_b64") && scripts.send == PersistentAgentScript.send(id: agent, line: line) + "\n")
        }
        let parsed = ClaudeTask.parse(listOutput: "@@task proj/000001-abc\nmeta engine=muse\nmeta target=agent\nstate running\n")
        #expect(parsed.first?.engine == .muse)
        #expect(ClaudeTaskReason(rawValue: "limit-muse") == .limitMuse)
    }
}

@Suite("Motores: agentes de OpenCode y Muse ejecutados con sh y dash", .serialized)
struct OpenCodeMuseAgentShellTests {

    static let shells = ["/bin/sh", "/bin/dash"]
    private let id = "0B5A7C1E-2F3D-4E5F-8A9B-0C1D2E3F4A5B"

    private func makeHome(shell: String) throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("argos-engines-\(UUID())")
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("sh").path, withDestinationPath: shell)
        // Despachador de mentira: anota cada aviso con lo que le llega por stdin.
        let tasks = home.appendingPathComponent(".config/argos/tasks")
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        try "printf '%s %s\\n' \"$1\" \"$(cat)\" >> \"$HOME/dispatch.log\"\n"
            .write(to: tasks.appendingPathComponent("dispatch.sh"), atomically: true, encoding: .utf8)
        return home
    }

    private func fake(_ home: URL, _ name: String, _ script: String) throws -> String {
        let fake = home.appendingPathComponent("bin/\(name)")
        try ("#!/bin/sh\n" + script + "\n").write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        return fake.path
    }

    /// `opencode` falso: anota argumentos, carpeta y prompt (por stdin); con «FALLA» imita un
    /// modelo que no existe; si no, un turno con un comando y un texto que repite el prompt.
    private func fakeOpenCode(_ home: URL) throws -> String {
        try fake(home, "opencode", #"""
        printf '%s\n' "$*" >> "$HOME/opencode-args.log"
        pwd >> "$HOME/opencode-cwd.log"
        prompt=$(cat)
        case "$prompt" in *FALLA*)
          printf '%s\n' '{"type":"error","timestamp":1,"sessionID":"ses_abc123","error":{"type":"provider.no-route","message":"Model unavailable: \"x\""}}'
          exit 1 ;;
        esac
        printf '%s\n' '{"type":"step_start","timestamp":1,"sessionID":"ses_abc123","part":{"type":"step-start"}}'
        printf '%s\n' '{"type":"tool_use","timestamp":2,"sessionID":"ses_abc123","part":{"callID":"call_1","tool":"shell","state":{"status":"completed","input":{"command":"ls"},"output":"a\nb","metadata":{"metadata":{"exit":0}}}}}'
        printf '{"type":"text","timestamp":3,"sessionID":"ses_abc123","part":{"type":"text","text":"eco: %s\\n\\"comillas\\" y \\\\ barra"}}\n' "$prompt"
        printf '%s\n' '{"type":"step_finish","timestamp":4,"sessionID":"ses_abc123","part":{"reason":"stop"}}'
        """#)
    }

    /// `muse` falso: anota argumentos y carpeta; lee el prompt de `--prompt-file`; con «FALLA»
    /// imita un modelo que no existe; si no, registros internos, un comando, la cuota y la
    /// respuesta que repite el prompt.
    private func fakeMuse(_ home: URL, resetsAt: Int) throws -> String {
        try fake(home, "muse", #"""
        printf '%s\n' "$*" >> "$HOME/muse-args.log"
        pwd >> "$HOME/muse-cwd.log"
        [ -t 0 ] || [ "$(cat)" = "" ] || echo stdin >> "$HOME/muse-stdin.log"
        f=; while [ $# -gt 0 ]; do [ "$1" = --prompt-file ] && f=$2; shift; done
        prompt=$(cat "$f")
        case "$prompt" in *FALLA*)
          printf '%s\n' '{"schema_version":1,"payload_type":"task.lifecycle.failed","payload":{"event":{"reason":"interno"}}}'
          printf '%s\n' '{"schema_version":1,"payload_type":"run.terminal.failed","payload":{"kind":"run_terminal","terminal":"failed","text":"","reason":"model `nope` does not exist"}}'
          exit 1 ;;
        esac
        printf '%s\n' '{"schema_version":1,"payload_type":"runtime.command.accepted","payload":{"kind":"command_accepted"}}'
        printf '%s\n' '{"schema_version":1,"payload_type":"tool.result","payload":{"kind":"tool_result","call_id":"call_1","text":"{\n  \"command\": \"ls\",\n  \"exit_code\": 0,\n  \"output\": \"a\\nb\\n\"\n}","correlation_facts":{"tool_name":"bash","outcome":"success"}}}'
        printf '%s\n' '{"schema_version":1,"payload_type":"run.usage","payload":{"kind":"run_usage","allowance":{"tier":null,"window":{"used_percent":12,"resets_at_ms":\#(resetsAt)000},"weekly":{"used_percent":3,"resets_at_ms":\#(resetsAt)000}}}}'
        printf '{"schema_version":1,"payload_type":"run.terminal.completed","payload":{"kind":"run_terminal","terminal":"completed","text":"eco: %s\\n\\"comillas\\" y \\\\ barra","reason":null}}\n' "$prompt"
        """#)
    }

    @discardableResult
    private func sh(_ command: String, home: URL, shell: String, stdin: Data? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", command]
        process.environment = ["HOME": home.path, "PATH": "\(home.path)/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        let input = Pipe()
        process.standardInput = input
        try process.run()
        if let stdin { input.fileHandleForWriting.write(stdin) }
        try input.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func read(_ home: URL, _ relative: String) -> String {
        (try? String(contentsOf: home.appendingPathComponent(relative), encoding: .utf8)) ?? ""
    }

    private var log: String { ".config/argos/agents/\(id)/out.ndjson" }

    private func results(_ home: URL) -> [AgentResult] {
        read(home, log).split(separator: "\n").compactMap {
            if case .result(let result)? = AgentProtocol.decode(line: String($0)) { return result }
            return nil
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    private func meta(_ home: URL, engine: AgentEngine, mode: ClaudeAgentCommand.PermissionMode?) -> PersistentAgentMeta {
        PersistentAgentMeta(workingDirectory: home.path, title: "t", createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                            permissionMode: mode?.rawValue, engine: engine.storedValue)
    }

    private func send(_ text: String, engine: AgentEngine, home: URL, shell: String) throws {
        _ = try sh(PersistentAgentScript.send(id: id, line: AgentProtocol.encodeUserMessage(text: text, engine: engine)),
                   home: home, shell: shell)
    }

    private func stop(_ home: URL, shell: String) {
        _ = try? sh(PersistentAgentScript.stop(id: id, delete: true), home: home, shell: shell)
        try? FileManager.default.removeItem(at: home)
    }

    @Test(arguments: shells) func openCodeConversaEnLaMismaSesionYAvisaAlDespachador(shell: String) async throws {
        let home = try makeHome(shell: shell)
        defer { stop(home, shell: shell) }
        let path = try fakeOpenCode(home)
        let launch = try OpenCodeAgentScript.launch(id: id, meta: meta(home, engine: .opencode, mode: .bypassPermissions),
                                                    path: path, hibernation: .init(idleHours: 0))
        let pid = try sh(launch, home: home, shell: shell, stdin: Data("\n".utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(Int(pid) != nil, "el lanzador imprime el PID: \(pid)")
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(OpenCodeAgentScript.runnerRelativePath).path))

        try send("hola", engine: .opencode, home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 1 })
        let done = try #require(results(home).first)
        #expect(!done.isError && done.subtype == "success")
        #expect(done.text == "eco: hola\n\"comillas\" y \\ barra")
        #expect(read(home, log).contains(#"{"type":"opencode.tool_use""#), "los eventos llevan su prefijo")
        #expect(!read(home, log).contains(#"{"type":"tool_use""#))
        #expect(try await waitUntil { read(home, "dispatch.log").contains("stop {\"session_id\":\"\(id)\",\"error\":\"\"}") })

        try send("sigue", engine: .opencode, home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 2 })
        let calls = read(home, "opencode-args.log").split(separator: "\n").map(String.init)
        #expect(calls == ["run --format json --auto -m \(OpenCodeAgentScript.defaultModel)",
                          "run --format json --auto -m \(OpenCodeAgentScript.defaultModel) --session ses_abc123"],
                "el segundo turno sigue la misma sesión")
        #expect(read(home, "opencode-cwd.log").split(separator: "\n").allSatisfy { $0 == home.path }, "trabaja en su carpeta")
    }

    @Test(arguments: shells) func openCodeSinTodosLosPermisosSoloLeeYUnFalloSeDice(shell: String) async throws {
        let home = try makeHome(shell: shell)
        defer { stop(home, shell: shell) }
        let path = try fakeOpenCode(home)
        _ = try sh(try OpenCodeAgentScript.launch(id: id, meta: meta(home, engine: .opencode, mode: .acceptEdits), path: path,
                                                  hibernation: .init(idleHours: 0)),
                   home: home, shell: shell, stdin: Data("\n".utf8))
        try send("FALLA", engine: .opencode, home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 1 })
        let failed = try #require(results(home).first)
        #expect(failed.isError && failed.text == "Model unavailable: \"x\"")
        #expect(try await waitUntil { read(home, "dispatch.log").hasPrefix("failure ") && read(home, "dispatch.log").contains("Model unavailable") })
        #expect(read(home, "opencode-args.log").hasPrefix("run --format json --agent plan -m "))

        // Una app sin motores le escribe la línea de siempre: se le dice, sin lanzar OpenCode.
        _ = try sh(PersistentAgentScript.send(id: id, line: AgentProtocol.encodeUserMessage(text: "hola")), home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 2 })
        #expect(results(home).last?.text == EngineAgentRunner.outdatedClientMessage(.opencode))
        #expect(read(home, "opencode-args.log").split(separator: "\n").count == 1)
    }

    @Test(arguments: shells) func museConversaEnLaSesionDelAgenteYApuntaSuCuota(shell: String) async throws {
        let home = try makeHome(shell: shell)
        defer { stop(home, shell: shell) }
        let resetsAt = Int(Date().timeIntervalSince1970) + 3600
        let path = try fakeMuse(home, resetsAt: resetsAt)
        let launch = try MuseAgentScript.launch(id: id, meta: meta(home, engine: .muse, mode: .bypassPermissions), path: path,
                                                hibernation: .init(idleHours: 0))
        _ = try sh(launch, home: home, shell: shell, stdin: Data("\n".utf8))

        try send("hola", engine: .muse, home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 1 })
        let done = try #require(results(home).first)
        #expect(!done.isError && done.text == "eco: hola\n\"comillas\" y \\ barra")
        let lines = read(home, log).split(separator: "\n").map(String.init)
        #expect(lines.filter { $0.hasPrefix(#"{"type":"muse","#) }.count == 2, "solo el resultado del comando y el final")
        #expect(!read(home, log).contains("runtime.command.accepted") && !read(home, log).contains("run.usage"))
        #expect(try await waitUntil { read(home, "dispatch.log").contains("stop {\"session_id\":\"\(id)\",\"error\":\"\"}") })
        #expect(read(home, MuseAgentScript.usageRelativePath).contains(#""used_percent":12"#))
        let used = try sh(EngineQuotaScript.museUsed + "\nmuse_used\n", home: home, shell: shell)
        #expect(used.trimmingCharacters(in: .whitespacesAndNewlines) == "12")

        try send("sigue", engine: .muse, home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 2 })
        let calls = read(home, "muse-args.log").split(separator: "\n").map(String.init)
        let prompt = "\(home.path)/.config/argos/agents/\(id)/muse.prompt"
        let expected = "exec --json --yolo --session-id \(id.lowercased()) --prompt-file \(prompt)"
        #expect(calls == [expected, expected], "los dos turnos en la sesión del agente")
        #expect(read(home, "muse-cwd.log").split(separator: "\n").allSatisfy { $0 == home.path })
        #expect(read(home, "muse-stdin.log").isEmpty, "el encargo no va por stdin ni en la línea de comandos")
    }

    @Test(arguments: shells) func museConAceptarEdicionesUsaSuAislamientoYUnFalloSeDice(shell: String) async throws {
        let home = try makeHome(shell: shell)
        defer { stop(home, shell: shell) }
        let path = try fakeMuse(home, resetsAt: 0)
        _ = try sh(try MuseAgentScript.launch(id: id, meta: meta(home, engine: .muse, mode: .acceptEdits), path: path,
                                              hibernation: .init(idleHours: 0)),
                   home: home, shell: shell, stdin: Data("\n".utf8))
        try send("FALLA", engine: .muse, home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 1 })
        let failed = try #require(results(home).first)
        #expect(failed.isError && failed.text == "model `nope` does not exist")
        #expect(try await waitUntil { read(home, "dispatch.log").hasPrefix("failure ") })
        #expect(read(home, "muse-args.log").hasPrefix("exec --json --trust-workspace --approval-mode never --session-id "))

        _ = try sh(PersistentAgentScript.send(id: id, line: AgentProtocol.encodeUserMessage(text: "hola")), home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 2 })
        #expect(results(home).last?.text == EngineAgentRunner.outdatedClientMessage(.muse))
    }

    @Test(arguments: shells) func laCuotaDeMuseQueYaSeReinicioNoCuenta(shell: String) throws {
        let home = try makeHome(shell: shell)
        defer { try? FileManager.default.removeItem(at: home) }
        let script = EngineQuotaScript.museUsed + "\nmuse_used\n"
        #expect(try sh(script, home: home, shell: shell).isEmpty, "sin ningún turno no se sabe")
        let now = Int(Date().timeIntervalSince1970)
        let file = home.appendingPathComponent(MuseAgentScript.usageRelativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"payload":{"allowance":{"window":{"used_percent":95,"resets_at_ms":\#(now - 60)000},"weekly":{"used_percent":40.7,"resets_at_ms":\#(now + 600)000}}}}"#
            .write(to: file, atomically: true, encoding: .utf8)
        #expect(try sh(script, home: home, shell: shell).trimmingCharacters(in: .whitespacesAndNewlines) == "40")
        try #"{"payload":{"allowance":{"window":{"used_percent":95,"resets_at_ms":\#(now - 60)000}}}}"#
            .write(to: file, atomically: true, encoding: .utf8)
        #expect(try sh(script, home: home, shell: shell).trimmingCharacters(in: .whitespacesAndNewlines) == "0")
    }
}

/// El despachador real repartiendo entre Claude, Muse y OpenCode (scripts de lanzamiento de
/// mentira: cada uno apunta en `$HOME/launched` qué motor lo lanzó).
@Suite("Motores: OpenCode y Muse en el despachador", .serialized)
struct OpenCodeMuseDispatchTests {

    typealias Box = ClaudeBudgetDispatcherTests.Box
    typealias Auto = EngineAutoDispatchTests

    static func muse(_ box: Box, used: Int?, loggedIn: Bool = true) throws {
        for dir in [".config/argos/engines", ".config/muse"] {
            try FileManager.default.createDirectory(at: box.home.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        if let used {
            let resets = (Auto.now + 3600) * 1000
            try box.write(#"{"payload":{"allowance":{"window":{"used_percent":\#(used),"resets_at_ms":\#(resets)}}}}"# + "\n",
                          MuseAgentScript.usageRelativePath)
        }
        if loggedIn { try box.write("{}\n", ".config/muse/auth.json") }
    }

    @Test("Va a Muse si lleva menos cuota gastada", arguments: LocalVaultTransport.shells)
    func museConMenosCuota(shell: String) throws {
        let box = try Box()
        defer { box.close() }
        try box.limits(used: 30, resetsAt: Auto.now + 3600)
        try Self.muse(box, used: 5)
        try Auto.enqueue(box, "aaa", engines: [.claude, .muse], shell: shell)
        #expect(Auto.launched(box) == ["muse aaa"])
        let task = try Auto.task(box)
        #expect(task.engine == .muse && task.automaticEngine && task.engineLabel == "Muse Code (automático)")
    }

    @Test func sinSesionDeMuseNoLaElige() throws {
        let box = try Box()
        defer { box.close() }
        try box.limits(used: 30, resetsAt: Auto.now + 3600)
        try Self.muse(box, used: 5, loggedIn: false)
        try Auto.enqueue(box, "aaa", engines: [.claude, .muse])
        #expect(Auto.launched(box) == ["claude aaa"])
    }

    @Test func musePorEncimaDeSuFrenoEspera() throws {
        let box = try Box()
        defer { box.close() }
        try Self.muse(box, used: 95)
        try Auto.enqueue(box, "aaa", engines: [.muse])
        let task = try Auto.task(box)
        #expect(task.state == .pending && task.reason == .limitMuse && Auto.launched(box).isEmpty)
    }

    @Test("OpenCode solo va cuando los demás no pueden", arguments: LocalVaultTransport.shells)
    func openCodeDeReserva(shell: String) throws {
        let box = try Box()
        defer { box.close() }
        try box.limits(used: 60, resetsAt: Auto.now + 3600)
        try Auto.enqueue(box, "aaa", project: "uno", engines: [.claude, .opencode], shell: shell)
        #expect(Auto.launched(box) == ["claude aaa"], "aunque OpenCode no diga cuota, no gana a Claude")

        try box.limits(used: 95, resetsAt: Auto.now + 3600)
        try Auto.enqueue(box, "bbbb", project: "dos", engines: [.claude, .opencode], shell: shell)
        #expect(Auto.launched(box) == ["claude aaa", "opencode bbbb"], "Claude frenado: OpenCode")
        #expect(try Auto.task(box, "dos").engine == .opencode)
    }

    @Test func openCodeElegidoAManoVaSinMas() throws {
        let box = try Box()
        defer { box.close() }
        try box.limits(used: 10, resetsAt: Auto.now + 3600)
        try Auto.enqueue(box, "aaa", engines: [.opencode])
        #expect(Auto.launched(box) == ["opencode aaa"])
    }
}
