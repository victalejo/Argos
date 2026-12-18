//
//  VaultGrantsTests.swift
//  ArgosTests
//
//  Fase 6d: aprobar durante 30 días, ver qué concesiones siguen activas y retirarlas antes de
//  tiempo (contra el script real de la bóveda), y el filtro de la pestaña Secretos de un proyecto.
//

import Foundation
import Testing
@testable import Argos

@Suite("Bóveda: concesiones activas y Secretos por proyecto", .serialized)
struct VaultGrantsTests {

    typealias Fixture = VaultScriptTests.Fixture

    @Test("Una vez, 1 hora y 30 días: usos y duración de cada opción")
    func choices() {
        #expect(VaultGrantChoice.allCases == [.once, .hour, .month])
        #expect(VaultGrantChoice.once.uses == .once)
        #expect(VaultGrantChoice.once.duration == VaultGrantUses.onceValidity)
        #expect(VaultGrantChoice.hour.uses == .time && VaultGrantChoice.hour.duration == 3600)
        #expect(VaultGrantChoice.month.uses == .time && VaultGrantChoice.month.duration == 30 * 24 * 3600)
    }

    @MainActor
    @Test("Aprobar 30 días: la concesión aparece con su caducidad, vale y al retirarla vuelve a pedir aprobación",
          arguments: LocalVaultTransport.shells)
    func thirtyDaysAndRevoke(shell: String) async throws {
        let f = try await Fixture(shell: shell, approval: true)
        let use = ["exec", "--env", "P=DB", "--", "true"]
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 67)
        let keys = MemoryVaultKeyStore()
        let server = UUID()
        try keys.setMaster(f.master, for: server)
        let model = VaultSheetModel(serverID: server, transport: f.transport, keyStore: keys, confirmPresence: { _ in true })
        await model.load()
        await model.openWithDeviceKey()
        let request = try #require(model.requests.first)
        #expect(model.grants.isEmpty)
        await model.approve(request, choice: .month)
        #expect(model.errorMessage == nil)
        let grant = try #require(model.grant(for: "DB"))
        #expect(grant.uses == .time)
        let days = grant.expires.timeIntervalSinceNow / 86400
        #expect(days > 29.9 && days <= 30)
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 0)
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 0, "vale para varios usos")

        await model.revokeGrant(grant)
        #expect(model.errorMessage == nil)
        #expect(model.grant(for: "DB") == nil)
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 67, "retirada: vuelve a pedir aprobación")
    }

    @Test("La lista solo trae nombre, caducidad y usos; ignora caducadas, temporales, enlaces y nombres raros",
          arguments: LocalVaultTransport.shells)
    func listing(shell: String) throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let grants = home.appendingPathComponent("\(VaultScript.directory)/grants", isDirectory: true)
        try FileManager.default.createDirectory(at: grants, withIntermediateDirectories: true)
        let future = Int(Date().timeIntervalSince1970) + 3600
        func write(_ name: String, _ body: String) throws {
            try body.write(to: grants.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write("DB", "expires=\(future)\nuses=time\nmac=\(String(repeating: "a", count: 64))\n")
        try write("TOKEN", "expires=\(future)\nuses=once\nmac=\(String(repeating: "b", count: 64))\n")
        try write("OLD", "expires=100\nuses=time\nmac=c\n")
        try write("DB.tmp", "expires=\(future)\nuses=time\n")
        try write("bad-name", "expires=\(future)\nuses=time\n")
        try FileManager.default.createSymbolicLink(at: grants.appendingPathComponent("LINK"),
                                                   withDestinationURL: grants.appendingPathComponent("DB"))

        let result = try LocalShell.run(VaultGrants.listCommand.replacingOccurrences(of: "sh -c ", with: "\(shell) -c "), home: home)
        #expect(!result.stdout.contains("mac"), "la firma no sale")
        let list = try #require(VaultGrants.parse(result.stdout))
        #expect(list.map(\.name) == ["DB", "TOKEN"])
        #expect(list[0].uses == .time && list[1].uses == .once)
        #expect(list[1].label == "1 uso")
        #expect(VaultGrants.parse("ARGOS_VAULT_GRANT DB \(future) time\n") == nil, "cortada")
        #expect(VaultGrants.parse("ARGOS_VAULT_GRANTS_END\n") == [])

        let empty = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(empty) }
        #expect(VaultGrants.parse(try LocalShell.run(VaultGrants.listCommand, home: empty).stdout) == [], "sin carpeta")
    }

    @Test("Retirar solo acepta nombres de secreto válidos")
    func revokeCommand() throws {
        #expect(VaultGrants.revokeCommand(name: "../vault.json") == nil)
        #expect(VaultGrants.revokeCommand(name: "A B") == nil)
        let command = try #require(VaultGrants.revokeCommand(name: "DB_URL"))
        #expect(command.contains("/grants/DB_URL\""))
    }

    @Test("Secretos de un proyecto: globales y los de su carpeta; solicitudes y usos desde dentro")
    func projectFilter() {
        let filter = VaultProjectFilter(name: "Mi app", path: "~/proyectos/mi app/")
        func secret(_ scope: VaultScope) -> VaultSecretSummary {
            VaultSecretSummary(name: "S", meta: VaultSecretMeta(scope: scope, createdAt: 0))
        }
        #expect(filter.includes(secret(.global)))
        #expect(filter.includes(secret(.projects(["~/proyectos/mi app"]))))
        #expect(!filter.includes(secret(.projects(["~/proyectos/otra"]))))
        #expect(!filter.includes(secret(.projects([]))))

        func entry(_ directory: String) -> VaultAuditEntry {
            VaultAuditEntry(timestamp: 0, action: "exec", name: "S", result: "ok", directory: directory)
        }
        #expect(filter.includes(entry("/home/ana/proyectos/mi app")))
        #expect(filter.includes(entry("/home/ana/proyectos/mi app/src")))
        #expect(!filter.includes(entry("/home/ana/proyectos/mi apple")))
        #expect(VaultProjectFilter.isInside(directory: "/srv/web/api", projectPath: "/srv/web"))
        #expect(!VaultProjectFilter.isInside(directory: "/srv/website", projectPath: "/srv/web"))
    }
}
