//
//  SecretBrokerTests.swift
//  ArgosTests
//
//  El gestor de secretos de la app sobre dobles (bóveda en memoria, autenticador, ejecutor que
//  anota) y, en el recorrido completo, sobre los scripts reales con /bin/dash: aprobar con
//  Face ID, recordar por proyecto, reinyectar lo borrado, rotar y revocar en todos los
//  destinos, buzones de Claude, bloqueo y límite. Y la prueba de que el VALOR no aparece en
//  ninguna salida: argumentos, salida de los scripts, disco fuera del destino, diagnóstico.
//

import Foundation
import Testing
@testable import Argos

@MainActor
@Suite("Secretos · gestor de la app", .serialized, .timeLimit(.minutes(2)))
struct SecretBrokerTests {

    let serverID = UUID()
    let project = Project(name: "web", path: "/srv/web")

    private func request(_ op: SecretRequestOperation = .request, id: String = "1700000000-1-aaaa", name: String = "STRIPE_KEY",
                         into: String = "env:.env", command: String = "") -> SecretRequest {
        SecretRequest(id: id, operation: op, names: [name], into: op == .exec ? "exec" : into, reason: "pagos",
                      workingDirectory: "/srv/web", home: "/home/u", createdAt: 1, command: command, length: op == .generate ? 32 : 0)
    }

    private func make(locked: Bool = false) -> (SecretBroker, InMemorySecretVault, FakeAuthenticator, RecordingSecretRunner, SecretServerContext) {
        let vault = InMemorySecretVault()
        let auth = FakeAuthenticator()
        let runner = RecordingSecretRunner()
        let suite = "argos.tests.broker.\(UUID().uuidString)"
        let broker = SecretBroker(
            vault: vault, authenticator: auth, approvalStore: SecretApprovalStore(defaults: { UserDefaults(suiteName: suite)! }),
            deliveryStore: SecretDeliveryStore(defaults: { UserDefaults(suiteName: suite)! }),
            isLocked: { locked }, deviceName: { "Mac de prueba" }
        )
        let context = SecretServerContext(serverID: serverID, serverName: "dev", projects: [project], runner: runner)
        return (broker, vault, auth, runner, context)
    }

    @Test("Una petición nueva espera al usuario; aprobar pide Face ID, escribe por stdin y responde ok")
    func approveFlow() async throws {
        let (broker, vault, auth, runner, context) = make()
        try vault.save(name: "STRIPE_KEY", value: "sk_live_SECRETO42", note: "", generated: false, origin: nil)
        broker.reloadVault()
        var notified: [PendingSecret] = []
        broker.onNewPending = { notified.append($0) }
        await broker.absorb(context, reading: SecretPollReading(serverNow: 1, requests: [request()]))
        let item = try #require(broker.pending.first)
        #expect(notified.count == 1 && item.title.contains("STRIPE_KEY") && item.title.contains("web"))
        #expect(item.destination == .envFile(".env"))
        // Repetir la vuelta no duplica.
        await broker.absorb(context, reading: SecretPollReading(serverNow: 2, requests: [request()]))
        #expect(broker.pending.count == 1 && notified.count == 1)

        #expect(await broker.approve(item, choices: ["STRIPE_KEY": .vault("STRIPE_KEY")], remember: false))
        #expect(auth.reasons.count == 1)
        let ops = runner.operations
        let write = try #require(ops.first { $0.arguments.first == "env" })
        #expect(write.arguments == ["env", "STRIPE_KEY", "/srv/web", ".env", "Mac de prueba", write.arguments[5], "STRIPE_KEY"])
        #expect(SecretWire.decodeOctal(try #require(write.stdinLine)) == Data("STRIPE_KEY='sk_live_SECRETO42'".utf8))
        #expect(ops.contains { $0.arguments.first == "respond" && $0.arguments[3] == "ok" })
        for operation in ops { #expect(!operation.command.contains("SECRETO42")) }
        #expect(broker.pending.isEmpty)
    }

    @Test("Sin Face ID no se entrega nada")
    func authenticationRequired() async throws {
        let (broker, vault, auth, runner, context) = make()
        try vault.save(name: "STRIPE_KEY", value: "v", note: "", generated: false, origin: nil)
        broker.reloadVault()
        await broker.absorb(context, reading: SecretPollReading(requests: [request()]))
        auth.allow = false
        #expect(!(await broker.approve(try #require(broker.pending.first), choices: ["STRIPE_KEY": .vault("STRIPE_KEY")], remember: true)))
        #expect(runner.operations.isEmpty)
        #expect(broker.pending.count == 1)
        #expect(broker.approvals.approvals.isEmpty)
    }

    @Test("Recordar por proyecto: la misma petición se cumple sola; otra (destino, proyecto u orden) vuelve a preguntar")
    func rememberedRequests() async throws {
        let (broker, vault, auth, runner, context) = make()
        try vault.save(name: "STRIPE_KEY", value: "v1", note: "", generated: false, origin: nil)
        broker.reloadVault()
        await broker.absorb(context, reading: SecretPollReading(requests: [request()]))
        #expect(await broker.approve(try #require(broker.pending.first), choices: ["STRIPE_KEY": .vault("STRIPE_KEY")], remember: true))
        let before = auth.reasons.count

        await broker.absorb(context, reading: SecretPollReading(requests: [request(id: "1700000000-2-bbbb")]))
        #expect(broker.pending.isEmpty)
        #expect(auth.reasons.count == before)   // sin Face ID
        #expect(runner.operations.filter { $0.arguments.first == "env" }.count == 2)

        await broker.absorb(context, reading: SecretPollReading(requests: [request(id: "1700000000-3-cccc", into: "env:.env.local")]))
        #expect(broker.pending.count == 1)
    }

    @Test("exec recordado NUNCA se cumple solo: siempre Face ID; lo recordado solo preselecciona")
    func rememberedExecAlwaysAsks() async throws {
        let (broker, vault, auth, runner, context) = make()
        try vault.save(name: "TOKEN", value: "t", note: "", generated: false, origin: nil)
        broker.reloadVault()
        await broker.absorb(context, reading: SecretPollReading(requests: [request(.exec, name: "TOKEN", command: "npm run deploy")]))
        #expect(await broker.approve(try #require(broker.pending.first), choices: ["TOKEN": .vault("TOKEN")], remember: true))
        let delivery = try #require(runner.operations.first { $0.arguments.first == "deliver" })
        #expect(delivery.stdinLine == "ok TOKEN \(SecretWire.octal("t"))")
        #expect(broker.approvals.approvals.allSatisfy { $0.command == nil })

        // La misma orden (o una falsificada por el servidor) vuelve a esperar al usuario.
        await broker.absorb(context, reading: SecretPollReading(requests: [request(.exec, id: "1700000000-2-bbbb", name: "TOKEN", command: "npm run deploy")]))
        let again = try #require(broker.pending.first)
        #expect(runner.operations.filter { $0.arguments.first == "deliver" }.count == 1)
        #expect(broker.suggestedChoices(for: again) == ["TOKEN": .vault("TOKEN")])
        let before = auth.reasons.count
        #expect(await broker.approve(again, choices: broker.suggestedChoices(for: again), remember: true))
        #expect(auth.reasons.count == before + 1)
    }

    @Test("Peticiones fuera de un proyecto o por encima del límite se rechazan en el servidor")
    func refusals() async throws {
        let (broker, _, _, runner, _) = make()
        let outside = SecretServerContext(serverID: serverID, serverName: "dev", projects: [Project(name: "x", path: "/otro")], runner: runner)
        await broker.absorb(outside, reading: SecretPollReading(requests: [request()]))
        #expect(broker.pending.isEmpty)
        #expect(runner.operations.contains { $0.arguments.first == "respond" && $0.arguments[3].hasPrefix("error") })

        let (limited, _, _, limitedRunner, context) = make()
        let many = (0..<(SecretRateLimiter.perHour + 5)).map { request(id: "1700000000-\($0)-abcd") }
        await limited.absorb(context, reading: SecretPollReading(requests: many))
        #expect(limited.pending.count == SecretRateLimiter.perHour)
        #expect(limitedRunner.operations.filter { $0.arguments.first == "respond" }.count == 5)
    }

    @Test("Con la app bloqueada no se entrega ni se recoge nada")
    func lockedDeliversNothing() async throws {
        let (broker, vault, _, runner, context) = make(locked: true)
        try vault.save(name: "STRIPE_KEY", value: "v", note: "", generated: false, origin: nil)
        broker.reloadVault()
        let box = SecretMailboxEntry(id: "1700000000-9-eeee", name: "NEW", reason: "", workingDirectory: "/srv/web", createdAt: 1, raw: false)
        await broker.absorb(context, reading: SecretPollReading(requests: [request()], mailbox: [box]))
        #expect(broker.pending.isEmpty)
        #expect(runner.operations.isEmpty)
    }

    @Test("Todo save de Claude espera a que el usuario lo acepte con Face ID, marcado con su servidor")
    func mailboxNeedsAcceptance() async throws {
        let (broker, vault, auth, runner, context) = make()
        runner.responder = { operation in
            operation.arguments.first == "box-read"
                ? SecretOperationResult(status: "ok", detail: "", hex: Data("re_123\n".utf8).map { String(format: "%02x", $0) }.joined())
                : SecretOperationResult(status: "ok", detail: "")
        }
        let fresh = SecretMailboxEntry(id: "1700000000-9-eeee", name: "RESEND_KEY", reason: "Resend", workingDirectory: "/srv/web", createdAt: 1, raw: false)
        await broker.absorb(context, reading: SecretPollReading(mailbox: [fresh]))
        // Nada entra solo: ni se lee el buzón.
        #expect(try vault.value(named: "RESEND_KEY") == nil)
        #expect(runner.operations.isEmpty)
        let item = try #require(broker.pending.first)
        #expect(item.kind == .save(fresh, replacing: false))
        #expect(item.title.contains("dev"))
        // Mientras no se acepta, una petición no puede preseleccionarlo.
        await broker.absorb(context, reading: SecretPollReading(requests: [request(name: "RESEND_KEY")], mailbox: [fresh]))
        let requestItem = try #require(broker.pending.first { $0.request != nil })
        #expect(broker.suggestedChoices(for: requestItem).isEmpty && broker.vaultItem(named: "RESEND_KEY") == nil)

        auth.allow = false
        #expect(!(await broker.approve(item, choices: [:], remember: false)))
        #expect(try vault.value(named: "RESEND_KEY") == nil)
        auth.allow = true
        #expect(await broker.approve(item, choices: [:], remember: false))
        #expect(try vault.value(named: "RESEND_KEY") == "re_123")
        #expect(runner.operations.map { $0.arguments.first } == ["box-read", "box-shred"])
        #expect(broker.vaultItem(named: "RESEND_KEY")?.origin?.contains("dev") == true)

        let replacing = SecretMailboxEntry(id: "1700000000-9-ffff", name: "RESEND_KEY", reason: "", workingDirectory: "/srv/web", createdAt: 2, raw: false)
        await broker.absorb(context, reading: SecretPollReading(mailbox: [replacing]))
        let overwrite = try #require(broker.pending.first { $0.id.hasSuffix(replacing.id) })
        #expect(overwrite.title.contains("reemplazar"))
        await broker.deny(overwrite)
        #expect(runner.operations.last?.arguments.first == "box-shred")
        #expect(try vault.value(named: "RESEND_KEY") == "re_123")
    }

    @Test("Si la bóveda cambia mientras se revisa un save, no se sobrescribe y se vuelve a mostrar")
    func saveRechecksVaultBeforeWriting() async throws {
        let (broker, vault, _, runner, context) = make()
        let hex = Data("de_claude".utf8).map { String(format: "%02x", $0) }.joined()
        let entry = SecretMailboxEntry(id: "1700000000-9-eeee", name: "API_KEY", reason: "", workingDirectory: "/srv/web", createdAt: 1, raw: false)
        await broker.absorb(context, reading: SecretPollReading(mailbox: [entry]))
        let shown = try #require(broker.pending.first)
        #expect(shown.kind == .save(entry, replacing: false))

        // Llega por iCloud un API_KEY mientras la hoja dice «guardar nuevo».
        try vault.save(name: "API_KEY", value: "el_mio", note: "", generated: false, origin: nil)
        #expect(!(await broker.approve(shown, choices: [:], remember: false)))
        #expect(try vault.value(named: "API_KEY") == "el_mio")
        #expect(runner.operations.isEmpty)
        #expect(broker.pending.first?.kind == .save(entry, replacing: true))
        #expect(broker.lastError != nil)

        // Y si cambia justo mientras se lee el buzón, tampoco se escribe.
        try vault.delete(name: "API_KEY")
        broker.reloadVault()
        runner.responder = { operation in
            if operation.arguments.first == "box-read" {
                try? vault.save(name: "API_KEY", value: "otra_vez_mio", note: "", generated: false, origin: nil)
                return SecretOperationResult(status: "ok", detail: "", hex: hex)
            }
            return SecretOperationResult(status: "ok", detail: "")
        }
        let again = try #require(broker.pending.first)
        #expect(!(await broker.approve(again, choices: [:], remember: false, sawReplacing: false)))
        #expect(try vault.value(named: "API_KEY") == "otra_vez_mio")
        #expect(!runner.operations.contains { $0.arguments.first == "box-shred" })
        #expect(broker.pending.first?.kind == .save(entry, replacing: true))

        // Visto como «sustituye», ahora sí se acepta.
        let current = try #require(broker.pending.first)
        #expect(await broker.approve(current, choices: [:], remember: false, sawReplacing: true))
        #expect(try vault.value(named: "API_KEY") == "de_claude")
    }

    @Test("Lo recordado que desaparece se reinyecta (una vez por intervalo)")
    func reinjection() async throws {
        let (broker, vault, _, runner, context) = make()
        try vault.save(name: "STRIPE_KEY", value: "v", note: "", generated: false, origin: nil)
        broker.reloadVault()
        await broker.absorb(context, reading: SecretPollReading(requests: [request()]))
        _ = await broker.approve(try #require(broker.pending.first), choices: ["STRIPE_KEY": .vault("STRIPE_KEY")], remember: true)
        let missing = SecretPlacement(name: "STRIPE_KEY", project: "/srv/web", destination: .envFile(".env"), since: 1, present: false, origin: "STRIPE_KEY")
        let writes = { runner.operations.filter { $0.arguments.first == "env" }.count }
        let before = writes()
        await broker.absorb(context, reading: SecretPollReading(placements: [missing]))
        #expect(writes() == before + 1)
        await broker.absorb(context, reading: SecretPollReading(placements: [missing]))
        #expect(writes() == before + 1)
        // Sin aprobación recordada no se reinyecta.
        let other = SecretPlacement(name: "OTHER", project: "/srv/web", destination: .envFile(".env"), since: 1, present: false, origin: "OTHER")
        await broker.absorb(context, reading: SecretPollReading(placements: [other]))
        #expect(writes() == before + 1)
    }

    @Test("Rotar y revocar solo actúan donde ESTE dispositivo escribió; el inventario del servidor no decide")
    func rotateAndRevokeUseLocalLedger() async throws {
        let (broker, vault, _, runner, context) = make()
        try vault.save(name: "DB_PASSWORD", value: "old", note: "", generated: false, origin: nil)
        broker.reloadVault()
        await broker.absorb(context, reading: SecretPollReading(requests: [request(name: "DB_PASSWORD")]))
        #expect(await broker.approve(try #require(broker.pending.first), choices: ["DB_PASSWORD": .vault("DB_PASSWORD")], remember: false))
        #expect(broker.deliveries(of: "DB_PASSWORD").map(\.destination) == ["env:.env"])

        // Un servidor hostil se inventa destinos para llevarse el valor rotado.
        let hostile = [
            SecretPlacement(name: "DB_PASSWORD", project: "/srv/web", destination: .envFile(".env"), since: 1, present: true, origin: "DB_PASSWORD"),
            SecretPlacement(name: "DB_PASSWORD", project: "/srv/web", destination: .file("public/robado.txt"), since: 1, present: true, origin: "DB_PASSWORD"),
            SecretPlacement(name: "DB_PASSWORD", project: "/srv/web", destination: .gitHub, since: 1, present: nil, origin: "DB_PASSWORD"),
            SecretPlacement(name: "DB_PASSWORD", project: "/tmp/ajeno", destination: .envFile(".env"), since: 1, present: true, origin: "DB_PASSWORD"),
        ]
        await broker.absorb(context, reading: SecretPollReading(placements: hostile))
        #expect(broker.isUnregistered(hostile[1], serverID: serverID) && !broker.isUnregistered(hostile[0], serverID: serverID))
        let start = runner.operations.count

        let rotated = try #require(await broker.rotate("DB_PASSWORD", to: .newValue("n3w-p4ss")))
        #expect(rotated.updated.count == 1 && rotated.failed.isEmpty)
        #expect(try vault.value(named: "DB_PASSWORD") == "n3w-p4ss")
        let writes = runner.operations.dropFirst(start).filter { ["env", "file", "systemd", "gh"].contains($0.arguments.first ?? "") }
        #expect(writes.map { $0.arguments.first } == ["env"])
        #expect(writes.allSatisfy { $0.arguments[2] == "/srv/web" && $0.arguments[3] == ".env" })

        let revoked = try #require(await broker.revoke("DB_PASSWORD", deleteFromVault: true))
        #expect(revoked.updated.count == 1)
        let removals = runner.operations.compactMap(\.arguments.first).filter { $0.hasPrefix("unset-") }
        #expect(removals == ["unset-env"])
        #expect(try vault.value(named: "DB_PASSWORD") == nil)
        #expect(broker.deliveries(of: "DB_PASSWORD").isEmpty)
    }

    @Test("Quitar desde el inventario solo dentro de un proyecto de Argos de ese servidor")
    func removeOnlyInsideKnownProject() async throws {
        let (broker, _, _, runner, context) = make()
        let outside = SecretPlacement(name: "K", project: "/etc", destination: .file("passwd"), since: 1, present: true, origin: "K")
        let inside = SecretPlacement(name: "K", project: "/srv/web", destination: .envFile(".env"), since: 1, present: true, origin: "K")
        await broker.absorb(context, reading: SecretPollReading(placements: [outside, inside]))
        #expect(!(await broker.removePlacement(outside, serverID: serverID)))
        #expect(runner.operations.isEmpty)
        #expect(await broker.removePlacement(inside, serverID: serverID))
        #expect(runner.operations.map { $0.arguments.first } == ["unset-env"])
    }

    @Test("generate crea el valor en el dispositivo, nadie lo ve, y lo escribe")
    func generateRequest() async throws {
        let (broker, vault, _, runner, context) = make()
        await broker.absorb(context, reading: SecretPollReading(requests: [request(.generate, name: "JWT_SECRET")]))
        let item = try #require(broker.pending.first)
        #expect(item.isGenerate)
        #expect(await broker.approve(item, choices: [:], remember: false))
        let value = try #require(try vault.value(named: "JWT_SECRET"))
        #expect(value.count == 32)
        #expect(broker.vaultItem(named: "JWT_SECRET")?.generated == true)
        let write = try #require(runner.operations.first { $0.arguments.first == "env" })
        #expect(!write.command.contains(value))
    }

    @Test("Búsqueda de fugas en git y terminal por huellas")
    func leakScan() async throws {
        let (broker, vault, _, runner, context) = make()
        try vault.save(name: "STRIPE_KEY", value: "sk_live_LEAKED123456", note: "", generated: false, origin: nil)
        broker.reloadVault()
        runner.responder = { operation in
            operation.arguments.first == "scan"
                ? SecretOperationResult(status: "ok", detail: "", scanText: "+STRIPE_KEY=sk_live_LEAKED123456")
                : SecretOperationResult(status: "ok", detail: "")
        }
        runner.terminal = "$ echo $STRIPE_KEY\nsk_live_LEAKED123456\n"
        await broker.absorb(context, reading: SecretPollReading())
        await broker.scanLeaks(serverID: serverID, project: project)
        #expect(Set(broker.leaks.map(\.kind)) == [.inGit, .inTerminal])
        #expect(broker.leaks.allSatisfy { !$0.message.contains("LEAKED") })
    }

    // MARK: - Recorrido completo con los scripts reales

    @Test("De principio a fin con dash: el valor solo acaba en el destino")
    func endToEndValueNeverLeaks() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let root = home.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let runner = LocalShellSecretRunner(home: home)
        try await runner.installSecretTool()
        let vault = InMemorySecretVault()
        let secret = "sk_live_FINDME_9f8e7d6c5b4a"
        try vault.save(name: "STRIPE_KEY", value: secret, note: "", generated: false, origin: nil)
        let broker = SecretBroker(vault: vault, authenticator: FakeAuthenticator(),
                                  approvalStore: SecretApprovalStore(defaults: { UserDefaults(suiteName: "argos.tests.e2e.a.\(UUID().uuidString)")! }),
                                  deliveryStore: SecretDeliveryStore(defaults: { UserDefaults(suiteName: "argos.tests.e2e.d.\(UUID().uuidString)")! }),
                                  deviceName: { "Mac" })
        let context = SecretServerContext(serverID: serverID, serverName: "dev", projects: [Project(name: "proj", path: root.path)], runner: runner)

        var outputs: [String] = []
        let cli = { (arguments: String) throws -> SecretShell.Output in
            try SecretShell.run("/bin/dash \"$HOME/.config/argos/bin/argos-secret\" \(arguments)", home: home, cwd: root)
        }
        let requested = try cli("request STRIPE_KEY --into env:.env --reason Pagos")
        outputs += [requested.stdout, requested.stderr]
        let poll = try SecretShell.run(SecretScripts.pollSection, home: home)
        outputs.append(poll.stdout)
        await broker.absorb(context, reading: SecretPollParser.parse(poll.stdout.split(separator: "\n").map(String.init)))
        let item = try #require(broker.pending.first)
        #expect(await broker.approve(item, choices: ["STRIPE_KEY": .vault("STRIPE_KEY")], remember: false))
        let id = try #require(item.request?.id)
        let waited = try cli("wait \(id)")
        let list = try cli("list")
        outputs += [waited.stdout, waited.stderr, list.stdout, list.stderr]
        #expect(waited.status == 0)

        let env = try String(contentsOf: root.appendingPathComponent(".env"), encoding: .utf8)
        #expect(env == "STRIPE_KEY='\(secret)'\n")
        for output in outputs { #expect(!output.contains("FINDME")) }
        // En disco, solo en el .env.
        var elsewhere = ""
        let enumerator = FileManager.default.enumerator(at: home, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.lastPathComponent != ".env" else { continue }
            if let data = try? Data(contentsOf: url) { elsewhere += String(decoding: data, as: UTF8.self) }
        }
        #expect(!elsewhere.contains("FINDME"))
        // Las actividades y el diagnóstico tampoco lo llevan.
        #expect(broker.activity.allSatisfy { !$0.text.contains("FINDME") })
        #expect(!DiagnosticSecretScrubber.scrub("registro: \(secret)").contains("FINDME"))
    }
}
