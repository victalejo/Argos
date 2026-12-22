//
//  WorkRunReportTests.swift
//  ArgosTests
//
//  `argos-work runs` (Argos 3.0, fase 3) con el `sh` y el `python3` del Mac: encargos de mentira
//  en un HOME temporal (los archivos que deja el despachador de la 2.x y el log del agente) y lo
//  que queda en el log, plegado con el mismo `WorkFold` de la app.
//

import Foundation
import Testing
@testable import Argos

@Suite("Ejecuciones: lo que cuenta el nodo", .serialized)
struct WorkRunReportTests {

    private final class Node {
        let home: URL
        let task = ULID(date: Date(timeIntervalSince1970: 1_765_900_000))
        let run = ULID(date: Date(timeIntervalSince1970: 1_765_900_100))
        let encargo = "a1b2c3d4e5f6"
        let agent = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"
        private let device = WorkEvent.Actor(kind: "device", id: "mac-test")

        init() throws {
            home = try LocalShell.makeTemporaryDirectory()
            let result = try LocalShell.run(WorkScript.installCommand, home: home)
            #expect(result.exitCode == 0, "\(result.stderr)")
        }

        deinit { LocalShell.remove(home) }

        var folder: URL { home.appendingPathComponent(".config/argos/tasks/-srv-web/001-\(encargo)", isDirectory: true) }

        /// La tarea tal como la dejó el dispositivo al lanzarla (creada y en marcha).
        func launched(state: String = "running", at seconds: TimeInterval = 0, extra: [String: JSONValue] = [:]) throws {
            let data: [String: JSONValue] = ["title": .string("Arreglar el login"), "state": .string("pending")]
            let created = WorkEvent(ts: Date(timeIntervalSince1970: 1_765_900_000), task: task, kind: .taskCreated, by: device,
                                    data: data.merging(extra) { _, new in new })
            let running = WorkEvent(ts: Date(timeIntervalSince1970: 1_765_900_010 + seconds), task: task, kind: .taskUpdated,
                                    by: device, data: ["state": .string(state)])
            let lines = try [created, running].map(WorkScript.appendLine).joined(separator: "\n") + "\n"
            try sh(WorkScript.appendCommand, stdin: lines)
        }

        /// Un encargo de la tarea con sus archivos (`meta`, `state`, `reason`, `finished`…).
        func encargo(state: String, reason: String = "", finished: Int? = 1_765_900_500, push: Bool = false,
                     extraMeta: [String] = [], files: [String: String] = [:]) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var meta = ["v=1", "title=Arreglar el login", "source=work", "target=agent", "agent=\(agent)",
                        "branch=argos/encargo-\(encargo)", "dir=/no-existe/web-encargo-\(encargo)", "commit=1", "push=0"]
            if push { meta.append("review_push=1") }
            meta += extraMeta
            try write("meta", (meta + ["work_run=\(run.string)", "work_task=\(task.string)"]).joined(separator: "\n") + "\n")
            try write("state", state + "\n")
            try write("reason", reason.isEmpty ? "" : reason + "\n")
            try write("started", "1765900100\n")
            if let finished { try write("finished", "\(finished)\n") }
            for (name, text) in files { try write(name, text) }
        }

        func remove(_ name: String) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }

        private func write(_ name: String, _ text: String) throws {
            try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        /// Último mensaje del agente (lo que lee el nodo para el resumen y el veredicto).
        func agentSays(_ text: String) throws {
            let dir = home.appendingPathComponent(".config/argos/agents/\(agent)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let result = try JSONSerialization.data(withJSONObject: ["type": "result", "subtype": "success", "result": text])
            let lines = #"{"type":"system","subtype":"init"}"# + "\n" + #"{"type":"assistant","message":{"content":[]}}"# + "\n"
                + String(decoding: result, as: UTF8.self) + "\n"
            try lines.write(to: dir.appendingPathComponent("out.ndjson"), atomically: true, encoding: .utf8)
        }

        @discardableResult
        func sh(_ command: String, stdin: String? = nil) throws -> LocalShell.Result {
            var full = command
            if let stdin {
                let input = home.appendingPathComponent("stdin-\(UUID().uuidString)")
                try stdin.write(to: input, atomically: true, encoding: .utf8)
                full += " < \(ShellQuoting.singleQuoted(input.path))"
            }
            return try LocalShell.run(full, home: home)
        }

        func runs() throws {
            let result = try sh("sh \"$HOME/\(WorkScript.installedRelativePath)\" runs")
            #expect(result.exitCode == 0, "\(result.stderr)")
            let error = home.appendingPathComponent(".config/argos/work/runs/last-error")
            #expect(!FileManager.default.fileExists(atPath: error.path), "\((try? String(contentsOf: error, encoding: .utf8)) ?? "")")
        }

        func events() throws -> [WorkEvent] {
            let output = try sh(WorkScript.listCommand(cursor: 0)).stdout
            return try #require(WorkLogReading.page(output)).events
        }

        func folded() throws -> WorkTask {
            try #require(WorkFold.tasks(from: try events()).first { $0.id == task })
        }

        func kinds() throws -> [String] {
            try events().filter { $0.by.kind == "worker" }.sorted(by: WorkEvent.precedes).map(\.kind.rawValue)
        }
    }

    private static let complete = """
    Listo, arreglado.

    ## Resumen
    El login ya acepta correos con mayúsculas. Se ve en la pantalla de entrada.
    No queda nada pendiente.

    ## Estado
    `completa`
    Pasé los tests del login y el build.
    """

    private static let doubts = """
    ## Resumen
    Cambié la validación, pero no pude probar el correo real.

    ## Estado
    **dudas**: no hay servidor de correo en el worktree.
    """

    @Test("Un encargo en marcha se cuenta una vez como empezado")
    func startedOnce() throws {
        let node = try Node()
        try node.launched()
        try node.encargo(state: "running", finished: nil)
        try node.runs()
        try node.runs()
        #expect(try node.kinds() == ["run.started"])
        let run = try #require(try node.folded().runs.first)
        #expect(run.phase == .running && run.encargo == node.encargo && run.branch == "argos/encargo-\(node.encargo)")
    }

    @Test("Dice con qué motor arrancó el encargo (en automático lo elige el despachador)")
    func startedEngine() throws {
        let node = try Node()
        try node.launched()
        try node.encargo(state: "running", finished: nil, extraMeta: ["engine=codex", "engines=claude,codex"])
        try node.runs()
        let started = try #require(try node.events().first { $0.kind == .runStarted })
        #expect(started.data["engine"]?.stringValue == "codex")
        #expect(try node.folded().runs.first?.engine == "codex")

        // Sin `engine` (Claude) o con un valor raro: Claude.
        for extra in [[], ["engine=Codex; rm -rf"]] {
            let other = try Node()
            try other.launched()
            try other.encargo(state: "running", finished: nil, extraMeta: extra)
            try other.runs()
            #expect(try other.events().first { $0.kind == .runStarted }?.data["engine"]?.stringValue == "claude")
        }
    }

    @Test("El motor con el que arrancó manda sobre el previsto, aunque la petición se ordene después")
    func startedEngineWins() throws {
        let device = WorkEvent.Actor(kind: "device", id: "mac-test")
        let worker = WorkEvent.Actor(kind: "worker", id: "argos-work")
        let task = ULID()
        let run = ULID()
        let at = Date(timeIntervalSince1970: 1_765_900_000)
        let requested = WorkEvent(ts: at.addingTimeInterval(5), task: task, kind: .runRequested, by: device,
                                  data: ["run": .string(run.string), "node": .string("dev"), "engine": .string("claude")])
        let started = WorkEvent(ts: at, task: task, kind: .runStarted, by: worker,
                                data: ["run": .string(run.string), "engine": .string("codex")])
        var runs: [ULID: WorkRun] = [:]
        for event in [started, requested] { WorkRunFold.apply(event, to: &runs) }
        #expect(runs[run]?.engine == "codex")
        var ordered: [ULID: WorkRun] = [:]
        for event in [requested, started] { WorkRunFold.apply(event, to: &ordered) }
        #expect(ordered[run]?.engine == "codex")
    }

    @Test("Terminado, completo y sin push pedido: resumen, veredicto y la tarea hecha")
    func doneComplete() throws {
        let node = try Node()
        try node.launched()
        try node.encargo(state: "done")
        try node.agentSays(Self.complete)
        try node.runs()
        #expect(try node.kinds() == ["run.started", "run.finished", "task.updated"])
        let task = try node.folded()
        #expect(task.state == .done)
        let run = try #require(task.runs.first)
        #expect(run.outcome == .done && run.verdict == .complete && !run.pushed)
        #expect(run.summary == "El login ya acepta correos con mayúsculas. Se ve en la pantalla de entrada.\nNo queda nada pendiente.")
        // Sin cambios en el encargo, la siguiente pasada no escribe nada.
        try node.runs()
        #expect(try node.kinds().count == 3)
    }

    @Test("Con dudas, la tarea queda por revisar")
    func doneWithDoubts() throws {
        let node = try Node()
        try node.launched()
        try node.encargo(state: "done")
        try node.agentSays(Self.doubts)
        try node.runs()
        let task = try node.folded()
        #expect(task.state == .review)
        #expect(task.runs.first?.verdict == .doubts)
        #expect(task.runs.first?.summary == "Cambié la validación, pero no pude probar el correo real.")
    }

    @Test("Con push pedido espera al revisor; aprobado y subido, la tarea queda hecha")
    func waitsForReviewerThenDone() throws {
        let node = try Node()
        try node.launched()
        try node.agentSays(Self.complete)
        try node.encargo(state: "done", reason: "reviewing", push: true)
        try node.runs()
        #expect(try node.kinds().isEmpty)

        try node.encargo(state: "done", push: true, files: ["review.json": #"{"verdict":"approve","summary":"ok","findings":[]}"#])
        try node.runs()
        let task = try node.folded()
        #expect(task.state == .done)
        #expect(task.runs.first?.pushed == true)
    }

    @Test("Frenado por el revisor: por revisar, con el motivo; «subir igualmente» después la deja hecha")
    func reviewerBlockThenPushAnyway() throws {
        let node = try Node()
        try node.launched()
        try node.agentSays(Self.complete)
        try node.encargo(state: "paused", reason: "review", push: true, files: ["review.json": #"{"verdict":"block","summary":"no","findings":[]}"#])
        try node.runs()
        var task = try node.folded()
        #expect(task.state == .review)
        #expect(task.runs.first?.outcome == .paused && task.runs.first?.reason == "review")

        try node.encargo(state: "done", reason: "pushing", push: true, files: ["pushed_anyway": "1765901000\n"])
        try node.runs()
        task = try node.folded()
        #expect(task.state == .done)
        #expect(task.runs.first?.outcome == .done && task.runs.first?.pushed == true && task.runs.first?.reason == nil)
    }

    @Test("Con push pedido, sin informe del revisor y aún dentro del plazo, no da nada por terminado")
    func pushPhaseStillRunning() throws {
        let node = try Node()
        try node.launched()
        try node.agentSays(Self.complete)
        try node.encargo(state: "done", finished: Int(Date().timeIntervalSince1970), push: true)
        try node.runs()
        #expect(try node.kinds().isEmpty)
        // Si falla el commit o la comprobación, se cuenta ya (sin subir: por revisar).
        try node.encargo(state: "done", reason: "check", finished: Int(Date().timeIntervalSince1970), push: true)
        try node.runs()
        let task = try node.folded()
        #expect(task.state == .review)
        #expect(task.runs.first?.reason == "check")
    }

    @Test("Una tarea que el usuario cambió a mano no se toca; cancelar desde la app la devuelve a pendiente")
    func respectsUserState() throws {
        let manual = try Node()
        try manual.launched(state: "dropped")
        try manual.encargo(state: "done")
        try manual.agentSays(Self.complete)
        try manual.runs()
        #expect(try manual.kinds() == ["run.started", "run.finished"])
        #expect(try manual.folded().state == .dropped)

        let cancelled = try Node()
        try cancelled.launched()
        try cancelled.encargo(state: "cancelled")
        try cancelled.runs()
        #expect(try cancelled.folded().state == .pending)
        #expect(try cancelled.folded().runs.first?.outcome == .cancelled)
    }

    @Test("Un reintento vuelve a poner en marcha la tarea que estaba por revisar")
    func retryRestarts() throws {
        let node = try Node()
        try node.launched()
        try node.encargo(state: "failed", reason: "timeout")
        try node.runs()
        #expect(try node.folded().state == .review)
        try node.encargo(state: "running", finished: nil, files: ["started": "1765902000\n"])
        try node.runs()
        let task = try node.folded()
        #expect(task.state == .running)
        #expect(task.runs.first?.phase == .running)
    }

    @Test("Sin el resumen pedido usa el final del mensaje; sin veredicto queda por revisar")
    func fallbackSummary() throws {
        let node = try Node()
        try node.launched()
        try node.encargo(state: "done")
        try node.agentSays("He cambiado el archivo de configuración.")
        try node.runs()
        let task = try node.folded()
        #expect(task.state == .review)
        #expect(task.runs.first?.summary == "He cambiado el archivo de configuración.")
        #expect(task.runs.first?.verdict == nil)
    }

    @Test("Ignora los encargos que no vienen de una tarea y los que traen ids raros")
    func ignoresOthers() throws {
        let node = try Node()
        try node.launched()
        let other = node.home.appendingPathComponent(".config/argos/tasks/-srv-web/002-ffff0000aaaa", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try "v=1\ntitle=Otro\nsource=manual\n".write(to: other.appendingPathComponent("meta"), atomically: true, encoding: .utf8)
        try "done\n".write(to: other.appendingPathComponent("state"), atomically: true, encoding: .utf8)
        try node.encargo(state: "done", extraMeta: [])
        // ids no válidos: la primera clave manda y aquí es basura.
        let meta = node.folder.appendingPathComponent("meta")
        let text = try String(contentsOf: meta, encoding: .utf8)
        try ("work_task=../../x\n" + text).write(to: meta, atomically: true, encoding: .utf8)
        try node.runs()
        #expect(try node.kinds().isEmpty)
    }

    @Test("Si da por hecha una recurrente, crea la siguiente repetición como la app; con dudas, no")
    func recurringCreatesNext() throws {
        let project = WorkTask.ProjectRef(id: UUID(uuidString: "B79DF7D0-DF6C-41B6-8C74-B06ED45CA2F0")!, node: "dev", name: "web")
        let recurrence = try #require(WorkRecurrence(rule: "weekly:mon,thu", time: "09:30", zone: "America/Bogota"))
        let extra: [String: JSONValue] = [
            "notes": .string("  Revisar los pedidos.  "), "priority": .string("high"),
            "project": .object(["id": .string(project.id.uuidString.lowercased()), "node": .string("dev"), "name": .string("web")]),
            "recurrence": .object(["rule": .string("weekly:thu,mon"), "time": .string("09:30"), "tz": .string("America/Bogota")]),
            "due": .object(["day": .string("2025-12-15"), "time": .string("09:30"), "tz": .string("America/Bogota")]),
        ]
        for verdict in [Self.complete, "## Resumen\nCasi.\n\n## Estado\ndudas\nNo pude probarlo."] {
            let node = try Node()
            try node.launched(extra: extra)
            try node.encargo(state: "done")
            try node.agentSays(verdict)
            let before = Date()
            try node.runs()
            try node.runs()
            let events = try node.events()
            let repetitions = WorkFold.tasks(from: events).filter { $0.source?.kind == "recurrence" }
            guard verdict == Self.complete else {
                #expect(try node.folded().state == .review && repetitions.isEmpty)
                continue
            }
            #expect(try node.folded().state == .done)
            let next = try #require(repetitions.first)
            #expect(repetitions.count == 1)
            #expect(next.source?.ref == node.task.string && next.createdBy.kind == "worker" && next.state == .pending)
            #expect(next.title == "Arreglar el login" && next.notes == "Revisar los pedidos." && next.priority == .high)
            #expect(next.project == project && next.recurrence == recurrence && next.assignee == .me)
            let day = WorkCalendar.day(of: try #require(recurrence.next(after: before)), in: recurrence.zone)
            #expect(next.due == WorkTask.Due(day: day, time: "09:30", zone: "America/Bogota"))
            let raw = try #require(events.first { $0.task == next.id && $0.kind == .taskCreated })
            #expect(raw.data["recurrence"]?["rule"]?.stringValue == "weekly:mon,thu")
            #expect(raw.data["project"]?["id"]?.stringValue == project.id.uuidString)
        }
    }
}
