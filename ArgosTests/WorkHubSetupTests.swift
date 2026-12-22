//
//  WorkHubSetupTests.swift
//  ArgosTests
//
//  Montaje del central del log de trabajo: nombres de nodo, elección de la host key por la
//  huella TOFU (contra `ssh-keygen` real) y el instalador del central, que corre con el usuario
//  y no puede estropear su `authorized_keys`.
//

import Foundation
import Testing
@testable import Argos

@Suite("Log de trabajo: montar el central")
struct WorkHubSetupTests {

    @Test("El nombre de nodo sale del nombre del servidor y es válido para el central")
    func nodeName() {
        #expect(WorkHubSetup.nodeName(for: "dev-pro") == "dev-pro")
        #expect(WorkHubSetup.nodeName(for: "Mi Servidor (prod)") == "Mi-Servidor-prod")
        #expect(WorkHubSetup.nodeName(for: "Víctor ñandú") == "Victor-nandu")
        #expect(WorkHubSetup.nodeName(for: "🚀") == "node")
        #expect(WorkHubSetup.nodeName(for: String(repeating: "a", count: 80)).count == 48)
        for name in ["dev-pro", "Mi Servidor (prod)", "🚀", "--x--"] {
            #expect(WorkHubScript.isValidNode(WorkHubSetup.nodeName(for: name)))
        }
    }

    @Test("Dos servidores con el mismo nombre no comparten nodo")
    func uniqueNodeNames() {
        #expect(WorkHubSetup.nodeNames(for: ["dev", "dev", "prod", "dev"]) == ["dev", "dev-2", "prod", "dev-3"])
    }

    @Test("Solo se fija la host key cuya huella coincide con la que verificó la app")
    func matchingKey() throws {
        let dir = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(dir) }
        let made = try LocalShell.run(
            "ssh-keygen -q -t ed25519 -N '' -f k1 && ssh-keygen -q -t ed25519 -N '' -f k2 && ssh-keygen -lf k1.pub", home: dir
        )
        try #require(made.exitCode == 0, "\(made.stderr)")
        let fingerprint = try #require(made.stdout.split(separator: " ").first { $0.hasPrefix("SHA256:") }).description
        let key1 = try String(contentsOf: dir.appendingPathComponent("k1.pub"), encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " ")
        let key2 = try String(contentsOf: dir.appendingPathComponent("k2.pub"), encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " ")
        let scan = "# hub:22 SSH-2.0-OpenSSH_9.6\n[hub]:2222 \(key2)\n[hub]:2222 \(key1)\n"

        #expect(WorkHubSetup.matchingKey(scanOutput: scan, fingerprint: fingerprint) == key1)
        #expect(WorkHubSetup.matchingKey(scanOutput: "[hub]:2222 \(key2)\n", fingerprint: fingerprint) == nil)
        #expect(WorkHubSetup.matchingKey(scanOutput: "", fingerprint: fingerprint) == nil)
        #expect(WorkHubSetup.matchingKey(scanOutput: "hub ssh-ed25519 %%%\n", fingerprint: fingerprint) == nil)
    }

    @Test("La respuesta del instalador se traduce a un mensaje")
    func installReply() {
        #expect(WorkHubSetup.InstallReply("ARGOS_WORK_HUB_READY\n") == .ready)
        #expect(WorkHubSetup.InstallReply("ARGOS_WORK_HUB_READY").message == nil)
        #expect(WorkHubSetup.InstallReply("ARGOS_WORK_HUB_FAILED keys") == .failed("keys"))
        #expect(WorkHubSetup.InstallReply("ARGOS_WORK_HUB_FAILED keys").message != nil)
        #expect(WorkHubSetup.InstallReply("algo raro") == .failed("algo raro"))
    }

    @Test("La ruta del script sale del HOME del central y solo si es segura")
    func hubPath() {
        #expect(WorkHubSetup.hubPath(home: "/home/victalejo\n") == "/home/victalejo/.config/argos/bin/argos-hub")
        #expect(WorkHubSetup.hubPath(home: "/Users/v/") == "/Users/v/.config/argos/bin/argos-hub")
        #expect(WorkHubSetup.hubPath(home: "/home/mi usuario") == nil)
        #expect(WorkHubSetup.hubPath(home: "/home/x\"; id; \"") == nil)
        #expect(WorkHubSetup.hubPath(home: "") == nil)
        #expect(WorkHubSetup.hubPath(home: "relativo") == nil)
    }

    /// Instala de verdad en un HOME temporal: deja el script, cambia solo las líneas de los
    /// nodos dados y conserva byte a byte las claves del usuario.
    @Test("El instalador conserva las claves del usuario y cambia solo las de los nodos dados")
    func installScript() throws {
        let dir = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(dir) }
        let ssh = dir.appendingPathComponent(".ssh")
        try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
        let keys = ssh.appendingPathComponent("authorized_keys")
        let mine = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMine victor@mac\n# un comentario\n\nfrom=\"10.0.0.1\" ssh-rsa AAAAB3Nz otra\n"
        let oldDev = "restrict,command=\"/usr/local/lib/argos/argos-hub dev\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOld argos-node:dev\n"
        let other = "restrict,command=\"/x/argos-hub otro\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOtro argos-node:otro\n"
        let original = mine + oldDev + other
        try original.write(to: keys, atomically: true, encoding: .utf8)
        let hubPath = dir.path + "/.config/argos/bin/argos-hub"
        let newDev = try #require(WorkHubScript.authorizedKeyLine(
            node: "dev", publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINew", hubPath: hubPath))
        let script = WorkHubSetup.installScript(authorizedKeys: [newDev], nodes: ["dev", "a.b"])
        try script.write(to: dir.appendingPathComponent("setup.sh"), atomically: true, encoding: .utf8)
        #expect(try LocalShell.run("sh -n setup.sh", home: dir).exitCode == 0)

        let run = try LocalShell.run("sh setup.sh", home: dir)

        #expect(run.stdout == "ARGOS_WORK_HUB_READY\n", "\(run.stderr)")
        let after = try String(contentsOf: keys, encoding: .utf8)
        #expect(after == mine + other + newDev + "\n")
        #expect(try String(contentsOf: ssh.appendingPathComponent("authorized_keys.argos-bak"), encoding: .utf8) == original)
        #expect(try String(contentsOf: URL(fileURLWithPath: hubPath), encoding: .utf8) == WorkHubScript.source)
        #expect(FileManager.default.isExecutableFile(atPath: hubPath))
        #expect(FileManager.default.fileExists(atPath: dir.path + "/.config/argos/hub"))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: ssh.path).filter { $0.contains(".argos-") && $0 != "authorized_keys.argos-bak" }
        #expect(leftovers.isEmpty)
        // El '.' de un nodo es literal: «a.b» no se lleva por delante a «axb».
        #expect(script.contains(#"grep -v -e 'argos-node:dev$' -e 'argos-node:a\.b$'"#))
    }

    @Test("Si no puede leer authorized_keys, falla sin tocarlo")
    func installScriptKeepsUnreadableKeys() throws {
        let dir = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(dir) }
        let ssh = dir.appendingPathComponent(".ssh")
        try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true)
        let keys = ssh.appendingPathComponent("authorized_keys")
        try "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMine victor@mac\n".write(to: keys, atomically: true, encoding: .utf8)
        let line = "restrict,command=\"/h/argos-hub dev\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINew argos-node:dev"
        try WorkHubSetup.installScript(authorizedKeys: [line], nodes: ["dev"])
            .write(to: dir.appendingPathComponent("setup.sh"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: keys.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keys.path) }

        let run = try LocalShell.run("sh setup.sh", home: dir)

        #expect(run.stdout == "ARGOS_WORK_HUB_FAILED keys\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keys.path)
        #expect(try String(contentsOf: keys, encoding: .utf8) == "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMine victor@mac\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: ssh.path) == ["authorized_keys"])
    }
}

/// Servidor simulado para el asistente: responde a los comandos de `argos-work`, de
/// `ssh-keyscan` y del instalador del central, y apunta lo que recibe.
private actor ScriptedServer: WorkTransport {
    let nodeKey: String
    let scan: String
    let installReply: String
    private(set) var installScripts: [String] = []
    private(set) var hubSetInputs: [String] = []
    private(set) var hubSetCommands: [String] = []
    private(set) var syncs = 0

    init(nodeKey: String, scan: String, installReply: String = "ARGOS_WORK_HUB_READY\n") {
        self.nodeKey = nodeKey
        self.scan = scan
        self.installReply = installReply
    }

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        if command == WorkHubSetup.homeCommand { return WorkCommandOutput(stdout: "/home/victor\n", stderr: "", exitCode: 0) }
        if command.hasSuffix(" hub-key") { return WorkCommandOutput(stdout: nodeKey + " argos-node:x\n", stderr: "", exitCode: 0) }
        if command.hasPrefix("ssh-keyscan ") { return WorkCommandOutput(stdout: scan, stderr: "", exitCode: 0) }
        if command == WorkScript.syncCommand {
            syncs += 1
            return WorkCommandOutput(stdout: "ARGOS_WORK_SYNCED 0 0 0\n", stderr: "", exitCode: 0)
        }
        return WorkCommandOutput(stdout: "", stderr: "unexpected: \(command)", exitCode: 127)
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        let text = String(decoding: input, as: UTF8.self)
        if command == "sh -s" {
            installScripts.append(text)
            return installReply
        }
        hubSetInputs.append(text)
        hubSetCommands.append(command)
        return "ARGOS_WORK_HUB_SET"
    }
}

@MainActor
@Suite("Log de trabajo: asistente del central")
struct WorkHubSetupModelTests {

    /// Dos claves reales: la del central (con su huella) y otra cualquiera.
    private static func keys() throws -> (hub: String, other: String, fingerprint: String) {
        let dir = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(dir) }
        let made = try LocalShell.run(
            "ssh-keygen -q -t ed25519 -N '' -f h && ssh-keygen -q -t ed25519 -N '' -f o && ssh-keygen -lf h.pub", home: dir
        )
        try #require(made.exitCode == 0, "\(made.stderr)")
        func key(_ name: String) throws -> String {
            try String(contentsOf: dir.appendingPathComponent("\(name).pub"), encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " ")
        }
        let fingerprint = try #require(made.stdout.split(separator: " ").first { $0.hasPrefix("SHA256:") }).description
        return (try key("h"), try key("o"), fingerprint)
    }

    private static let nodeKeyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
    private static let nodeKeyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIC5wZXJtaXNzaW9ucy1mb3ItdGVzdGluZy1vbmx5"

    @Test("Instala el central con su usuario y las claves de todos, y conecta cada nodo con la host key verificada")
    func happyPath() async throws {
        let keys = try Self.keys()
        let scan = "hub \(keys.other)\nhub \(keys.hub)\n"
        let central = ScriptedServer(nodeKey: Self.nodeKeyA, scan: scan)
        let node = ScriptedServer(nodeKey: Self.nodeKeyB, scan: scan)
        let model = WorkHubSetupModel(candidates: [
            WorkHubCandidate(id: UUID(), name: "vic", host: "hub", port: 22, user: "victor", fingerprint: keys.fingerprint, transport: central),
            WorkHubCandidate(id: UUID(), name: "dev pro", host: "dev", port: 22, user: "victor", fingerprint: nil, transport: node),
        ])
        #expect(model.canStart)

        await model.prepare()

        #expect(model.step == .done)
        #expect(model.results.map(\.error) == [nil, nil])
        let scripts = await central.installScripts
        #expect(scripts.count == 1)
        let hub = "restrict,command=\"/home/victor/.config/argos/bin/argos-hub"
        #expect(scripts.first?.contains("\(hub) vic\" ssh-ed25519 \(Self.nodeKeyA.split(separator: " ")[1]) argos-node:vic") == true)
        #expect(scripts.first?.contains("\(hub) dev-pro\" ssh-ed25519 \(Self.nodeKeyB.split(separator: " ")[1]) argos-node:dev-pro") == true)
        #expect(await node.hubSetCommands.first?.hasSuffix(" hub-set 'hub' 22 'victor'") == true)
        #expect(await node.hubSetInputs == [keys.hub + "\n"])
        #expect(await central.hubSetInputs == [keys.hub + "\n"])
        #expect(await node.syncs == 1)
    }

    @Test("Si el central no se instala, no se toca ningún nodo")
    func installFails() async throws {
        let keys = try Self.keys()
        let central = ScriptedServer(nodeKey: Self.nodeKeyA, scan: "hub \(keys.hub)\n", installReply: "ARGOS_WORK_HUB_FAILED keys\n")
        let model = WorkHubSetupModel(candidates: [
            WorkHubCandidate(id: UUID(), name: "vic", host: "hub", port: 22, user: "victor", fingerprint: keys.fingerprint, transport: central),
        ])

        await model.prepare()

        #expect(model.step == .choose)
        #expect(model.error == WorkHubSetup.InstallReply.failed("keys").message)
        #expect(await central.hubSetInputs.isEmpty)
        #expect(await central.syncs == 0)
    }

    @Test("Un nodo que ve otra host key no queda conectado; sin huella del central no se empieza")
    func refusesUnknownHostKey() async throws {
        let keys = try Self.keys()
        let central = ScriptedServer(nodeKey: Self.nodeKeyA, scan: "hub \(keys.hub)\n")
        let impostor = ScriptedServer(nodeKey: Self.nodeKeyB, scan: "hub \(keys.other)\n")
        let model = WorkHubSetupModel(candidates: [
            WorkHubCandidate(id: UUID(), name: "vic", host: "hub", port: 22, user: "victor", fingerprint: keys.fingerprint, transport: central),
            WorkHubCandidate(id: UUID(), name: "b", host: "b", port: 22, user: "victor", fingerprint: nil, transport: impostor),
        ])

        await model.prepare()

        #expect(model.step == .done)
        #expect(model.results.first?.error == nil)
        #expect(model.results.last?.error != nil)
        #expect(await impostor.hubSetInputs.isEmpty)

        let unverified = WorkHubSetupModel(candidates: [
            WorkHubCandidate(id: UUID(), name: "b", host: "b", port: 22, user: "victor", fingerprint: nil, transport: impostor),
        ])
        #expect(!unverified.canStart)
        await unverified.prepare()
        #expect(unverified.error != nil)
        #expect(unverified.step == .choose)
    }
}
