//
//  WorkHubSetupTests.swift
//  ArgosTests
//
//  Montaje del central del log de trabajo: nombres de nodo, elección de la host key por la
//  huella TOFU (contra `ssh-keygen` real) y el script de root.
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

    @Test("La respuesta del script de root se traduce a un mensaje")
    func rootReply() {
        #expect(WorkHubSetup.RootReply("ARGOS_WORK_HUB_READY") == .ready(allowUsers: nil))
        #expect(WorkHubSetup.RootReply("ARGOS_WORK_HUB_READY").message == nil)
        #expect(WorkHubSetup.RootReply("ARGOS_WORK_HUB_READY allowusers victor deploy") == .ready(allowUsers: "victor deploy"))
        #expect(WorkHubSetup.RootReply("ARGOS_WORK_HUB_READY allowusers victor").message?.contains("victor") == true)
        #expect(WorkHubSetup.RootReply("ARGOS_WORK_HUB_FAILED keys") == .failed("keys"))
        #expect(WorkHubSetup.RootReply("ARGOS_WORK_HUB_FAILED keys").message != nil)
        #expect(WorkHubSetup.RootReply("algo raro") == .failed("algo raro"))
    }

    @Test("El script de root es sh válido, se niega sin root y conserva las claves de otros nodos")
    func rootScript() throws {
        let dir = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(dir) }
        let line = "restrict,command=\"/usr/local/lib/argos/argos-hub dev\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIC5w argos-node:dev"
        let script = WorkHubSetup.rootScript(authorizedKeys: [line], nodes: ["dev", "a.b"])
        try script.write(to: dir.appendingPathComponent("setup.sh"), atomically: true, encoding: .utf8)

        let syntax = try LocalShell.run("sh -n setup.sh", home: dir)
        #expect(syntax.exitCode == 0, "\(syntax.stderr)")
        let run = try LocalShell.run("sh setup.sh", home: dir)
        #expect(run.stdout == "ARGOS_WORK_HUB_FAILED root\n")
        #expect(run.exitCode == 1)

        // El central conserva las líneas de otros nodos y cambia las de los dados ('.' literal).
        #expect(script.contains(#"grep -v -e 'argos-node:dev$' -e 'argos-node:a\.b$'"#))
        #expect(script.contains(line))
        #expect(script.contains(WorkHubScript.source))
    }
}

/// Servidor simulado para el asistente: responde a los comandos de `argos-work`, de
/// `ssh-keyscan` y del script de root, y apunta lo que recibe.
private actor ScriptedServer: WorkTransport {
    let nodeKey: String
    let scan: String
    let access: String
    private(set) var rootScripts: [String] = []
    private(set) var hubSetInputs: [String] = []
    private(set) var syncs = 0

    init(nodeKey: String, scan: String, access: String) {
        self.nodeKey = nodeKey
        self.scan = scan
        self.access = access
    }

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        if command == WorkHubSetup.rootAccessCommand { return WorkCommandOutput(stdout: access + "\n", stderr: "", exitCode: 0) }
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
        if command.hasSuffix("sh -s") {
            rootScripts.append(text)
            return "ARGOS_WORK_HUB_READY"
        }
        hubSetInputs.append(text)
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

    @Test("Con sudo: instala el central con las claves de todos y conecta cada nodo con la host key verificada")
    func happyPath() async throws {
        let keys = try Self.keys()
        let scan = "hub \(keys.other)\nhub \(keys.hub)\n"
        let central = ScriptedServer(nodeKey: Self.nodeKeyA, scan: scan, access: "sudo")
        let node = ScriptedServer(nodeKey: Self.nodeKeyB, scan: scan, access: "")
        let model = WorkHubSetupModel(candidates: [
            WorkHubCandidate(id: UUID(), name: "vic", host: "hub", port: 22, fingerprint: keys.fingerprint, transport: central),
            WorkHubCandidate(id: UUID(), name: "dev pro", host: "dev", port: 22, fingerprint: nil, transport: node),
        ])
        #expect(model.canStart)

        await model.prepare()

        #expect(model.step == .done)
        #expect(model.results.map(\.error) == [nil, nil])
        let scripts = await central.rootScripts
        #expect(scripts.count == 1)
        #expect(scripts.first?.contains("ssh-ed25519 \(Self.nodeKeyA.split(separator: " ")[1]) argos-node:vic") == true)
        #expect(scripts.first?.contains("ssh-ed25519 \(Self.nodeKeyB.split(separator: " ")[1]) argos-node:dev-pro") == true)
        #expect(await node.hubSetInputs == [keys.hub + "\n"])
        #expect(await central.hubSetInputs == [keys.hub + "\n"])
        #expect(await node.syncs == 1)
    }

    @Test("Sin sudo da el script para ejecutarlo a mano y luego conecta los nodos")
    func needsRoot() async throws {
        let keys = try Self.keys()
        let central = ScriptedServer(nodeKey: Self.nodeKeyA, scan: "hub \(keys.hub)\n", access: "")
        let model = WorkHubSetupModel(candidates: [
            WorkHubCandidate(id: UUID(), name: "vic", host: "hub", port: 22, fingerprint: keys.fingerprint, transport: central),
        ])

        await model.prepare()

        guard case .needsRoot(let script) = model.step else {
            Issue.record("esperaba needsRoot, llegó \(model.step)")
            return
        }
        #expect(script.contains("argos-node:vic"))
        #expect(await central.rootScripts.isEmpty)
        await model.connectNodes()
        #expect(model.step == .done)
        #expect(model.results.map(\.error) == [nil])
    }

    @Test("Un nodo que ve otra host key no queda conectado; sin huella del central no se empieza")
    func refusesUnknownHostKey() async throws {
        let keys = try Self.keys()
        let central = ScriptedServer(nodeKey: Self.nodeKeyA, scan: "hub \(keys.hub)\n", access: "root")
        let impostor = ScriptedServer(nodeKey: Self.nodeKeyB, scan: "hub \(keys.other)\n", access: "")
        let model = WorkHubSetupModel(candidates: [
            WorkHubCandidate(id: UUID(), name: "vic", host: "hub", port: 22, fingerprint: keys.fingerprint, transport: central),
            WorkHubCandidate(id: UUID(), name: "b", host: "b", port: 22, fingerprint: nil, transport: impostor),
        ])

        await model.prepare()

        #expect(model.step == .done)
        #expect(model.results.first?.error == nil)
        #expect(model.results.last?.error != nil)
        #expect(await impostor.hubSetInputs.isEmpty)

        let unverified = WorkHubSetupModel(candidates: [
            WorkHubCandidate(id: UUID(), name: "b", host: "b", port: 22, fingerprint: nil, transport: impostor),
        ])
        #expect(!unverified.canStart)
        await unverified.prepare()
        #expect(unverified.error != nil)
        #expect(unverified.step == .choose)
    }
}
