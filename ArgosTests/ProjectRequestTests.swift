//
//  ProjectRequestTests.swift
//  ArgosTests
//
//  Claude pide crear proyectos (`argos project create`): el script del servidor, el
//  parser de solicitudes y la aceptación (solo crea algo si el usuario acepta).
//

import Foundation
import Testing
@testable import Argos

@Suite("Solicitudes de Claude: crear proyectos")
struct ProjectRequestTests {

    /// Instala el script en un HOME temporal y lo ejecuta.
    private func withHome(_ body: (URL, _ run: (String) throws -> LocalShell.Result) throws -> Void) throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        #expect(try LocalShell.run(ArgosToolFiles.installCommand, home: home).exitCode == 0)
        let tool = "'\(home.path)/.claude/skills/argos/argos'"
        try body(home) { try LocalShell.run("sh \(tool) \($0)", home: home) }
    }

    @Test("Instala el script y la skill una sola vez (idempotente)")
    func install() throws {
        try withHome { home, _ in
            let skill = home.appendingPathComponent(".claude/skills/argos/SKILL.md")
            #expect(try String(contentsOf: skill, encoding: .utf8).contains(ArgosToolFiles.toolVersion))
            let marker = home.appendingPathComponent(".claude/skills/argos/argos")
            let before = try FileManager.default.attributesOfItem(atPath: marker.path)[.modificationDate] as? Date
            #expect(try LocalShell.run(ArgosToolFiles.installCommand, home: home).exitCode == 0)
            #expect(try FileManager.default.attributesOfItem(atPath: marker.path)[.modificationDate] as? Date == before)
        }
    }

    @Test("`project create` deja una solicitud que el sondeo lee; no toca projects.json")
    func createRequest() throws {
        try withHome { home, run in
            let result = try run("project create 'Mi tienda' --group tienda --git")
            #expect(result.exitCode == 0)
            #expect(result.stdout.contains("Pedido enviado"))
            let poll = try LocalShell.run(ArgosToolFiles.listRequestsCommand, home: home)
            let requests = ProjectCreationRequestRules.parse(lines: poll.stdout.components(separatedBy: "\n"))
            #expect(requests.count == 1)
            #expect(requests[0].name == "Mi tienda" && requests[0].group == "tienda" && requests[0].initGit)
            #expect(requests[0].path == "\(home.path)/Mi-tienda")
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/argos/projects.json").path))
            #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("Mi-tienda").path))
            #expect(try run("requests").stdout.contains("Mi tienda"))
        }
    }

    @Test("Rutas relativas y ~ cuelgan del HOME; fuera de él o con '..' se rechaza")
    func paths() throws {
        try withHome { home, run in
            #expect(try run("project create a --path 'dev/a'").exitCode == 0)
            #expect(try run("project create b --path '~/dev/b'").exitCode == 0)
            for bad in ["/etc/cron.d/x", "../x", "dev/../../x", "/tmp/x"] {
                #expect(try run("project create c --path '\(bad)'").exitCode == 2, "\(bad)")
            }
            let poll = try LocalShell.run(ArgosToolFiles.listRequestsCommand, home: home)
            let paths = Set(ProjectCreationRequestRules.parse(lines: poll.stdout.components(separatedBy: "\n")).map(\.path))
            #expect(paths == ["\(home.path)/dev/a", "\(home.path)/dev/b"])
        }
    }

    @Test("Nombres inválidos y opciones desconocidas no dejan solicitud")
    func invalid() throws {
        try withHome { home, run in
            for args in ["project create", "project create 'a/b'", "project create 'a:b'", "project create '-x'",
                         "project create x --nope", "project create x y", "project", "nada"] {
                #expect(try run(args).exitCode == 2, "\(args)")
            }
            let poll = try LocalShell.run(ArgosToolFiles.listRequestsCommand, home: home)
            #expect(ProjectCreationRequestRules.parse(lines: poll.stdout.components(separatedBy: "\n")).isEmpty)
        }
    }

    @Test("El parser descarta lo caducado, lo mal formado y las rutas peligrosas")
    func parser() {
        let lines = [
            "1000",
            "abc\t990\t1\tg\tBueno\t/home/u/bueno",
            "old\t100\t0\t\tViejo\t/home/u/viejo",
            "../x\t990\t0\t\tId malo\t/home/u/x",
            "d1\t990\t0\t\tDots\t/home/u/../etc",
            "d2\t990\t0\t\tRelativa\thome/u/x",
            "d3\t990\t0\t\t\t/home/u/sinnombre",
            "d4\t990\t0\t\tCorta",
            "d5\t990\t0\t\tCtrl\t/home/u/a\u{7}b",
        ]
        let requests = ProjectCreationRequestRules.parse(lines: lines)
        #expect(requests.map(\.id) == ["abc"])
        #expect(requests[0].ageSeconds == 10 && requests[0].group == "g" && requests[0].initGit)
    }

    @Test("Crear la carpeta: respeta lo que ya existe y no pisa archivos")
    func prepareFolder() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let folder = home.appendingPathComponent("a b/'q'").path
        let ok = try LocalShell.run(ArgosToolFiles.prepareFolderCommand(path: folder, initGit: true), home: home)
        #expect(ok.stdout.contains(ArgosToolFiles.folderReadyMarker))
        #expect(FileManager.default.fileExists(atPath: folder + "/.git"))
        // Repetir no falla y no rehace nada.
        let again = try LocalShell.run(ArgosToolFiles.prepareFolderCommand(path: folder, initGit: true), home: home)
        #expect(again.stdout.contains(ArgosToolFiles.folderReadyMarker))
        let file = home.appendingPathComponent("archivo").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        let clash = try LocalShell.run(ArgosToolFiles.prepareFolderCommand(path: file, initGit: false), home: home)
        #expect(clash.exitCode == 3 && !clash.stdout.contains(ArgosToolFiles.folderReadyMarker))
    }

    @Test("dismissCommand valida el id (va en una ruta)")
    func dismiss() {
        #expect(ArgosToolFiles.dismissCommand(id: "123456") != nil)
        #expect(ArgosToolFiles.dismissCommand(id: "../../x") == nil)
        #expect(ArgosToolFiles.dismissCommand(id: "") == nil)
    }

    @MainActor
    @Test("Aceptar crea la carpeta y el proyecto y retira la solicitud; rechazar solo la retira")
    func acceptAndDecline() async {
        let mock = MockSSHService()
        mock.agentScriptOutput = { $0.contains("ARGOS_FOLDER_READY") ? "ARGOS_FOLDER_READY\n" : "" }
        let vm = SessionsViewModel(service: mock)
        let request = ProjectCreationRequest(id: "r1", name: "Nuevo", group: nil, path: "/home/u/nuevo", initGit: false, ageSeconds: 3)
        let other = ProjectCreationRequest(id: "r2", name: "Otro", group: nil, path: "/home/u/otro", initGit: false, ageSeconds: 9)
        vm.absorbProjectRequests([request, other])
        #expect(vm.currentProjectRequest == request)

        #expect(await vm.acceptProjectRequest(request) == nil)
        #expect(vm.projects.contains { $0.name == "Nuevo" && $0.path == "/home/u/nuevo" })
        #expect(vm.currentProjectRequest == other)
        #expect(mock.agentScripts.contains { $0.contains("rm -f") && $0.contains("r1.req") })

        await vm.declineProjectRequest(other)
        #expect(vm.currentProjectRequest == nil)
        #expect(!vm.projects.contains { $0.name == "Otro" })
        // Aunque el servidor tarde en borrarla, no vuelve a mostrarse.
        vm.absorbProjectRequests([other])
        #expect(vm.currentProjectRequest == nil)
    }

    @MainActor
    @Test("Un nombre duplicado o inválido no crea nada y la solicitud sigue pendiente")
    func rejectedRequests() async {
        let mock = MockSSHService()
        mock.agentScriptOutput = { _ in "ARGOS_FOLDER_READY\n" }
        let vm = SessionsViewModel(service: mock)
        _ = await vm.acceptProjectRequest(.init(id: "a", name: "Dup", group: nil, path: "/home/u/dup", initGit: false, ageSeconds: 0))
        let dup = ProjectCreationRequest(id: "b", name: "Dup", group: nil, path: "/home/u/dup2", initGit: false, ageSeconds: 0)
        vm.absorbProjectRequests([dup])
        let before = mock.agentScripts.count
        #expect(await vm.acceptProjectRequest(dup) != nil)
        #expect(mock.agentScripts.count == before)
        #expect(vm.currentProjectRequest == dup)
        #expect(vm.projects.filter { $0.name == "Dup" }.count == 1)
    }
}
