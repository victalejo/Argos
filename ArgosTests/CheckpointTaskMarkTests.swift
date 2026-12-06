//
//  CheckpointTaskMarkTests.swift
//  ArgosTests
//
//  Marcas de encargo del script de puntos (`mark` / `marks`) ejecutadas de verdad con sh y
//  dash, y el despachador de encargos que las hace al arrancar y al terminar (agente en un
//  repositorio temporal). «Deshacer lo que hizo este agente» es restaurar la marca `start`.
//

import Foundation
import Testing
@testable import Argos

@Suite("Marcas de encargo en los puntos de restauración", .serialized)
struct CheckpointTaskMarkTests {

    private let task = "000001-abc123"

    private func mark(_ repo: CheckpointRepo, _ phase: String, task: String? = nil, title: String = "Actualiza dependencias",
                      environment: [String: String] = [:]) throws {
        try repo.installScript()
        let script = repo.home.appendingPathComponent(CheckpointScript.installedRelativePath).path
        try repo.exec(repo.shell, [script, "mark", repo.repo.path, phase, task ?? self.task, title],
                      extraEnvironment: environment)
    }

    private func marks(_ repo: CheckpointRepo) throws -> TaskMarks {
        let output = try repo.checkpoint(["marks", repo.repo.path, task]).stdout
        return try CheckpointParser.parseMarks(output, taskID: task)
    }

    /// El sellado va en segundo plano: se espera a que termine para comparar o restaurar.
    private func waitSealed(_ repo: CheckpointRepo, _ marks: TaskMarks) {
        for mark in [marks.start, marks.end].compactMap({ $0 }) { repo.waitForSeal(mark.commit) }
    }

    @Test("start y end quedan en refs/tasks del almacén, con el HEAD y el encargo, y fuera de la lista de turnos",
          arguments: CheckpointRepo.shells)
    func marksStartAndEnd(shell: String) throws {
        let repo = try CheckpointScriptTests.makeRepo(shell)
        let head = try repo.git("rev-parse HEAD").stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        try repo.write("a.txt", "antes\n")
        try mark(repo, "start")
        try repo.write("a.txt", "después\n")
        try repo.write("nuevo.txt", "n\n")
        try repo.git("add -A && git commit -qm 'del agente'")
        try mark(repo, "end")
        let agentHead = try repo.git("rev-parse HEAD").stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        let found = try marks(repo)
        let start = try #require(found.start), end = try #require(found.end)
        #expect(start.head == head && end.head == agentHead, "el fin guarda el commit del agente")
        #expect(!start.isDamaged && !end.isDamaged)
        #expect(try repo.show(start.commit, "a.txt") == "antes\n")
        #expect(try repo.show(end.commit, "a.txt") == "después\n")
        let message = try repo.storeGit("log -1 --format=%B \(start.commit)").stdout
        #expect(message.contains("Argos-Kind: task-start") && message.contains("Argos-Task: \(task)"))
        #expect(message.hasPrefix("Actualiza dependencias"))
        // No cuentan como puntos por turno ni tocan refs/ del repositorio.
        #expect(try repo.points().isEmpty)
        #expect(try repo.git("for-each-ref").stdout.contains("refs/tasks") == false)
        #expect(try repo.git("stash list").stdout.isEmpty)
    }

    @Test("Reanudar un encargo no mueve su principio, pero su final se actualiza")
    func startIsIdempotent() throws {
        let repo = try CheckpointScriptTests.makeRepo("/bin/sh")
        try mark(repo, "start")
        let first = try #require(try marks(repo).start)
        try repo.write("a.txt", "cambio\n")
        try mark(repo, "start")
        #expect(try marks(repo).start == first)
        try mark(repo, "end")
        let end1 = try #require(try marks(repo).end)
        try repo.write("a.txt", "otro cambio\n")
        try mark(repo, "end")
        #expect(try marks(repo).end?.commit != end1.commit)
    }

    @Test("Sin argos.checkpoints, con LFS o con datos raros no se hace nada")
    func doesNothingWhenNotAllowed() throws {
        let off = try CheckpointScriptTests.makeRepo("/bin/sh", enabled: false)
        try mark(off, "start")
        #expect(!off.exists(".git/\(CheckpointScript.storeName)"))

        let repo = try CheckpointScriptTests.makeRepo("/bin/sh")
        try mark(repo, "start", task: "../x")
        try mark(repo, "pausa")
        try mark(repo, "start", task: "a b")
        #expect(try repo.sh("git --git-dir=.git/\(CheckpointScript.storeName) for-each-ref refs/tasks/ 2>/dev/null || true").stdout.isEmpty)
        // Fuera de un repositorio: sin ruido ni error.
        let outside = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(outside) }
        let result = try repo.exec(repo.shell, ["-c", CheckpointScript.source, CheckpointScript.processName, "mark", outside.path, "start", task, "x"])
        #expect(result.exitCode == 0 && result.stdout.isEmpty)
    }

    @Test("Deshacer lo que hizo el agente: restaura el estado de antes con copia previa", arguments: CheckpointRepo.shells)
    func undoRestoresTheStartMark(shell: String) throws {
        let repo = try CheckpointScriptTests.makeRepo(shell)
        try repo.write("a.txt", "mío, sin commit\n")
        try mark(repo, "start")
        // El agente edita, crea, borra y hace commit.
        try repo.write("a.txt", "del agente\n")
        try repo.write("agente.txt", "nuevo\n")
        try repo.remove("b.txt")
        try repo.git("add -A && git commit -qm agente")
        try mark(repo, "end")
        let found = try marks(repo)
        waitSealed(repo, found)

        let outcome = try repo.restore(try #require(found.start).commit)
        #expect(outcome.contains("ARGOS_CP_DONE"), Comment(rawValue: outcome))
        #expect(repo.read("a.txt") == "mío, sin commit\n")
        #expect(repo.read("b.txt") == "dos\n")
        #expect(!repo.exists("agente.txt"))
        // La copia previa guarda lo que había: se puede rehacer.
        #expect(try repo.inLatest("a.txt") == "del agente\n")
    }

    @Test("Si el árbol cambió entre la marca y la restauración, no pisa lo que no ve la copia previa")
    func undoKeepsTheSafetyRules() throws {
        let repo = try CheckpointScriptTests.makeRepo("/bin/sh")
        try mark(repo, "start")
        try repo.write("a.txt", "del agente\n")
        let start = try #require(try marks(repo).start)
        waitSealed(repo, try marks(repo))
        let preview = try repo.checkpoint(["preview", repo.repo.path, start.commit, "full"]).stdout
        let tree = try #require(preview.components(separatedBy: "\n").first { $0.hasPrefix("ARGOS_CP_CURRENT ") }
            .map { String($0.dropFirst("ARGOS_CP_CURRENT ".count)) })
        try repo.write("a.txt", "lo tecleó el usuario después de la vista previa\n")
        let outcome = try repo.checkpoint(["restore", repo.repo.path, start.commit, tree]).stdout
        #expect(outcome.contains("ARGOS_CP_CHANGED"))
        #expect(repo.read("a.txt") == "lo tecleó el usuario después de la vista previa\n")
    }

    @Test("Se conservan solo las marcas más recientes (80 referencias: 40 encargos con start y end)")
    func prunesOldTasks() throws {
        let repo = try CheckpointScriptTests.makeRepo("/bin/sh")
        for index in 1...9 {
            try mark(repo, "start", task: String(format: "%06d-t", index), environment: ["ARGOS_CP_TASK_REFS": "6"])
            try repo.write("a.txt", "v\(index)\n")
        }
        let refs = try repo.storeGit("for-each-ref --format='%(refname)' refs/tasks/").stdout
            .split(separator: "\n").map(String.init)
        #expect(refs.count == 6)
        #expect(!refs.contains("refs/tasks/000003-t/start"))
        #expect(refs.contains("refs/tasks/000004-t/start") && refs.contains("refs/tasks/000009-t/start"))
        #expect(CheckpointScript.source.contains("${ARGOS_CP_TASK_REFS:-80}"))
    }

    // MARK: - Interpretación

    @Test func parseMarksReadsBothPhasesAndTolerantOutput() throws {
        let output = """
        ARGOS_CP_MARKS 1
        ARGOS_CP_MARK start \(String(repeating: "a", count: 40)) 1000 \(String(repeating: "b", count: 40)) 1
        ARGOS_CP_MARK end \(String(repeating: "c", count: 40)) 2000 - 0
        ARGOS_CP_MARK raro x
        """
        let parsed = try CheckpointParser.parseMarks(output, taskID: "000001-x")
        #expect(parsed.start?.date == Date(timeIntervalSince1970: 1000) && parsed.start?.isDamaged == false)
        #expect(parsed.end?.head == nil && parsed.end?.isDamaged == true)
        #expect(parsed.canUndo)
        #expect(parsed.undoPoint(title: "T")?.ref == "refs/tasks/000001-x/start")
        #expect(try CheckpointParser.parseMarks("ARGOS_CP_NOREPO", taskID: "t").start == nil)
        #expect(throws: CheckpointError.self) { try CheckpointParser.parseMarks("", taskID: "t") }
        #expect(!TaskMarks(taskID: "t", start: parsed.end).canUndo, "una marca dañada no se restaura")
    }

    @Test func marksCommandQuotesItsArguments() {
        let command = CheckpointCommands.marks(root: "/home/u/mi repo's", task: "000001-x")
        #expect(command.hasSuffix("'marks' '/home/u/mi repo'\\''s' '000001-x'"))
    }
}

@Suite("Encargos: marcas al arrancar y al terminar", .serialized)
struct ClaudeTaskCheckpointMarksTests {

    typealias Box = ClaudeTaskReviewDispatcherTests.Box

    private func prepare(_ box: Box, enabled: Bool = true, installScript: Bool = true) throws {
        if enabled { try box.sh("git -C \"$HOME/work\" config argos.checkpoints true") }
        if installScript {
            let url = box.home.appendingPathComponent(CheckpointScript.installedRelativePath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try CheckpointScript.source.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func enqueue(_ box: Box, commit: Bool) throws {
        var request = ClaudeTaskRequest(prompt: "Añade b.txt", session: "proj", window: 0)
        request.target = .agent(id: ClaudeTaskReviewDispatcherTests.agentID, worktree: box.work.path, branch: "argos/x")
        request.commit = commit
        try box.enqueue("aaa", request: request)
    }

    private func refs(_ box: Box) -> [String] {
        let store = "\"$HOME/work/.git/\(CheckpointScript.storeName)\""
        let out = (try? box.sh("git --git-dir=\(store) for-each-ref --format='%(refname)' refs/tasks/ 2>/dev/null")) ?? ""
        return out.split(separator: "\n").map(String.init).sorted()
    }

    @Test("Arranca (antes de enviar el encargo) y termina (con el commit del agente)")
    func marksStartAndEndOfAnAgentTask() throws {
        let box = try Box(mode: "approve")
        defer { box.close() }
        try prepare(box)
        try enqueue(box, commit: true)
        #expect(refs(box) == ["refs/tasks/000001-aaa/start"])

        try box.finish()
        try box.wait { self.refs(box).count == 2 }
        #expect(refs(box) == ["refs/tasks/000001-aaa/end", "refs/tasks/000001-aaa/start"])
        let store = "\"$HOME/work/.git/\(CheckpointScript.storeName)\""
        let endHead = try box.sh("git --git-dir=\(store) cat-file commit refs/tasks/000001-aaa/end | sed -n 's/^Argos-Head: //p'")
        #expect(endHead.trimmingCharacters(in: .whitespacesAndNewlines) == box.workHead, "el fin lleva el commit del agente")
        let startFiles = try box.sh("git --git-dir=\(store) ls-tree -r --name-only refs/tasks/000001-aaa/start")
        #expect(!startFiles.contains("b.txt"), "el principio es de antes del trabajo del agente")
        #expect(try box.task()?.state == .done, "marcar nunca altera el estado del encargo")
    }

    @Test("Sin commit pedido, el fin también se marca")
    func marksTheEndWithoutCommit() throws {
        let box = try Box(mode: "approve")
        defer { box.close() }
        try prepare(box)
        try enqueue(box, commit: false)
        try box.finish()
        try box.wait { self.refs(box).count == 2 }
        #expect(refs(box).count == 2)
    }

    @Test("Sin puntos activados (sin script o sin argos.checkpoints) el encargo va igual y sin marcas")
    func nothingWithoutCheckpoints() throws {
        for (enabled, script) in [(false, true), (true, false)] {
            let box = try Box(mode: "approve")
            defer { box.close() }
            try prepare(box, enabled: enabled, installScript: script)
            try enqueue(box, commit: true)
            try box.finish()
            try box.wait { (try? box.task())?.state == .done }
            Thread.sleep(forTimeInterval: 0.5)
            #expect(try box.task()?.state == .done)
            #expect(refs(box).isEmpty)
            #expect(!box.home.appendingPathComponent("work/.git/\(CheckpointScript.storeName)").path.isEmpty)
        }
    }
}

@MainActor
@Suite("Deshacer un agente (modelo)", .serialized)
struct UndoAgentModelTests {

    private func makeRepo() throws -> CheckpointRepo {
        let repo = try CheckpointRepo(name: "mi proyecto")
        try repo.write("a.txt", "uno\n")
        try repo.git("add -A && git commit -qm inicial")
        try repo.installScript()
        return repo
    }

    private func mark(_ repo: CheckpointRepo, _ phase: String) throws {
        let script = repo.home.appendingPathComponent(CheckpointScript.installedRelativePath).path
        try repo.exec(repo.shell, [script, "mark", repo.repo.path, phase, "000001-abc", "Encargo"])
    }

    private func model(_ repo: CheckpointRepo, activity: ClaudeActivity? = nil) -> CheckpointsModel {
        CheckpointsModel(path: repo.repo.path, run: repo.runner, hooks: FakeCheckpointHooks().control) { activity }
    }

    @Test("Vista previa de la marca de arranque, confirmación y restauración")
    func previewAndRestore() async throws {
        let repo = try makeRepo()
        try mark(repo, "start")
        try repo.write("a.txt", "del agente\n")
        try repo.write("nuevo.txt", "n\n")
        try repo.git("add -A && git commit -qm agente")
        try mark(repo, "end")
        repo.waitForSeal(try #require(try repo.storeGit("rev-parse refs/tasks/000001-abc/start").stdout
            .trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty))

        let model = model(repo)
        await model.prepareUndo(taskID: "000001-abc", title: "Encargo")
        let preview = try #require(model.pendingRestore)
        #expect(preview.checkpoint.kind == .taskStart && preview.checkpoint.title == "Encargo")
        #expect(preview.modifies == ["a.txt"] && preview.deletes == ["nuevo.txt"])
        #expect(preview.commitsSince == 1, "la rama no se mueve: se avisa del commit del agente")

        await model.confirmRestore()
        #expect(model.errorMessage == nil)
        #expect(repo.read("a.txt") == "uno\n")
        #expect(!repo.exists("nuevo.txt"))
        #expect(try repo.git("rev-list --count HEAD").stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "2")
    }

    @Test("Sin marca avisa; con el agente trabajando no restaura")
    func noMarkAndWorking() async throws {
        let repo = try makeRepo()
        let none = model(repo)
        await none.prepareUndo(taskID: "000009-zzz", title: "x")
        #expect(none.pendingRestore == nil && none.notice == CheckpointTexts.noTaskMark)

        try mark(repo, "start")
        try repo.write("a.txt", "cambio\n")
        let busy = model(repo, activity: .working)
        await busy.prepareUndo(taskID: "000001-abc", title: "x")
        await busy.confirmRestore()
        #expect(busy.errorMessage == CheckpointTexts.workingWarning)
        #expect(repo.read("a.txt") == "cambio\n")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
