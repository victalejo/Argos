//
//  ArgosRequestTests.swift
//  ArgosTests
//
//  Claude le pide cosas a Argos (`argos …`): el script del servidor, el parser de peticiones
//  y su aplicación (solo se hace algo si el usuario acepta).
//

import Foundation
import Testing
@testable import Argos

@Suite("Peticiones de Claude a Argos")
struct ArgosRequestTests {

    private func lines(_ text: String) -> [String] { text.components(separatedBy: "\n") }

    /// Instala el script en un HOME temporal y lo ejecuta.
    private func withHome(
        _ body: (URL, _ run: (String) throws -> LocalShell.Result, _ pending: () throws -> [ArgosRequest]) throws -> Void
    ) throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        #expect(try LocalShell.run(ArgosToolFiles.installCommand, home: home).exitCode == 0)
        let tool = "'\(home.path)/.claude/skills/argos/argos'"
        try body(
            home,
            { try LocalShell.run("sh \(tool) \($0)", home: home) },
            { ArgosRequestRules.parse(lines: lines(try LocalShell.run(ArgosToolFiles.listRequestsCommand, home: home).stdout)) }
        )
    }

    @Test("Instala el script y la skill una sola vez (idempotente)")
    func install() throws {
        try withHome { home, _, _ in
            let skill = home.appendingPathComponent(".claude/skills/argos/SKILL.md")
            #expect(try String(contentsOf: skill, encoding: .utf8).contains(ArgosToolFiles.toolVersion))
            let marker = home.appendingPathComponent(".claude/skills/argos/argos")
            let before = try FileManager.default.attributesOfItem(atPath: marker.path)[.modificationDate] as? Date
            #expect(try LocalShell.run(ArgosToolFiles.installCommand, home: home).exitCode == 0)
            #expect(try FileManager.default.attributesOfItem(atPath: marker.path)[.modificationDate] as? Date == before)
        }
    }

    @Test("`project create` deja una petición que el sondeo lee; no toca projects.json ni crea la carpeta")
    func createProject() throws {
        try withHome { home, run, pending in
            let result = try run("project create 'Mi tienda' --group tienda --git")
            #expect(result.exitCode == 0 && result.stdout.contains("Pedido enviado"))
            let requests = try pending()
            #expect(requests.count == 1 && requests[0].kind == .project)
            #expect(requests[0].action == .createProject(name: "Mi tienda", group: "tienda", path: "\(home.path)/Mi-tienda", initGit: true))
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/argos/projects.json").path))
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("Mi-tienda").path))
            #expect(try run("requests").stdout.contains("project"))
        }
    }

    @Test("Rutas relativas y ~ cuelgan del HOME; fuera de él o con '..' se rechaza")
    func paths() throws {
        try withHome { home, run, pending in
            #expect(try run("project create a --path 'dev/a'").exitCode == 0)
            #expect(try run("project create b --path '~/dev/b'").exitCode == 0)
            for bad in ["/etc/cron.d/x", "../x", "dev/../../x", "/tmp/x"] {
                #expect(try run("project create c --path '\(bad)'").exitCode == 2, "\(bad)")
            }
            let paths: Set<String> = Set(try pending().compactMap {
                if case .createProject(_, _, let path, _) = $0.action { return path }
                return nil
            })
            #expect(paths == ["\(home.path)/dev/a", "\(home.path)/dev/b"])
        }
    }

    @Test("`task add` guarda el encargo en base64 (comillas, saltos y acentos intactos) y el proyecto actual por defecto")
    func addTask() throws {
        try withHome { home, run, pending in
            let prompt = "Arregla el test \"pagos\"\nluego `make test` y 'cierra' ñandú $HOME"
            let tool = "'\(home.path)/.claude/skills/argos/argos'"
            let projectDir = home.appendingPathComponent("api")
            try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
            let stdin = home.appendingPathComponent("prompt.txt")
            try Data(prompt.utf8).write(to: stdin)
            let viaStdin = try LocalShell.run("sh \(tool) task add - --commit < '\(stdin.path)'", home: home, workingDirectory: projectDir)
            #expect(viaStdin.exitCode == 0)
            let named = try run("task add 'otra cosa' --project api")
            #expect(named.exitCode == 0)
            let requests = try pending()
            #expect(requests.count == 2)
            let texts = requests.compactMap { r -> (String, String, Bool)? in
                if case .enqueueTask(let ref, let text, let commit) = r.action { return (ref, text, commit) }
                return nil
            }
            #expect(texts.contains { $0.0.hasSuffix(projectDir.path) && $0.1 == prompt && $0.2 })
            #expect(texts.contains { $0.0 == "api" && $0.1 == "otra cosa" && !$0.2 })
            #expect(try run("task add \"$(head -c 2500 /dev/zero | tr '\\0' x)\"").exitCode == 2)
        }
    }

    @Test("`memory add` valida tipo y longitud; `open` usa el proyecto indicado")
    func memoryAndOpen() throws {
        try withHome { _, run, pending in
            #expect(try run("memory add trap 'Los tests necesitan DB_URL' --project api").exitCode == 0)
            #expect(try run("memory add nada 'x'").exitCode == 2)
            #expect(try run("memory add build").exitCode == 2)
            #expect(try run("memory add build \"$(head -c 600 /dev/zero | tr '\\0' x)\"").exitCode == 2)
            #expect(try run("open --project api").exitCode == 0)
            let actions = try pending().map(\.action)
            #expect(actions.contains(.addMemory(reference: "api", kind: .trap, text: "Los tests necesitan DB_URL")))
            #expect(actions.contains(.openProject(reference: "api")))
            #expect(actions.count == 2)
        }
    }

    @Test("Nombres inválidos y opciones desconocidas no dejan petición")
    func invalid() throws {
        try withHome { _, run, pending in
            let all = ["project create", "project create 'a/b'", "project create 'a:b'", "project create '-x'",
                       "project create x --nope", "project create x y", "project", "nada", "task add", "task", "open --x"]
            let codes = try all.map { try run($0).exitCode }
            #expect(codes.allSatisfy { $0 == 2 })
            let left = try pending()
            #expect(left.isEmpty)
        }
    }

    @Test("El parser descarta lo caducado, lo mal formado y lo peligroso")
    func parser() {
        func b64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
        let good = [
            "1000",
            "project\tabc\t990\t1\tg\tBueno\t/home/u/bueno",
            "task\tt1\t980\t1\t/home/u/api\t\(b64("haz esto"))",
            "memory\tm1\t985\tbuild\tapi\t\(b64("make test"))",
            "open\to1\t995\tapi",
        ]
        let bad = [
            "project\told\t100\t0\t\tViejo\t/home/u/viejo",
            "project\t../x\t990\t0\t\tId malo\t/home/u/x",
            "project\td1\t990\t0\t\tDots\t/home/u/../etc",
            "project\td2\t990\t0\t\tRelativa\thome/u/x",
            "project\td3\t990\t0\t\t\t/home/u/sinnombre",
            "project\td4\t990\t0\t\tCorta",
            "project\td5\t990\t0\t\tCtrl\t/home/u/a\u{7}b",
            "otro\tx\t990\tcosas",
            "task\tt2\t990\t0\tapi\tno-es-base64!!",
            "task\tt3\t990\t0\tapi\t\(b64("   "))",
            "task\tt4\t990\t0\tapi\t\(b64(String(repeating: "x", count: 2001)))",
            "memory\tm2\t990\tmala\tapi\t\(b64("x"))",
            "memory\tm3\t990\tbuild\tapi\t\(b64("dos\nlíneas"))",
            "memory\tm4\t990\tbuild\tapi\t\(b64(String(repeating: "x", count: 501)))",
            "open\to2\t990\t",
        ]
        let requests = ArgosRequestRules.parse(lines: good + bad)
        #expect(requests.map(\.id) == ["task/t1", "memory/m1", "project/abc", "open/o1"])
        #expect(requests[0].ageSeconds == 20)
    }

    @Test("Se leen como mucho 20 peticiones por vuelta")
    func limit() {
        let many = ["1000"] + (0..<50).map { "open\to\($0)\t\(900 + $0)\tapi" }
        #expect(ArgosRequestRules.parse(lines: many).count == ArgosRequestRules.maxPending)
    }

    @Test("El proyecto se busca por carpeta (el más específico) o por nombre único")
    func resolve() {
        let api = Project(name: "Api", path: "/home/u/api")
        let sub = Project(name: "Api web", path: "/home/u/api/web")
        let twinA = Project(name: "Gemelo", group: "a", path: "/home/u/g1")
        let twinB = Project(name: "Gemelo", group: "b", path: "/home/u/g2")
        let all = [api, sub, twinA, twinB]
        #expect(ArgosRequestRules.resolve("/home/u/api/src", in: all) == api)
        #expect(ArgosRequestRules.resolve("/home/u/api/web/x/", in: all) == sub)
        #expect(ArgosRequestRules.resolve("/home/u/apix", in: all) == nil)
        #expect(ArgosRequestRules.resolve("api", in: all) == api)
        #expect(ArgosRequestRules.resolve("API WEB", in: all) == sub)
        #expect(ArgosRequestRules.resolve("Gemelo", in: all) == nil)   // ambiguo
        #expect(ArgosRequestRules.resolve("a/Gemelo", in: all) == twinA)
        #expect(ArgosRequestRules.resolve("nada", in: all) == nil)
    }

    @Test("Crear la carpeta: respeta lo que ya existe y no pisa archivos")
    func prepareFolder() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let folder = home.appendingPathComponent("a b/'q'").path
        let ok = try LocalShell.run(ArgosToolFiles.prepareFolderCommand(path: folder, initGit: true), home: home)
        #expect(ok.stdout.contains(ArgosToolFiles.folderReadyMarker))
        #expect(FileManager.default.fileExists(atPath: folder + "/.git"))
        let again = try LocalShell.run(ArgosToolFiles.prepareFolderCommand(path: folder, initGit: true), home: home)
        #expect(again.stdout.contains(ArgosToolFiles.folderReadyMarker))
        let file = home.appendingPathComponent("archivo").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        let clash = try LocalShell.run(ArgosToolFiles.prepareFolderCommand(path: file, initGit: false), home: home)
        #expect(clash.exitCode == 3 && !clash.stdout.contains(ArgosToolFiles.folderReadyMarker))
    }

    @Test("dismissCommand valida el id (va en una ruta)")
    func dismiss() {
        #expect(ArgosToolFiles.dismissCommand(kind: .task, id: "123456")?.contains("requests/task/123456.req") == true)
        #expect(ArgosToolFiles.dismissCommand(kind: .open, id: "../../x") == nil)
        #expect(ArgosToolFiles.dismissCommand(kind: .open, id: "") == nil)
    }

    // MARK: - Aplicar

    private func request(_ kind: ArgosRequest.Kind, _ id: String, _ action: ArgosRequest.Action) -> ArgosRequest {
        ArgosRequest(fileID: id, kind: kind, action: action, ageSeconds: 1)
    }

    @MainActor
    @Test("Aceptar crear un proyecto: carpeta + proyecto + retirada; rechazar solo retira")
    func acceptCreateProject() async {
        let mock = MockSSHService()
        mock.agentScriptOutput = { $0.contains("ARGOS_FOLDER_READY") ? "ARGOS_FOLDER_READY\n" : "" }
        let vm = SessionsViewModel(service: mock)
        let nuevo = request(.project, "r1", .createProject(name: "Nuevo", group: nil, path: "/home/u/nuevo", initGit: false))
        let otro = request(.project, "r2", .createProject(name: "Otro", group: nil, path: "/home/u/otro", initGit: false))
        vm.absorbArgosRequests([nuevo, otro])
        #expect(vm.currentArgosRequest == nuevo)

        #expect(await vm.accept(nuevo, serverID: UUID()) == .done)
        #expect(vm.projects.contains { $0.name == "Nuevo" && $0.path == "/home/u/nuevo" })
        #expect(vm.currentArgosRequest == otro)
        #expect(mock.agentScripts.contains { $0.contains("rm -f") && $0.contains("requests/project/r1.req") })

        await vm.decline(otro)
        #expect(vm.currentArgosRequest == nil && !vm.projects.contains { $0.name == "Otro" })
        vm.absorbArgosRequests([otro])   // el servidor tarda en borrarla: no vuelve a salir
        #expect(vm.currentArgosRequest == nil)
    }

    @MainActor
    @Test("Un nombre duplicado no crea nada y la petición sigue pendiente")
    func duplicateProject() async {
        let mock = MockSSHService()
        mock.agentScriptOutput = { _ in "ARGOS_FOLDER_READY\n" }
        let vm = SessionsViewModel(service: mock)
        _ = await vm.accept(request(.project, "a", .createProject(name: "Dup", group: nil, path: "/home/u/dup", initGit: false)), serverID: UUID())
        let dup = request(.project, "b", .createProject(name: "Dup", group: nil, path: "/home/u/dup2", initGit: false))
        vm.absorbArgosRequests([dup])
        let before = mock.agentScripts.count
        guard case .failed = await vm.accept(dup, serverID: UUID()) else { Issue.record("debía fallar"); return }
        #expect(mock.agentScripts.count == before && vm.currentArgosRequest == dup)
    }

    @MainActor
    @Test("Encolar un encargo en un proyecto: va a un agente aparte, con origen «claude»")
    func acceptTask() async throws {
        let mock = MockSSHService()
        let vm = SessionsViewModel(service: mock)
        try await vm.saveProject(Project(name: "Api", path: "/home/u/api"))
        let task = request(.task, "t1", .enqueueTask(reference: "/home/u/api/src", prompt: "Arregla el test", commit: true))
        vm.absorbArgosRequests([task])
        #expect(vm.project(for: task)?.name == "Api")
        #expect(await vm.accept(task, serverID: UUID()) == .done)
        let (sent, projectPath) = try #require(mock.enqueuedTasks.first)
        #expect(sent.prompt == "Arregla el test" && sent.commit && sent.source == "claude")
        #expect(projectPath == "/home/u/api")
        if case .agent = sent.target {} else { Issue.record("debía ir a un agente") }
        #expect(vm.currentArgosRequest == nil)
    }

    @MainActor
    @Test("Anotar en la memoria guarda la nota; abrir devuelve el proyecto; un proyecto desconocido falla")
    func acceptMemoryOpenUnknown() async throws {
        let mock = MockSSHService()
        let vm = SessionsViewModel(service: mock)
        try await vm.saveProject(Project(name: "Api", path: "/home/u/api"))
        let note = request(.memory, "m1", .addMemory(reference: "api", kind: .trap, text: "Necesita DB_URL"))
        #expect(await vm.accept(note, serverID: UUID()) == .done)
        let stored = mock.storedDocument
        let id = try #require(vm.projects.first { $0.name == "Api" }?.id)
        #expect(stored.allProjectMemory[id]?.entries.map(\.text) == ["Necesita DB_URL"])

        let open = request(.open, "o1", .openProject(reference: "Api"))
        guard case .open(let project) = await vm.accept(open, serverID: UUID()) else { Issue.record("debía abrir"); return }
        #expect(project.name == "Api")

        let ghost = request(.task, "t9", .enqueueTask(reference: "fantasma", prompt: "x", commit: false))
        #expect(!ArgosRequestRules.isActionable(ghost, project: vm.project(for: ghost)))
        guard case .failed = await vm.accept(ghost, serverID: UUID()) else { Issue.record("debía fallar"); return }
        #expect(mock.enqueuedTasks.isEmpty)
    }
}
