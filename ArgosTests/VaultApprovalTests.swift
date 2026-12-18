//
//  VaultApprovalTests.swift
//  ArgosTests
//
//  Aprobaciones: el agente que choca con un secreto «pide aprobación» deja una solicitud
//  que llega con el sondeo; la app concede (firmado) una vez o durante un tiempo, o
//  rechaza. Una concesión escrita a mano no vale. También la bandeja y el modelo de la hoja.
//

import Foundation
import Testing
@testable import Argos

@Suite("Bóveda: aprobaciones y hoja", .serialized)
struct VaultApprovalTests {

    typealias Fixture = VaultScriptTests.Fixture

    static func requests(_ f: Fixture) throws -> [VaultApprovalRequest] {
        let output = try f.transport.run(VaultCommands.pollCommand)
        return VaultApprovalRequest.parse(lines: output.stdout.split(separator: "\n").map(String.init))
    }

    @Test("Pedir, aprobar una vez y volver a necesitar aprobación", arguments: LocalVaultTransport.shells)
    func unaVez(shell: String) async throws {
        let f = try await Fixture(shell: shell, approval: true)
        let use = ["exec", "--env", "P=DB", "--", "sh", "-c", "echo $P"]
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 67)
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 67)
        let pending = try Self.requests(f)
        try #require(pending.count == 1, "los reintentos no se acumulan")
        #expect(pending[0].name == "DB")
        #expect(pending[0].action == "exec")
        #expect(pending[0].isInside(projectPath: "~/proyectos/mi app"))
        #expect(!pending[0].isInside(projectPath: "~/proyectos/mi"))

        try await f.client.approve(pending[0], master: f.master, uses: .once)
        #expect(try Self.requests(f).isEmpty)
        let first = try f.transport.cli(use, cwd: f.project)
        #expect(first.exitCode == 0)
        #expect(first.stdout == "[secret:DB]\n")
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 67, "la concesión de un uso se gasta")
    }

    @Test("Aprobar durante un tiempo vale para varios usos hasta caducar", arguments: LocalVaultTransport.shells)
    func duranteUnTiempo(shell: String) async throws {
        let f = try await Fixture(shell: shell, approval: true)
        let use = ["exec", "--env", "P=DB", "--", "true"]
        _ = try f.transport.cli(use, cwd: f.project)
        let request = try #require(try Self.requests(f).first)
        try await f.client.approve(request, master: f.master, uses: .time, duration: 3600)
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 0)
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 0)
        try await f.client.approve(request, master: f.master, uses: .time, duration: 60, now: Date(timeIntervalSinceNow: -120))
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 67, "caducada")
    }

    @Test("Una concesión falsificada o de otra clave no vale; rechazar borra la solicitud", arguments: LocalVaultTransport.shells)
    func falsificada(shell: String) async throws {
        let f = try await Fixture(shell: shell, approval: true)
        let use = ["exec", "--env", "P=DB", "--", "true"]
        _ = try f.transport.cli(use, cwd: f.project)
        let expires = String(Int(Date().timeIntervalSince1970) + 3600)
        let forged = try f.transport.run(VaultCommands.command("grant", ["DB", expires, "time", String(repeating: "a", count: 64)]))
        #expect(forged.exitCode == 0)
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 67)
        let otherKey = VaultKeys(master: Data(repeating: 4, count: 32))
        let signed = VaultCrypto.grantSignature(keys: otherKey, name: "DB", expiresAt: Int(expires)!, uses: .time)
        _ = try f.transport.run(VaultCommands.grant(name: "DB", expiresAt: Int(expires)!, uses: .time, signature: signed, requestID: nil))
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 67)

        let request = try #require(try Self.requests(f).first)
        try await f.client.deny(request)
        #expect(try Self.requests(f).isEmpty)
        #expect(try await f.client.audit().contains { $0.action == "deny" && $0.name == "DB" })
    }

    @Test func lasSolicitudesMalFormadasSeIgnoran() {
        let lines = [
            "DB.123\tDB\texec\t100\t/srv/app", "x\tDB\texec\t1\t/a", "DB.1\tDB\texec\tno\t/a",
            "a b.1\ta b\texec\t1\t/a", "API.9\tAPI\tpipe\t50\t/srv/con\ttab",
        ]
        let parsed = VaultApprovalRequest.parse(lines: lines)
        #expect(parsed.map(\.id) == ["API.9", "DB.123"])
        #expect(parsed[0].directory == "/srv/con\ttab")
        let request = parsed[1]
        #expect(request.isInside(projectPath: "/srv/app"))
        #expect(request.isInside(projectPath: "/srv/app/"))
        #expect(!request.isInside(projectPath: "/srv/ap"))
    }

    // MARK: - Modelo de la hoja

    @MainActor
    @Test("Crear, cerrar, abrir con la clave del dispositivo y con la frase", arguments: ["/bin/sh"])
    func modeloAbrir(shell: String) async throws {
        let transport = try LocalVaultTransport(shell: shell)
        let keys = MemoryVaultKeyStore()
        var presence = true
        let server = UUID()
        func makeModel() -> VaultSheetModel {
            VaultSheetModel(serverID: server, transport: transport, keyStore: keys, confirmPresence: { _ in presence })
        }
        let model = makeModel()
        await model.load()
        #expect(model.phase == .needsCreation)
        await model.create(passphrase: VaultTestData.passphrase, confirmation: "otra")
        #expect(model.errorMessage != nil && model.phase == .needsCreation)
        await model.create(passphrase: "corta", confirmation: "corta")
        #expect(model.phase == .needsCreation)
        // (la frase real usa 600 000 iteraciones: aquí se prueba con ella una sola vez)
        await model.create(passphrase: VaultTestData.passphrase, confirmation: VaultTestData.passphrase)
        #expect(model.phase == .ready)
        #expect(model.isServerUnlocked, "crearla la deja desbloqueada para los agentes: \(model.lockState) \(model.errorMessage ?? "")")
        #expect(keys.master(for: server) != nil)
        model.close()

        let reopened = makeModel()
        await reopened.load()
        #expect(reopened.phase == .needsKey(hasDeviceKey: true))
        presence = false
        await reopened.openWithDeviceKey()
        #expect(reopened.phase == .needsKey(hasDeviceKey: true), "sin Touch ID no se abre")
        presence = true
        await reopened.openWithDeviceKey()
        #expect(reopened.phase == .ready)

        reopened.forgetDeviceKey()
        #expect(keys.master(for: server) == nil)
        #expect(reopened.phase == .needsKey(hasDeviceKey: false))
        await reopened.open(passphrase: "no es la frase", remember: true)
        #expect(reopened.errorMessage == VaultError.wrongPassphrase.errorDescription)
        await reopened.open(passphrase: VaultTestData.passphrase, remember: false)
        #expect(reopened.phase == .ready)
        #expect(keys.master(for: server) == nil, "sin recordar no se guarda")
    }

    @MainActor
    @Test("Guardar, editar solo la meta, ver con confirmación, borrar y bloquear", arguments: LocalVaultTransport.shells)
    func modeloSecretos(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let keys = MemoryVaultKeyStore()
        try keys.setMaster(f.master, for: UUID())
        let server = UUID()
        try keys.setMaster(f.master, for: server)
        var presence = true
        let model = VaultSheetModel(serverID: server, transport: f.transport, keyStore: keys, confirmPresence: { _ in presence })
        await model.load()
        await model.openWithDeviceKey()
        #expect(model.secrets.map(\.name) == ["DB", "TOKEN"])

        var draft = VaultSecretDraft.new()
        draft.name = "NUEVO"
        #expect(draft.problem != nil, "sin valor no se guarda")
        draft.value = VaultSheetModel.generateValue(length: 24)
        #expect(draft.value.count == 24)
        draft.isGlobal = false
        #expect(draft.problem != nil, "por proyecto, sin proyectos no")
        draft.projects = ["~/proyectos/mi app"]
        draft.requiresApproval = true
        #expect(await model.save(draft))
        let saved = try #require(model.secrets.first { $0.name == "NUEVO" })
        #expect(saved.meta.requiresApproval)
        #expect(saved.meta.createdBy == "user")

        var edit = VaultSecretDraft.editing(saved)
        edit.isGlobal = true
        edit.requiresApproval = false
        #expect(await model.save(edit))
        #expect(model.secrets.first { $0.name == "NUEVO" }?.meta.scope == .global)
        #expect(await model.reveal("NUEVO") == draft.value, "editar la meta conserva el valor")
        presence = false
        #expect(await model.reveal("NUEVO") == nil)

        await model.delete("NUEVO")
        #expect(!model.secrets.contains { $0.name == "NUEVO" })
        await model.lockServer()
        #expect(!model.isServerUnlocked)
        await model.unlockServer(hours: 1)
        let until = try #require(model.serverUnlockedUntil)
        #expect(abs(until.timeIntervalSinceNow - 3600) < 120)
        #expect(!model.audit.isEmpty)
    }

    @MainActor
    @Test("Aprobar desde la bandeja exige la clave del dispositivo y confirmación", arguments: ["/bin/sh"])
    func aprobarDesdeLaBandeja(shell: String) async throws {
        let f = try await Fixture(shell: shell, approval: true)
        _ = try f.transport.cli(["exec", "--env", "P=DB", "--", "true"], cwd: f.project)
        let request = try #require(try Self.requests(f).first)
        let keys = MemoryVaultKeyStore()
        let server = UUID()
        await #expect(throws: VaultError.noDeviceKey) {
            try await VaultApprovalAction.approve(request, serverID: server, transport: f.transport, choice: .once,
                                                  keyStore: keys, confirmPresence: { _ in true })
        }
        try keys.setMaster(f.master, for: server)
        await #expect(throws: VaultError.presenceDenied) {
            try await VaultApprovalAction.approve(request, serverID: server, transport: f.transport, choice: .once,
                                                  keyStore: keys, confirmPresence: { _ in false })
        }
        try await VaultApprovalAction.approve(request, serverID: server, transport: f.transport, choice: .once,
                                              keyStore: keys, confirmPresence: { _ in true })
        #expect(try f.transport.cli(["exec", "--env", "P=DB", "--", "true"], cwd: f.project).exitCode == 0)
    }

    @MainActor
    @Test("Una clave recordada de una bóveda anterior se olvida", arguments: ["/bin/sh"])
    func claveAntigua(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let keys = MemoryVaultKeyStore()
        let server = UUID()
        try keys.setMaster(Data(repeating: 1, count: 32), for: server)
        let model = VaultSheetModel(serverID: server, transport: f.transport, keyStore: keys, confirmPresence: { _ in true })
        await model.load()
        #expect(model.phase == .needsKey(hasDeviceKey: false))
        #expect(keys.master(for: server) == nil)
        let unavailable = VaultSheetModel(serverID: server, transport: nil, keyStore: keys, confirmPresence: { _ in true })
        await unavailable.load()
        #expect(unavailable.phase == .unavailable(VaultError.unavailable.errorDescription ?? ""))
    }

    @MainActor
    @Test("La hoja muestra las solicitudes y las aprueba o rechaza", arguments: ["/bin/sh"])
    func modeloSolicitudes(shell: String) async throws {
        let f = try await Fixture(shell: shell, approval: true)
        let use = ["exec", "--env", "P=DB", "--", "true"]
        _ = try f.transport.cli(use, cwd: f.project)
        let keys = MemoryVaultKeyStore()
        let server = UUID()
        try keys.setMaster(f.master, for: server)
        var presence = false
        let model = VaultSheetModel(serverID: server, transport: f.transport, keyStore: keys, confirmPresence: { _ in presence })
        await model.load()
        presence = true
        await model.openWithDeviceKey()
        let request = try #require(model.requests.first)
        presence = false
        await model.approve(request, choice: .once)
        #expect(model.requests.count == 1, "sin confirmar no se concede")
        presence = true
        await model.approve(request, choice: .once)
        #expect(model.requests.isEmpty)
        #expect(try f.transport.cli(use, cwd: f.project).exitCode == 0)
        _ = try f.transport.cli(use, cwd: f.project)
        await model.refresh()
        let again = try #require(model.requests.first)
        await model.deny(again)
        #expect(model.requests.isEmpty)
    }

    @MainActor
    @Test("Insertar secreto: nombres, confirmación y bytes a teclear", arguments: ["/bin/sh"])
    func insertar(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let keys = MemoryVaultKeyStore()
        let server = UUID()
        var presence = true
        let model = VaultInsertModel(serverID: server, transport: f.transport, keyStore: keys, confirmPresence: { _ in presence })
        await model.load()
        #expect(model.phase == .unavailable(VaultError.noDeviceKey.errorDescription ?? ""), "sin clave en el dispositivo")
        try keys.setMaster(f.master, for: server)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.names == ["DB", "TOKEN"])
        #expect(await model.value(of: "TOKEN") == "tok-abcdef-123456")
        presence = false
        #expect(await model.value(of: "TOKEN") == nil)
        #expect(VaultInsertModel.keystrokes(for: "ab", pressReturn: true) == [97, 98, 13])
        #expect(VaultInsertModel.keystrokes(for: "ab", pressReturn: false) == [97, 98])
        let stale = VaultInsertModel(serverID: UUID(), transport: f.transport, keyStore: keys, confirmPresence: { _ in true })
        try keys.setMaster(Data(repeating: 2, count: 32), for: stale.serverID)
        await stale.load()
        #expect(stale.phase == .unavailable(VaultError.noDeviceKey.errorDescription ?? ""), "clave de otra bóveda")
    }
}
