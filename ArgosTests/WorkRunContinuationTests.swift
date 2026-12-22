//
//  WorkRunContinuationTests.swift
//  ArgosTests
//
//  «Responder al agente»: la respuesta del dueño a una tarea por revisar va al MISMO agente
//  (su conversación, su worktree y su rama), el lanzador de un encargo en agente se puede
//  ejecutar otra vez (reintento) sin rehacer el worktree ni repetir `--session-id`, y si el
//  agente ya no está se lanza uno nuevo que lee el resumen anterior.
//

import Foundation
import Testing
@testable import Argos

@Suite("Responder al agente")
struct WorkRunContinuationTests {

    private let mac = WorkEvent.Actor(kind: "device", id: "mac-test")
    private let node = WorkEvent.Actor(kind: "script", id: "argos-work")
    private let taskID = ULID(date: Date(timeIntervalSince1970: 1_765_900_000))
    private let runID = ULID(date: Date(timeIntervalSince1970: 1_765_900_100))
    private let projectID = UUID(uuidString: "7D6C1E52-4A0B-4F7E-9C1D-2B3A4C5D6E7F") ?? UUID()
    private let encargo = "a1b2c3d4e5f6"
    private let agentID = "0b7e4c1a-2d3f-4e5a-8b9c-0d1e2f3a4b5c"

    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_765_900_000 + seconds) }

    private var project: Project {
        Project(id: projectID, name: "web", path: "/srv/web", createdAt: Date(timeIntervalSince1970: 1_762_509_600))
    }

    /// Una tarea que un agente dejó por revisar con una pregunta.
    private func reviewEvents(summary: String = "**Hecho** el login.\n\n¿Subo también el registro?",
                              pushed: Bool = false) -> [WorkEvent] {
        let run: [String: JSONValue] = ["run": .string(runID.string), "node": .string("dev"), "encargo": .string(encargo)]
        return [
            WorkEvent(ts: at(0), task: taskID, kind: .taskCreated, by: mac, data: [
                "title": .string("Arreglar el login"), "state": .string("pending"), "assignee": .string("me"),
                "project": .object(["id": .string(projectID.uuidString), "node": .string("dev"), "name": .string("web")]),
            ]),
            WorkEvent(ts: at(1), task: taskID, kind: .runRequested, by: mac,
                      data: run.merging(["branch": .string("argos/encargo-\(encargo)"), "push": .bool(true)]) { _, new in new }),
            WorkEvent(ts: at(2), task: taskID, kind: .runStarted, by: node, data: run),
            WorkEvent(ts: at(3), task: taskID, kind: .runFinished, by: node, data: run.merging([
                "state": .string("done"), "summary": .string(summary), "verdict": .string("doubts"),
                "pushed": .bool(pushed), "changes": .bool(true),
            ]) { _, new in new }),
            WorkEvent(ts: at(4), task: taskID, kind: .taskUpdated, by: node, data: ["state": .string("review")]),
        ]
    }

    private func reviewTask() throws -> WorkTask {
        try #require(WorkFold.tasks(from: reviewEvents()).first)
    }

    private func encargos(state: String = "done", reason: String? = nil, agent: String? = nil,
                          target: String = "agent") -> [ClaudeTask] {
        let key = ClaudeUsageProjects.key(forPath: "/srv/web")
        var lines = [
            "@@task \(key)/000002-otro", "state done",
            "@@task \(key)/000003-\(encargo)", "state \(state)",
            "meta target=\(target)", "meta agent=\(agent ?? agentID)",
            "meta dir=/srv/web-encargo-\(encargo)", "meta branch=argos/encargo-\(encargo)",
            "meta review_push=1", "meta model=opus", "meta check=make test",
        ]
        if let reason { lines.insert("reason \(reason)", at: 4) }
        return ClaudeTask.parse(listOutput: lines.joined(separator: "\n"))
    }

    // MARK: - El encargo y su agente

    @Test("El id del agente sale del meta del encargo y solo si es un id válido")
    func agentIDFromMeta() {
        #expect(encargos().last?.agentID == agentID)
        #expect(encargos(agent: "../../etc").last?.agentID == nil)
    }

    @Test("Se responde a la última ejecución terminada; con otra en marcha o sin proyecto, no")
    func target() throws {
        let task = try reviewTask()
        #expect(WorkRunContinuation.target(task)?.id == runID)
        let last = try #require(WorkRunContinuation.target(task))
        #expect(WorkRunContinuation.encargo(of: last, in: encargos())?.folder == "000003-\(encargo)")

        var events = reviewEvents()
        events.append(WorkEvent(ts: at(5), task: taskID, kind: .runRequested, by: mac, data: [
            "run": .string(ULID().string), "node": .string("dev"), "encargo": .string("ffffffffffff"),
        ]))
        let busy = try #require(WorkFold.tasks(from: events).first)
        #expect(WorkRunContinuation.target(busy) == nil)

        var orphan = task
        orphan.project = nil
        #expect(WorkRunContinuation.target(orphan) == nil)
    }

    @Test("Se sigue lo terminado o lo que bloqueó el revisor; lo que está en cola, en marcha o en pausa por uso, no")
    func blockers() {
        for state in ["done", "failed", "cancelled"] {
            #expect(WorkRunContinuation.blocker(encargos(state: state).last) == nil, "\(state)")
        }
        #expect(WorkRunContinuation.blocker(encargos(state: "paused", reason: "review").last) == nil)
        #expect(WorkRunContinuation.blocker(encargos(state: "paused", reason: "review-inconclusive").last) == nil)
        #expect(WorkRunContinuation.blocker(encargos(state: "paused", reason: "limit").last) == .busy)
        #expect(WorkRunContinuation.blocker(encargos(state: "running").last) == .busy)
        #expect(WorkRunContinuation.blocker(encargos(state: "pending").last) == .busy)
        #expect(WorkRunContinuation.blocker(nil) == .gone)
        #expect(WorkRunContinuation.blocker(encargos(agent: "malo").last) == .gone)
        #expect(WorkRunContinuation.blocker(encargos(target: "panel").last) == .gone)
    }

    @Test("La comprobación mira el worktree y la conversación del agente, con rutas entrecomilladas")
    func check() throws {
        let previous = try #require(encargos().last)
        let command = try #require(WorkRunContinuation.checkCommand(previous))
        #expect(command.contains("[ -d '/srv/web-encargo-\(encargo)' ]"))
        #expect(command.contains("\"$HOME/.config/argos/agents/\(agentID)\"/out.ndjson"))
        #expect(command.contains(WorkRunContinuation.okReply) && command.contains(WorkRunContinuation.goneReply))
    }

    // MARK: - La petición

    @Test("La respuesta va al mismo agente, en su worktree y su rama, como otra ejecución de la tarea")
    func request() throws {
        let task = try reviewTask()
        let previous = try #require(encargos().last)
        let next = ULID()
        let request = try #require(try WorkRunContinuation.request(
            for: task, previous: previous, run: next, answer: "  Sí, súbelo también.\n", permissionMode: .bypassPermissions
        ))
        guard case .agent(let id, let worktree, let branch) = request.target else {
            Issue.record("debería ir al agente")
            return
        }
        #expect(id == agentID && worktree == "/srv/web-encargo-\(encargo)" && branch == "argos/encargo-\(encargo)")
        #expect(request.reuseWorktree && request.commit && request.push)
        #expect(request.modelChoice == previous.modelChoice)
        #expect(request.permissionMode == .bypassPermissions)
        #expect(request.source == "work" && request.reference == task.id.string)
        #expect(request.extraMeta == ["work_task": task.id.string, "work_run": next.string, "check": "make test"])
        #expect(request.prompt.hasPrefix("Respuesta del dueño a tu último mensaje."))
        #expect(request.prompt.contains("\n\nSí, súbelo también.\n\n"))
        #expect(request.prompt.contains(WorkTaskLaunch.instructions))
        #expect(request.taskID != encargo, "es un encargo nuevo")

        // Lo bloqueado por el revisor se revisa entero otra vez y sale de la bandeja.
        let blocked = try #require(encargos(state: "paused", reason: "review").last)
        let fix = try #require(try WorkRunContinuation.request(for: task, previous: blocked, run: next, answer: "Arréglalo",
                                                              permissionMode: .default))
        #expect(fix.extraMeta["fixes"] == blocked.folder)
        let running = try #require(encargos(state: "running").last)
        #expect(try WorkRunContinuation.request(for: task, previous: running, run: next, answer: "x", permissionMode: .default) == nil)
    }

    // MARK: - El lanzador se puede repetir

    @Test("El lanzador no rehace un worktree que ya existe y reanuda la conversación que ya tiene el agente")
    func relaunchable() throws {
        var request = ClaudeTaskRequest(prompt: "Hazlo", session: "", window: 0)
        request.target = .agent(id: agentID, worktree: "/srv/web-encargo-\(encargo)", branch: "argos/encargo-\(encargo)")
        let fresh = try ClaudeTaskAgentScripts.make(request: request, agentID: agentID, worktree: "/srv/web-encargo-\(encargo)",
                                                    branch: "argos/encargo-\(encargo)", projectPath: "/srv/web",
                                                    enginePath: "/usr/local/bin/claude")
        #expect(fresh.launch.hasPrefix("{ [ -d '/srv/web-encargo-\(encargo)' ] || "))
        #expect(fresh.launch.contains("worktree add"))
        #expect(fresh.launch.contains("if [ -s \"$HOME/.config/argos/agents/\(agentID)\"/out.ndjson ]; then"))
        #expect(fresh.launch.contains("--resume \(agentID)") && fresh.launch.contains("--session-id \(agentID)"))
        let resume = try #require(fresh.launch.range(of: "--resume"))
        let new = try #require(fresh.launch.range(of: "--session-id"))
        #expect(resume.lowerBound < new.lowerBound, "con conversación, reanuda; sin ella, empieza")

        request.reuseWorktree = true
        let reused = try ClaudeTaskAgentScripts.make(request: request, agentID: agentID, worktree: "/srv/web-encargo-\(encargo)",
                                                     branch: "argos/encargo-\(encargo)", projectPath: "/srv/web",
                                                     enginePath: "/usr/local/bin/claude")
        #expect(reused.launch.hasPrefix("[ -d '/srv/web-encargo-\(encargo)' ] </dev/null"))
        #expect(!reused.launch.contains("worktree add"))
    }

    @Test("El lanzador repetido funciona de verdad: la segunda vez no falla por el worktree")
    func relaunchRuns() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("argos-continue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo").path
        let worktree = root.appendingPathComponent("repo-encargo").path
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        func sh(_ script: String) -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script]
            process.environment = ["PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin", "HOME": root.path,
                                   "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        #expect(sh("cd \(ShellQuoting.singleQuoted(repo)) && git init -q && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x") == 0)
        var request = ClaudeTaskRequest(prompt: "Hazlo", session: "", window: 0)
        request.target = .agent(id: agentID, worktree: worktree, branch: "argos/encargo-x")
        let scripts = try ClaudeTaskAgentScripts.make(request: request, agentID: agentID, worktree: worktree,
                                                      branch: "argos/encargo-x", projectPath: repo, enginePath: "/bin/true")
        // Solo el paso del worktree (el resto arranca un agente); lleva saltos de línea entre comillas.
        let step = try #require(scripts.launch.range(of: " || exit 1\n"))
        let worktreeLine = String(scripts.launch[..<step.upperBound])
        #expect(sh(worktreeLine) == 0)
        #expect(FileManager.default.fileExists(atPath: worktree + "/.git"))
        #expect(sh(worktreeLine) == 0, "la segunda vez el worktree ya está y no falla")
    }

    // MARK: - El agente nuevo sabe lo anterior

    @Test("Una tarea relanzada lleva lo que dijo el agente anterior y en qué rama quedó su trabajo")
    func promptWithPrevious() throws {
        let prompt = WorkTaskLaunch.prompt(for: try reviewTask())
        #expect(prompt.contains("Lo que dijo el agente al terminar la ejecución anterior (su trabajo está en la rama `argos/encargo-\(encargo)`, sin subir a main):\n**Hecho** el login."))
        #expect(prompt.contains("¿Subo también el registro?"))
        let pushed = WorkTaskLaunch.prompt(for: try #require(WorkFold.tasks(from: reviewEvents(pushed: true)).first))
        #expect(pushed.contains("Lo que dijo el agente al terminar la ejecución anterior:\n**Hecho**"))
        // Antes que los comentarios y las instrucciones; el título nunca se recorta.
        let long = try #require(WorkFold.tasks(from: reviewEvents(summary: String(repeating: "largo ", count: 900))).first)
        #expect(long.runs.last?.summary != nil)
        let short = WorkTaskLaunch.prompt(for: long, limit: 4_500)
        #expect(short.contains("… (resumen recortado)"))
        #expect(short.hasPrefix("Tarea: Arreglar el login"))
        #expect(short.hasSuffix(WorkTaskLaunch.instructions + "\n"))
    }

    // MARK: - Desde la app

    @MainActor
    @Test("Responder encola en el mismo agente, deja el comentario y una ejecución nueva en marcha")
    func answerContinues() async throws {
        let store = WorkLogStore(actor: mac, fileURL: nil)
        store.record(reviewEvents())
        let task = try #require(store.task(taskID))
        let mock = MockSSHService()
        mock.storedProjects = [project]
        mock.tasks = encargos()
        mock.agentScriptOutput = { _ in WorkRunContinuation.okReply + "\n" }
        let model = WorkTaskLaunchModel(target: WorkTaskLaunchTarget(task: task, serverID: UUID(), node: "dev", service: mock), store: store)
        #expect(await model.answer("Sí, súbelo también") == .continued)
        let (request, path) = try #require(mock.enqueuedTasks.first)
        #expect(path == "/srv/web")
        guard case .agent(let id, _, _) = request.target else {
            Issue.record("debería ir al agente")
            return
        }
        #expect(id == agentID)
        let after = try #require(store.task(taskID))
        #expect(after.state == .running)
        #expect(after.comments.last?.text == "Sí, súbelo también")
        #expect(after.runs.count == 2 && after.runs.last?.encargo == request.taskID)
    }

    @MainActor
    @Test("Si el agente ya no está, pide lanzar uno nuevo y la respuesta queda como comentario")
    func answerRelaunch() async throws {
        let store = WorkLogStore(actor: mac, fileURL: nil)
        store.record(reviewEvents())
        let task = try #require(store.task(taskID))
        let mock = MockSSHService()
        mock.storedProjects = [project]
        mock.tasks = encargos()
        mock.agentScriptOutput = { _ in WorkRunContinuation.goneReply + "\n" }
        let model = WorkTaskLaunchModel(target: WorkTaskLaunchTarget(task: task, serverID: UUID(), node: "dev", service: mock), store: store)
        #expect(await model.answer("Hazlo con el registro") == .relaunch)
        #expect(mock.enqueuedTasks.isEmpty)
        #expect(store.task(taskID)?.comments.last?.text == "Hazlo con el registro")
        #expect(store.task(taskID)?.state == .review)

        mock.tasks = []
        #expect(await model.answer("Otra") == .relaunch, "sin su encargo en la cola, también")
    }

    @MainActor
    @Test("Con su encargo aún en marcha no encola nada y lo dice")
    func answerBusy() async throws {
        let store = WorkLogStore(actor: mac, fileURL: nil)
        store.record(reviewEvents())
        let task = try #require(store.task(taskID))
        let mock = MockSSHService()
        mock.storedProjects = [project]
        mock.tasks = encargos(state: "running")
        let model = WorkTaskLaunchModel(target: WorkTaskLaunchTarget(task: task, serverID: UUID(), node: "dev", service: mock), store: store)
        #expect(await model.answer("Espera") == .failed)
        #expect(model.error != nil)
        #expect(mock.enqueuedTasks.isEmpty)
    }

    // MARK: - Vistas previas

    @Test("La vista previa del resumen es texto llano: sin títulos, viñetas, negritas ni código")
    func plainPreview() {
        #expect(WorkSummaryText.plain("## Resumen\n\n- **Hecho** el `login` y [el registro](https://x.y)") == "Resumen")
        #expect(WorkSummaryText.plain("\n- **Hecho** el `login` y [el registro](https://x.y)") == "Hecho el login y el registro")
        #expect(WorkSummaryText.plain("  \n\n") == nil)
    }
}
