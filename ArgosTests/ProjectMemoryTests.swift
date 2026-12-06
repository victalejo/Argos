//
//  ProjectMemoryTests.swift
//  ArgosTests
//
//  Memoria de proyecto: formato en projects.json (aditivo, conserva lo desconocido), copia
//  que lee Claude al arrancar (script real con sh y dash), detección de tropiezos y modelo.
//

import Foundation
import Testing
@testable import Argos

@Suite("Memoria de proyecto: formato")
struct ProjectMemoryFormatTests {

    static let projectID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!

    static func document(memory: String = "") -> ProjectsDocument {
        let extra = memory.isEmpty ? "" : #","memory": \#(memory)"#
        let text = """
            {"version":1,"projects":[{"id":"\(projectID.uuidString)","name":"P","path":"/srv/p","createdAt":"2026-01-01T00:00:00Z","futuro":7\(extra)}]}
            """
        return try! ProjectsDocument.parse(text)
    }

    @Test("Sin memoria, los bytes del archivo no cambian")
    func untouchedWithoutMemory() throws {
        let doc = Self.document()
        #expect(doc.allProjectMemory.isEmpty)
        let same = try doc.updatingMemory(projectID: Self.projectID) { $0 }
        #expect(try same.encoded() == doc.encoded())
    }

    @Test("Añadir, editar y borrar conservan lo desconocido de la entrada, del proyecto y del objeto")
    func roundTrip() throws {
        let raw = #"{"entries":[{"id":"a","kind":"build","text":"swift build","pin":true},{"id":"b","kind":"rareza","text":"x"},{"raro":1}],"dismissed":["s1"],"futuro":"x"}"#
        var doc = Self.document(memory: raw)
        var memory = try #require(doc.allProjectMemory[Self.projectID])
        #expect(memory.entries.map(\.id) == ["a", "b"] && memory.invalid.count == 1 && memory.dismissed == ["s1"])
        doc = try doc.updatingMemory(projectID: Self.projectID) { $0.upserting(MemoryEntry(id: "a", kind: .build, text: "swift build -c release")) }
        memory = try #require(doc.allProjectMemory[Self.projectID])
        #expect(memory.entries[0].text == "swift build -c release")
        let text = String(decoding: try doc.encoded(), as: UTF8.self)
        #expect(text.contains(#""pin" : true"#) && text.contains(#""kind" : "rareza""#) && text.contains(#""raro" : 1"#))
        #expect(text.contains(#""futuro" : "x""#) && text.contains(#""futuro" : 7"#))
        let emptied = try doc.updatingMemory(projectID: Self.projectID) { _ in .empty }
        #expect(!String(decoding: try emptied.encoded(), as: UTF8.self).contains("memory"), "sin nada, la clave desaparece")
    }

    @Test("Un formato que no se entiende no se reescribe; un proyecto que falta lanza")
    func guards() throws {
        let weird = Self.document(memory: #"[1,2]"#)
        #expect(weird.allProjectMemory[Self.projectID]?.isWritable == false)
        #expect(throws: ProjectMemoryError.unreadable) { try weird.updatingMemory(projectID: Self.projectID) { $0 } }
        #expect(throws: ProjectMemoryError.projectNotFound) { try Self.document().updatingMemory(projectID: UUID()) { $0 } }
    }

    @Test("Tope de notas y de firmas descartadas")
    func caps() {
        var memory = ProjectMemory.empty
        for i in 0..<(ProjectMemory.maxEntries + 5) { memory = memory.upserting(MemoryEntry(kind: .trap, text: "n\(i)")) }
        #expect(memory.entries.count == ProjectMemory.maxEntries && !memory.canAddEntry)
        #expect(memory.dismissing("a").dismissing("a").dismissed == ["a"])
    }

    @Test("La copia para Claude va agrupada por tipo, en una línea por nota y con tope")
    func serverFile() {
        let memory = ProjectMemory.empty
            .upserting(MemoryEntry(kind: .trap, text: "No usar\nrm -rf en dist"))
            .upserting(MemoryEntry(kind: .build, text: "swift build"))
            .upserting(MemoryEntry(kind: .convention, text: "   "))
        #expect(memory.serverFile == "[Comando] swift build\n[Trampa conocida] No usar rm -rf en dist\n")
        #expect(ProjectMemory.empty.serverFile.isEmpty)
        var big = ProjectMemory.empty
        for i in 0..<ProjectMemory.maxEntries { big = big.upserting(MemoryEntry(kind: .convention, text: String(repeating: "x", count: 300) + "\(i)")) }
        #expect(big.serverFile.count <= ProjectMemory.maxFileCharacters)
        #expect(ProjectMemory.relativePath(projectPath: "/srv/mi p") == ".config/argos/memory/-srv-mi-p.txt")
    }
}

@Suite("Memoria de proyecto: tropiezos")
struct ProjectStumblesTests {

    static func use(_ id: String, _ command: String) -> String {
        let escaped = command.replacingOccurrences(of: "\"", with: "\\\"")
        return #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"Bash","input":{"command":"\#(escaped)"}}]}}"#
    }

    static func fail(_ id: String, _ text: String) -> String {
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":true,"content":"\#(text)"}]}}"#
    }

    @Test("Dos fallos iguales (con rutas y números distintos) proponen una nota; uno solo no")
    func detectsRepeats() {
        let output = [
            Self.use("1", "cd /srv/p && swift build -c debug"), Self.fail("1", "Exit code 1\\nerror: no such module 'Citadel' at /Users/a/b.swift:12"),
            Self.use("2", "swift build"), Self.fail("2", "Exit code 1\\nerror: no such module 'Citadel' at /tmp/x/c.swift:99"),
            Self.use("3", "npm test"), Self.fail("3", "Exit code 1\\nTests failed"),
        ].joined(separator: "\n")
        let found = ProjectStumbles.detect(from: output, memory: .empty)
        #expect(found.count == 1)
        #expect(found.first?.program == "swift build" && found.first?.count == 2)
        #expect(found.first?.error.contains("<ruta>") == true)
        #expect(found.first?.suggestedText.hasPrefix("«swift build» falla con «") == true)
    }

    @Test("No propone lo descartado, lo ya anotado, lo rechazado por el usuario ni líneas rotas")
    func filters() {
        let lines = [
            Self.use("1", "make"), Self.fail("1", "make: *** No rule to make target 'x'"),
            Self.use("2", "make"), Self.fail("2", "make: *** No rule to make target 'x'"),
            "{roto", Self.use("3", "ls"), Self.fail("3", "The user doesn't want to proceed with this tool use"),
            Self.use("4", "ls"), Self.fail("4", "The user doesn't want to proceed with this tool use"),
        ].joined(separator: "\n")
        let found = ProjectStumbles.detect(from: lines, memory: .empty)
        #expect(found.map(\.program) == ["make"])
        #expect(ProjectStumbles.detect(from: lines, memory: ProjectMemory.empty.dismissing(found[0].signature)).isEmpty)
        let noted = ProjectMemory.empty.upserting(MemoryEntry(kind: .trap, text: "Si sale make: *** No rule to make target, regenera"))
        #expect(ProjectStumbles.detect(from: lines, memory: noted).isEmpty)
    }

    @Test("Los secretos del error no llegan a la propuesta; la firma es estable")
    func scrubsAndStable() {
        let secret = "Authorization: Bearer abcdefghijklmnopqrstuvwxyz0123456789"
        let output = [
            Self.use("1", "curl x"), Self.fail("1", "error: 401 \(secret)"),
            Self.use("2", "curl x"), Self.fail("2", "error: 401 \(secret)"),
        ].joined(separator: "\n")
        let found = ProjectStumbles.detect(from: output, memory: .empty)
        #expect(found.count == 1 && !found[0].error.contains("abcdefghijkl"))
        #expect(ProjectStumbles.fnv1a("a") == "af63dc4c8601ec8c")
        #expect(ProjectStumbles.normalizedProgram("FOO=1 sudo ./scripts/run.sh --x") == "run.sh")
        #expect(ProjectStumbles.normalizedProgram("cd a && git push origin main") == "git push")
        #expect(ProjectStumbles.normalizedProgram("| grep") == nil)
    }
}

extension SessionContextScriptTests {

    @Test("La memoria del proyecto se añade al contexto: por clave, con tope y también desde un worktree",
          arguments: SessionContextScriptTests.shells)
    func memoryReachesClaude(shell: String) throws {
        let box = try Box()
        defer { box.close() }
        let memoryDir = box.config.appendingPathComponent("memory", isDirectory: true)
        try FileManager.default.createDirectory(at: memoryDir, withIntermediateDirectories: true)
        let memory = ProjectMemory.empty
            .upserting(MemoryEntry(kind: .build, text: "swift build"))
            .upserting(MemoryEntry(kind: .trap, text: "No toques dist/"))
        try memory.serverFile.write(to: memoryDir.appendingPathComponent("\(box.projectKey).txt"), atomically: true, encoding: .utf8)
        let run = try box.run(shell: shell)
        #expect(run.exitCode == 0)
        #expect(run.output.contains("Memoria del proyecto"), Comment(rawValue: run.output))
        #expect(run.output.contains("- [Comando] swift build") && run.output.contains("- [Trampa conocida] No toques dist/"))
        #expect(run.lines.last == "Fin del contexto de Argos.")

        // Un worktree del proyecto usa la memoria del principal.
        let tree = box.root.appendingPathComponent("arbol").path
        try box.shell("cd \(box.q(box.project.path)) && git worktree add -q \(box.q(tree)) -b rama-x")
        // Solo la clave de la carpeta real del principal (sin enlaces) la encuentra: la de
        // la carpeta del worktree no tiene memoria.
        let real = try box.shell("cd \(box.q(box.project.path)) && pwd -P").trimmingCharacters(in: .whitespacesAndNewlines)
        let file = memoryDir.appendingPathComponent("\(box.projectKey).txt")
        try FileManager.default.moveItem(at: file, to: memoryDir.appendingPathComponent("\(ClaudeUsageProjects.key(forPath: real)).txt"))
        let fromTree = try box.run(shell: shell, extra: ["CLAUDE_PROJECT_DIR": tree])
        #expect(fromTree.output.contains("[Comando] swift build"), Comment(rawValue: fromTree.output))

        // Sin la memoria, el contexto de siempre.
        try FileManager.default.removeItem(at: memoryDir)
        let without = try box.run(shell: shell)
        #expect(!without.output.contains("Memoria del proyecto") && without.output.contains("Git:"))
    }

    @Test("Una memoria enorme o con basura no pasa de su tope ni mete caracteres de control")
    func memoryIsCapped() throws {
        let box = try Box()
        defer { box.close() }
        let memoryDir = box.config.appendingPathComponent("memory", isDirectory: true)
        try FileManager.default.createDirectory(at: memoryDir, withIntermediateDirectories: true)
        var text = "[Convención] con \u{1b}[31m escape\n"
        for i in 0..<200 { text += "[Convención] nota \(i) " + String(repeating: "y", count: 200) + "\n" }
        try text.write(to: memoryDir.appendingPathComponent("\(box.projectKey).txt"), atomically: true, encoding: .utf8)
        let run = try box.run()
        let block = run.output.components(separatedBy: "Memoria del proyecto").last ?? ""
        #expect(block.count <= 2400)
        #expect(!run.output.contains("\u{1b}"))
        #expect(run.lines.last == "Fin del contexto de Argos.")
    }
}

@Suite("Memoria de proyecto: modelo")
@MainActor
struct ProjectMemoryModelTests {

    static func make() -> (ProjectMemoryModel, MockSSHService, Project) {
        let project = Project(name: "P", path: "/srv/p")
        let service = MockSSHService()
        service.storedProjects = [project]
        return (ProjectMemoryModel(service: service, project: project), service, project)
    }

    @Test("Añadir una nota la guarda en projects.json y deja la copia que lee Claude; borrarla la quita")
    func addAndDelete() async throws {
        let (model, service, project) = Self.make()
        await model.load()
        model.startNew(kind: .build)
        model.editing?.text = "  swift build  "
        await model.saveEditing()
        #expect(model.editing == nil && model.memory.entries.map(\.text) == ["swift build"])
        #expect(service.memoryFiles[project.path] == "[Comando] swift build\n")
        #expect(try ProjectsDocument.parse(String(decoding: try service.storedDocument.encoded(), as: UTF8.self)).allProjectMemory[project.id]?.entries.count == 1)
        await model.delete(model.memory.entries[0])
        #expect(model.memory.entries.isEmpty && service.memoryFiles[project.path] == nil)
    }

    @Test("Una nota vacía o demasiado larga no se guarda")
    func validation() async {
        let (model, service, project) = Self.make()
        await model.load()
        model.startNew()
        model.editing?.text = "   "
        await model.saveEditing()
        #expect(model.memory.entries.isEmpty)
        model.editing?.text = String(repeating: "x", count: MemoryEntry.maxTextLength + 1)
        await model.saveEditing()
        #expect(model.memory.entries.isEmpty && model.errorMessage != nil && service.memoryFiles[project.path] == nil)
    }

    @Test("Las sugerencias salen de las conversaciones; aceptar guarda una trampa y no vuelve a proponerla")
    func suggestions() async {
        let (model, service, _) = Self.make()
        service.transcriptOutput = [
            ProjectStumblesTests.use("1", "make"), ProjectStumblesTests.fail("1", "make: *** No rule to make target 'x'"),
            ProjectStumblesTests.use("2", "make"), ProjectStumblesTests.fail("2", "make: *** No rule to make target 'x'"),
            ProjectStumblesTests.use("3", "go test"), ProjectStumblesTests.fail("3", "FAIL"),
            ProjectStumblesTests.use("4", "go test"), ProjectStumblesTests.fail("4", "FAIL"),
        ].joined(separator: "\n")
        await model.load()
        #expect(model.suggestions.map(\.program).sorted() == ["go test", "make"])
        let make = model.suggestions.first { $0.program == "make" }!
        model.startAccepting(make)
        model.editing?.text += " Regenera con `make gen`."
        await model.saveEditing()
        #expect(model.memory.entries.first?.kind == .trap && model.memory.dismissed == [make.signature])
        #expect(model.suggestions.map(\.program) == ["go test"])
        await model.dismiss(model.suggestions[0])
        #expect(model.suggestions.isEmpty)
        await model.scan()
        #expect(model.suggestions.isEmpty, "lo aceptado y lo descartado no vuelve")
    }

    @Test("Con la memoria en un formato desconocido no se escribe nada")
    func unreadableIsUntouched() async {
        let (model, service, project) = Self.make()
        service.storedDocument = try! ProjectsDocument.parse("""
            {"version":1,"projects":[{"id":"\(project.id.uuidString)","name":"P","path":"/srv/p","createdAt":"2026-01-01T00:00:00Z","memory":[1]}]}
            """)
        await model.load()
        #expect(!model.canAdd)
        model.startNew()
        model.editing?.text = "x"
        await model.saveEditing()
        #expect(model.errorMessage != nil && service.memoryFiles.isEmpty)
    }
}
