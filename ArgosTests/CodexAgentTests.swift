//
//  CodexAgentTests.swift
//  ArgosTests
//
//  Motores: el agente persistente de Codex (`CodexAgentScript`) ejecutado DE VERDAD con un
//  `codex` simulado, en sh y en dash, y la traducción de sus eventos (`CodexEvents`). El
//  simulado imita el JSONL de `codex exec --json` 0.178; lo que no reproduce (el modelo, el
//  sandbox, la sesión de ChatGPT) queda sin probar aquí.
//

import Foundation
import Testing
@testable import Argos

@Suite("Motores: eventos de Codex")
struct CodexEventsTests {

    private func events(_ lines: [String]) -> AgentConversationState {
        var state = AgentConversationState()
        for line in lines {
            if let event = AgentProtocol.decode(line: line) {
                AgentReducer.apply(event, to: &state, echoesUserMessages: true)
            }
        }
        return state
    }

    @Test func unTurnoSePintaComoElDeClaude() {
        let user = AgentProtocol.encodeUserMessage(text: "arregla el test", engine: .codex)
        let state = events([
            user,
            #"{"type":"thread.started","thread_id":"0199a213-81c0-7800-8aa1-bbab2a035a53"}"#,
            #"{"type":"turn.started"}"#,
            #"{"type":"item.completed","item":{"id":"item_0","type":"reasoning","text":"Miro el test"}}"#,
            #"{"type":"item.started","item":{"id":"item_1","type":"command_execution","command":"bash -lc 'swift test'","aggregated_output":"","exit_code":null,"status":"in_progress"}}"#,
            #"{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"bash -lc 'swift test'","aggregated_output":"1 failed","exit_code":1,"status":"failed"}}"#,
            #"{"type":"item.completed","item":{"id":"item_2","type":"file_change","changes":[{"path":"/r/a.swift","kind":"update"},{"path":"/r/b.swift","kind":"add"}],"status":"completed"}}"#,
            #"{"type":"item.completed","item":{"id":"item_3","type":"agent_message","text":"Listo."}}"#,
            #"{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":5,"reasoning_output_tokens":0}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"Listo.","session_id":"x","argos_engine":"codex"}"#,
        ])
        #expect(state.status == .idle)
        let items = state.items.map(\.kind)
        #expect(items.contains(.userText("arregla el test")))
        #expect(items.contains(.thinking("Miro el test")))
        #expect(items.contains(.toolUse(name: "Bash", input: .object(["command": .string("bash -lc 'swift test'")]))))
        #expect(items.contains(.toolResult(text: "1 failed", isError: true)))
        #expect(items.contains(.toolUse(name: "Edit", input: .object(["file_path": .string("/r/a.swift")]))))
        #expect(items.contains(.toolUse(name: "Write", input: .object(["file_path": .string("/r/b.swift")]))))
        #expect(items.contains(.assistantText("Listo.")))
    }

    /// Líneas reales de `codex exec --json` 0.178 (dev-pro, 2026-12-21).
    @Test func lineasRealesDeCodex() {
        // El envoltorio de cada comando: dentro llega el `command_execution` (no se duplica).
        #expect(AgentProtocol.decode(line: #"{"type":"item.started","item":{"id":"item_1","type":"tool_call","tool":"exec"}}"#)
            == .ignored(type: "item.started", subtype: "tool_call"))
        // Sin sandbox utilizable en el servidor el comando falla sin código de salida.
        let failed = #"{"type":"item.completed","item":{"id":"item_3","type":"command_execution","command":"/usr/bin/zsh -lc 'cat README.md'","aggregated_output":"","exit_code":null,"status":"failed"}}"#
        #expect(AgentProtocol.decode(line: failed) == .user([.toolResult(toolUseID: "item_3", text: "", isError: true)]))
        let ok = #"{"type":"item.completed","item":{"id":"item_3","type":"command_execution","command":"/usr/bin/zsh -lc 'cat README.md'","aggregated_output":"hola\n","exit_code":0,"status":"completed"}}"#
        #expect(AgentProtocol.decode(line: ok) == .user([.toolResult(toolUseID: "item_3", text: "hola\n", isError: false)]))
        let added = #"{"type":"item.completed","item":{"id":"item_4","type":"file_change","changes":[{"path":"/tmp/w/NOTAS.md","kind":"add"}],"status":"completed"}}"#
        #expect(AgentProtocol.decode(line: added) == .assistant([.toolUse(id: "item_4-0", name: "Write", input: .object(["file_path": .string("/tmp/w/NOTAS.md")]))]))
        let warning = #"{"type":"item.completed","item":{"id":"item_0","type":"error","message":"Under-development features enabled: chronicle.","severity":"warning"}}"#
        #expect(AgentProtocol.decode(line: warning) == .ignored(type: "item.completed", subtype: "error"))
    }

    @Test func loQueNoSeEntiendeSeIgnora() {
        #expect(AgentProtocol.decode(line: #"{"type":"item.completed","item":{"id":"e","type":"error","message":"aviso"}}"#)
            == .ignored(type: "item.completed", subtype: "error"))
        #expect(AgentProtocol.decode(line: #"{"type":"item.completed"}"#) == .ignored(type: "item.completed", subtype: nil))
        #expect(AgentProtocol.decode(line: #"{"type":"turn.failed","error":{"message":"x"}}"#) == .ignored(type: "turn.failed", subtype: nil))
    }

    @Test func elMensajeParaCodexLlevaElTextoEnBase64() throws {
        let text = "hola \"mundo\"\ncon ñ"
        #expect(AgentProtocol.encodeUserMessage(text: text, engine: .claude) == AgentProtocol.encodeUserMessage(text: text))
        let line = AgentProtocol.encodeUserMessage(text: text, engine: .codex)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let b64 = try #require(object["argos_b64"] as? String)
        #expect(String(decoding: try #require(Data(base64Encoded: b64)), as: UTF8.self) == text)
        // Sigue siendo un `user` de Claude: las apps anteriores lo pintan igual.
        #expect(AgentProtocol.decode(line: line) == .user([.text(text)]))
    }

    @Test func elSandboxNuncaDaMasDeLoPedido() {
        #expect(CodexAgentScript.Sandbox(.bypassPermissions) == .bypass)
        #expect(CodexAgentScript.Sandbox(.acceptEdits) == .write)
        #expect(CodexAgentScript.Sandbox(.default) == .read)
        #expect(CodexAgentScript.Sandbox(.plan) == .read)
    }

    @Test func elMotorGuardadoEsAditivo() throws {
        #expect(AgentEngine(storedValue: nil) == .claude)
        #expect(AgentEngine(storedValue: "") == .claude)
        #expect(AgentEngine(storedValue: "codex") == .codex)
        #expect(AgentEngine(storedValue: "grok") == nil)
        // Sin motor, el meta.json de siempre (las versiones anteriores lo leen igual).
        let meta = PersistentAgentMeta(workingDirectory: "/r", title: "t", createdAt: Date(timeIntervalSince1970: 0))
        let json = String(decoding: try JSONEncoder.projects.encode(meta), as: UTF8.self)
        #expect(!json.contains("engine"))
        #expect(meta.resolvedEngine == .claude)
    }

    @Test func unEncargoDeCodexLoDiceEnSuMetaYUsaSuScript() throws {
        var request = ClaudeTaskRequest(prompt: "hazlo", session: "s", window: 0)
        request.target = .agent(id: "6a55640d-ac70-41ab-8426-6eb72d4fb5eb", worktree: "/r-encargo-x", branch: "argos/encargo-x")
        #expect(!request.metaText(directory: "/r").contains("engine="))
        request.engine = .codex
        request.modelChoice = ClaudeTaskModelChoice(modelText: "opus", effortText: "high")
        #expect(request.metaText(directory: "/r").contains("\nengine=codex\n"))
        let scripts = try ClaudeTaskAgentScripts.make(
            request: request, agentID: "6a55640d-ac70-41ab-8426-6eb72d4fb5eb", worktree: "/r-encargo-x",
            branch: "argos/encargo-x", projectPath: "/r", enginePath: "/usr/bin/codex"
        )
        #expect(scripts.launch.contains(CodexAgentScript.runnerRelativePath))
        #expect(!scripts.launch.contains("--session-id"))
        let parsed = ClaudeTask.parse(listOutput: "@@task proj/000001-abc\nmeta engine=codex\nmeta target=agent\nstate running\n")
        #expect(parsed.first?.engine == .codex)
        #expect(ClaudeTask.parse(listOutput: "@@task proj/000001-abc\nmeta engine=grok\n").first?.engine == nil)
    }
}

@Suite("Motores: agente de Codex ejecutado con sh y dash", .serialized)
struct CodexAgentShellTests {

    static let shells = ["/bin/sh", "/bin/dash"]
    private let id = "0b5a7c1e-2f3d-4e5f-8a9b-0c1d2e3f4a5b"
    private let thread = "0199a213-81c0-7800-8aa1-bbab2a035a53"

    private func makeHome(shell: String) throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("argos-codex-\(UUID())")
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

    /// `codex` falso: anota sus argumentos; con «FALLA» en el prompt imita el corte por
    /// límite de uso; si no, un turno con un comando y un mensaje que repite el prompt.
    private func fakeCodex(_ home: URL) throws -> String {
        let fake = home.appendingPathComponent("bin/codex")
        let script = """
        #!/bin/sh
        printf '%s\\n' "$*" >> "$HOME/codex-args.log"
        out=; while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done
        prompt=$(cat)
        printf '%s\\n' '{"type":"thread.started","thread_id":"\(thread)"}' '{"type":"turn.started"}'
        case "$prompt" in *FALLA*)
          printf '%s\\n' '{"type":"error","message":"You have hit your usage limit."}' '{"type":"turn.failed","error":{"message":"You have hit your usage limit."}}'
          exit 1 ;;
        esac
        printf '%s\\n' '{"type":"item.started","item":{"id":"item_1","type":"command_execution","command":"ls","aggregated_output":"","exit_code":null,"status":"in_progress"}}'
        printf '%s\\n' '{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"ls","aggregated_output":"a\\\\nb","exit_code":0,"status":"completed"}}'
        printf '%s\\n' '{"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"eco"}}'
        printf '%s\\n' '{"type":"turn.completed","usage":{"input_tokens":1,"cached_input_tokens":0,"output_tokens":1,"reasoning_output_tokens":0}}'
        printf 'eco: %s\\n"comillas" y \\\\ barra' "$prompt" > "$out"
        """
        try (script + "\n").write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        return fake.path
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

    @Test(arguments: shells) func conversaUnTurnoTrasOtroYAvisaAlDespachador(shell: String) async throws {
        let home = try makeHome(shell: shell)
        defer { _ = try? sh(PersistentAgentScript.stop(id: id, delete: true), home: home, shell: shell); try? FileManager.default.removeItem(at: home) }
        let codex = try fakeCodex(home)
        let meta = PersistentAgentMeta(
            workingDirectory: home.path, title: "t", createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            permissionMode: ClaudeAgentCommand.PermissionMode.acceptEdits.rawValue, engine: "codex"
        )
        let launch = try CodexAgentScript.launch(id: id, meta: meta, codexPath: codex, hibernation: .init(idleHours: 0))
        let pid = try sh(launch, home: home, shell: shell, stdin: Data("\n".utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(Int(pid) != nil, "el lanzador imprime el PID: \(pid)")
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(CodexAgentScript.runnerRelativePath).path))

        let first = AgentProtocol.encodeUserMessage(text: "hola", engine: .codex)
        _ = try sh(PersistentAgentScript.send(id: id, line: first), home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 1 })
        let done = try #require(results(home).first)
        #expect(!done.isError && done.subtype == "success")
        #expect(done.text == "eco: hola\n\"comillas\" y \\ barra")
        #expect(read(home, log).hasPrefix(first + "\n"), "el mensaje queda en el log como un user de Claude")
        #expect(try await waitUntil { read(home, "dispatch.log").contains("stop {\"session_id\":\"\(id)\"") })

        _ = try sh(PersistentAgentScript.send(id: id, line: AgentProtocol.encodeUserMessage(text: "sigue", engine: .codex)),
                   home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 2 })
        let calls = read(home, "codex-args.log").split(separator: "\n").map(String.init)
        #expect(calls.count == 2)
        #expect(calls[0].hasPrefix("exec --sandbox workspace-write --json --skip-git-repo-check -o "))
        #expect(calls[1].hasPrefix("exec resume -c sandbox_mode=workspace-write --json --skip-git-repo-check -o "))
        #expect(calls[1].hasSuffix(" \(thread) -"), "el segundo turno sigue el mismo hilo")
    }

    @Test(arguments: shells) func unCortePorLimiteLoMarcaComoFallo(shell: String) async throws {
        let home = try makeHome(shell: shell)
        defer { _ = try? sh(PersistentAgentScript.stop(id: id, delete: true), home: home, shell: shell); try? FileManager.default.removeItem(at: home) }
        let codex = try fakeCodex(home)
        let meta = PersistentAgentMeta(workingDirectory: home.path, title: "t", createdAt: Date(timeIntervalSince1970: 0), engine: "codex")
        _ = try sh(try CodexAgentScript.launch(id: id, meta: meta, codexPath: codex, hibernation: .init(idleHours: 0)),
               home: home, shell: shell, stdin: Data("\n".utf8))
        _ = try sh(PersistentAgentScript.send(id: id, line: AgentProtocol.encodeUserMessage(text: "FALLA", engine: .codex)),
                   home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 1 })
        let failed = try #require(results(home).first)
        #expect(failed.isError && failed.text == "You have hit your usage limit.")
        #expect(try await waitUntil { read(home, "dispatch.log").hasPrefix("failure ") && read(home, "dispatch.log").contains("usage limit") })
        #expect(read(home, "codex-args.log").hasPrefix("exec --sandbox read-only "), "sin modo guardado, solo lectura")

        // Una app sin motores le escribe la línea de siempre: se le dice, sin lanzar Codex.
        _ = try sh(PersistentAgentScript.send(id: id, line: AgentProtocol.encodeUserMessage(text: "hola")), home: home, shell: shell)
        #expect(try await waitUntil { results(home).count == 2 })
        #expect(results(home).last?.text == CodexAgentScript.outdatedClientMessage)
        #expect(read(home, "codex-args.log").split(separator: "\n").count == 1)
    }
}

/// El despachador real con encargos de Codex (scripts de lanzamiento de mentira).
@Suite("Motores: Codex en el despachador", .serialized)
struct CodexDispatcherTests {

    @Test func elUsoDeClaudeNoFrenaACodex() throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        try box.limits(used: 99, resetsAt: Int(Date().timeIntervalSince1970) + 3600)
        try box.enqueue("aaa", engine: .codex)
        #expect(try box.list().first?.state == .running)
    }

    @Test func vaUnEncargoDeCodexALaVezEnElServidor() throws {
        let box = try ClaudeBudgetDispatcherTests.Box()
        defer { box.close() }
        try box.enqueue("aaa", project: "uno", engine: .codex)
        try box.enqueue("bbbb", project: "dos", engine: .codex)
        try box.enqueue("ccccc", project: "tres")
        let tasks = try box.list()
        #expect(tasks.first { $0.projectKey == "uno" }?.state == .running)
        let waiting = try #require(tasks.first { $0.projectKey == "dos" })
        #expect(waiting.state == .pending && waiting.reason == .engine)
        #expect(tasks.first { $0.projectKey == "tres" }?.state == .running, "Claude no espera a Codex")

        try "done\n".write(to: box.tasks.appendingPathComponent("uno/000001-aaa/state"), atomically: true, encoding: .utf8)
        try box.tick()
        #expect(try box.list().first { $0.projectKey == "dos" }?.state == .running)
    }
}
