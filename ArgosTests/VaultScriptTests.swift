//
//  VaultScriptTests.swift
//  ArgosTests
//
//  La bóveda de punta a punta: `VaultClient` (lo que hace la app) y `argos-secret` (lo
//  que usa un agente) contra el script REAL con /bin/sh y dash. La regla que se comprueba
//  en cada caso: el valor nunca sale por stdout/stderr del agente ni por argumentos.
//

import Foundation
import Testing
@testable import Argos

@Suite("Bóveda: argos-secret", .serialized)
struct VaultScriptTests {

    static let secretValue = "S3cr3t0-Muy-Largo-123"

    /// Bóveda creada, desbloqueada y con `DB` (proyecto `proj`) y `TOKEN` (global).
    struct Fixture {
        let transport: LocalVaultTransport
        let client: VaultClient
        let master: Data
        let project: URL
        let other: URL

        init(shell: String, approval: Bool = false) async throws {
            transport = try LocalVaultTransport(shell: shell)
            client = VaultClient(service: transport)
            master = try await client.create(passphrase: VaultTestData.passphrase, iterations: VaultTestData.fastIterations)
            project = try transport.folder("proyectos/mi app")
            other = try transport.folder("otro")
            try await client.unlock(master: master)
            try await client.store(name: "DB", value: Data(VaultScriptTests.secretValue.utf8),
                                   meta: VaultSecretMeta(scope: .projects(["~/proyectos/mi app"]), requiresApproval: approval, createdAt: 1),
                                   master: master, isNew: true)
            try await client.store(name: "TOKEN", value: Data("tok-abcdef-123456".utf8),
                                   meta: VaultSecretMeta(scope: .global, createdAt: 1), master: master, isNew: true)
        }
    }

    static func expectHidden(_ output: VaultCommandOutput, _ values: [String] = [secretValue]) {
        for value in values {
            #expect(!output.stdout.contains(value), "el valor salió por stdout")
            #expect(!output.stderr.contains(value), "el valor salió por stderr")
        }
    }

    @Test("Crear, desbloquear, listar, revelar y bloquear", arguments: LocalVaultTransport.shells)
    func ciclo(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        #expect(try await f.client.master(passphrase: VaultTestData.passphrase) == f.master)
        await #expect(throws: VaultError.wrongPassphrase) { try await f.client.master(passphrase: "no es esta frase") }
        await #expect(throws: VaultError.alreadyInitialized) {
            _ = try await f.client.create(passphrase: VaultTestData.passphrase, iterations: VaultTestData.fastIterations)
        }
        guard case .unlocked(_, let keyID) = try await f.client.status() else { Issue.record("debería estar desbloqueada"); return }
        #expect(keyID == VaultKeys(master: f.master).keyID)

        let secrets = try await f.client.list()
        #expect(secrets.map(\.name) == ["DB", "TOKEN"])
        #expect(secrets[0].meta.scope == .projects(["~/proyectos/mi app"]))
        #expect(try await f.client.reveal(name: "DB", master: f.master) == Data(Self.secretValue.utf8))

        try await f.client.lock()
        #expect(try await f.client.status() == .locked)
        let refused = try f.transport.cli(["exec", "--env", "P=DB", "--", "true"], cwd: f.project)
        #expect(refused.exitCode == 65)
        #expect(refused.stderr.contains("ARGOS_VAULT_LOCKED"))
        // Bloqueada, la app sigue pudiendo guardar (cifra en el dispositivo).
        try await f.client.store(name: "NUEVO", value: Data("x".utf8), meta: VaultSecretMeta(scope: .global, createdAt: 2),
                                 master: f.master, isNew: true)
        await #expect(throws: VaultError.exists("NUEVO")) {
            try await f.client.store(name: "NUEVO", value: Data("y".utf8), meta: VaultSecretMeta(scope: .global, createdAt: 2),
                                     master: f.master, isNew: true)
        }
        try await f.client.delete(name: "NUEVO")
        #expect(try await f.client.list().map(\.name) == ["DB", "TOKEN"])
    }

    @Test("exec inyecta por entorno, tacha stdout y stderr y conserva el código", arguments: LocalVaultTransport.shells)
    func exec(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let output = try f.transport.cli([
            "exec", "--env", "PGPASSWORD=DB", "--env", "API=TOKEN", "--",
            "sh", "-c", #"echo "db=$PGPASSWORD"; echo "len=${#PGPASSWORD}"; echo "api $API" >&2; printf '%s' "$PGPASSWORD" | openssl base64 -A; echo; exit 7"#,
        ], cwd: f.project)
        #expect(output.exitCode == 7)
        #expect(output.stdout.contains("db=[secret:DB]"))
        #expect(output.stdout.contains("len=\(Self.secretValue.count)"))
        #expect(output.stderr.contains("api [secret:TOKEN]"))
        #expect(output.stdout.contains("[secret:DB]\n"), "también se tacha su base64")
        Self.expectHidden(output, [Self.secretValue, "tok-abcdef-123456", Data(Self.secretValue.utf8).base64EncodedString()])
    }

    @Test("El alcance por proyecto se respeta (también en subcarpetas) y el global vale en todas", arguments: LocalVaultTransport.shells)
    func alcance(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let sub = try f.transport.folder("proyectos/mi app/src")
        #expect(try f.transport.cli(["exec", "--env", "P=DB", "--", "true"], cwd: sub).exitCode == 0)
        let denied = try f.transport.cli(["exec", "--env", "P=DB", "--", "true"], cwd: f.other)
        #expect(denied.exitCode == 66)
        #expect(denied.stderr.contains("ARGOS_VAULT_NOT_ALLOWED"))
        // Un hermano con el mismo prefijo no cuenta como dentro del proyecto.
        let sibling = try f.transport.folder("proyectos/mi app2")
        #expect(try f.transport.cli(["exec", "--env", "P=DB", "--", "true"], cwd: sibling).exitCode == 66)
        #expect(try f.transport.cli(["exec", "--env", "T=TOKEN", "--", "true"], cwd: f.other).exitCode == 0)

        #expect(try f.transport.cli(["list"], cwd: f.project).stdout == "DB\tproject\tauto\nTOKEN\tglobal\tauto\n")
        #expect(try f.transport.cli(["list"], cwd: f.other).stdout == "TOKEN\tglobal\tauto\n")
        let missing = try f.transport.cli(["exec", "--env", "P=NOEXISTE", "--", "true"], cwd: f.project)
        #expect(missing.exitCode == 66 && missing.stderr.contains("ARGOS_VAULT_NOT_FOUND"))
    }

    @Test("Con aprobación, el uso se niega hasta que la app lo apruebe", arguments: LocalVaultTransport.shells)
    func aprobacion(shell: String) async throws {
        let f = try await Fixture(shell: shell, approval: true)
        let output = try f.transport.cli(["exec", "--env", "P=DB", "--", "sh", "-c", "echo $P"], cwd: f.project)
        #expect(output.exitCode == 67)
        #expect(output.stderr.contains("ARGOS_VAULT_NEEDS_APPROVAL"))
        Self.expectHidden(output)
        #expect(try f.transport.cli(["list"], cwd: f.project).stdout.contains("DB\tproject\tapproval"))
    }

    @Test("write rellena un .env sin enseñar valores y lo deja en 600", arguments: LocalVaultTransport.shells)
    func write(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let env = f.project.appendingPathComponent(".env")
        try "# config\nDB_PASSWORD=viejo\nexport API_KEY = x\nOTRA=1\n".write(to: env, atomically: true, encoding: .utf8)
        let output = try f.transport.cli(["write", ".env", "DB_PASSWORD=DB", "API_KEY=TOKEN", "NUEVA=DB"], cwd: f.project)
        #expect(output.exitCode == 0, "\(output.stderr)")
        #expect(output.stdout.contains("ARGOS_VAULT_OK"))
        Self.expectHidden(output)
        let content = try String(contentsOf: env, encoding: .utf8)
        #expect(content == "# config\nDB_PASSWORD=\(Self.secretValue)\nAPI_KEY=tok-abcdef-123456\nOTRA=1\nNUEVA=\(Self.secretValue)\n")
        let mode = try FileManager.default.attributesOfItem(atPath: env.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let files = try String(contentsOf: f.transport.home.appendingPathComponent("\(VaultScript.directory)/files"), encoding: .utf8)
        #expect(files.contains("/proyectos/mi app/.env"))

        // Nunca sigue un enlace simbólico.
        let link = f.project.appendingPathComponent("enlace.env")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.other.appendingPathComponent("x"))
        #expect(try f.transport.cli(["write", "enlace.env", "A=DB"], cwd: f.project).exitCode == 64)
        #expect(!FileManager.default.fileExists(atPath: f.other.appendingPathComponent("x").path))
    }

    @Test("pipe da el valor por stdin y tacha la salida", arguments: LocalVaultTransport.shells)
    func pipe(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let output = try f.transport.cli(["pipe", "DB", "--", "sh", "-c", #"read v; echo "leído $v ${#v}""#], cwd: f.project)
        #expect(output.exitCode == 0)
        #expect(output.stdout == "leído [secret:DB] \(Self.secretValue.count)\n")
        let raw = try f.transport.cli(["pipe", "DB", "--raw", "--", "wc", "-c"], cwd: f.project)
        #expect(raw.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == String(Self.secretValue.utf8.count))
    }

    @Test("generate crea sin mostrar, la app lo lee y no pisa uno existente", arguments: LocalVaultTransport.shells)
    func generate(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let output = try f.transport.cli(["generate", "NUEVA_BD", "--length", "40"], cwd: f.project)
        #expect(output.exitCode == 0, "\(output.stderr)")
        let value = String(decoding: try await f.client.reveal(name: "NUEVA_BD", master: f.master), as: UTF8.self)
        #expect(value.count == 40)
        #expect(value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
        Self.expectHidden(output, [value])
        let meta = try #require(try await f.client.list().first { $0.name == "NUEVA_BD" }).meta
        #expect(meta.createdBy == "cli")
        // La ruta física (en macOS, /var es un enlace a /private/var).
        #expect(meta.projectPaths.count == 1)
        #expect(meta.projectPaths.first?.hasSuffix("/proyectos/mi app") == true)

        let again = try f.transport.cli(["generate", "NUEVA_BD"], cwd: f.project)
        #expect(again.exitCode == 73)
        #expect(String(decoding: try await f.client.reveal(name: "NUEVA_BD", master: f.master), as: UTF8.self) == value)
        #expect(try f.transport.cli(["generate", "OTRA", "--length", "4"], cwd: f.project).exitCode == 64)
        #expect(try f.transport.cli(["generate", "GLOBAL", "--global"], cwd: f.other).exitCode == 0)
        #expect(try await f.client.list().first { $0.name == "GLOBAL" }?.meta.scope == .global)
    }

    @Test("save guarda lo que llega por stdin o archivo sin mostrarlo y solo sustituye lo de un agente", arguments: LocalVaultTransport.shells)
    func save(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let token = "token-de-prueba-0123456789abcdef"
        let output = try f.transport.cli(["save", "SHOPIFY_TOKEN", "--description", "Shopify\tAdmin\nAPI"],
                                         cwd: f.project, stdin: Data((token + "\n").utf8))
        #expect(output.exitCode == 0, "\(output.stderr)")
        Self.expectHidden(output, [token])
        #expect(try await f.client.reveal(name: "SHOPIFY_TOKEN", master: f.master) == Data(token.utf8))
        let meta = try #require(try await f.client.list().first { $0.name == "SHOPIFY_TOKEN" }).meta
        #expect(meta.createdBy == "cli")
        #expect(meta.scope != .global)
        #expect(meta.description == "Shopify Admin API")
        let used = try f.transport.cli(["exec", "--env", "T=SHOPIFY_TOKEN", "--", "sh", "-c", "echo $T"], cwd: f.project)
        #expect(used.stdout == "[secret:SHOPIFY_TOKEN]\n")

        // No pisa sin --replace; con --replace sí (lo creó un agente).
        let again = try f.transport.cli(["save", "SHOPIFY_TOKEN"], cwd: f.project, stdin: Data("otro".utf8))
        #expect(again.exitCode == 73)
        let file = f.project.appendingPathComponent("token.txt")
        try Data("nuevo-valor-123\r\n".utf8).write(to: file)
        let replaced = try f.transport.cli(["save", "SHOPIFY_TOKEN", "--file", "token.txt", "--replace"], cwd: f.project)
        #expect(replaced.exitCode == 0, "\(replaced.stderr)")
        #expect(try await f.client.reveal(name: "SHOPIFY_TOKEN", master: f.master) == Data("nuevo-valor-123".utf8))
        // Fuera de su proyecto no se sustituye.
        #expect(try f.transport.cli(["save", "SHOPIFY_TOKEN", "--replace"], cwd: f.other, stdin: Data("x".utf8)).exitCode == 66)

        // Lo creado por el usuario solo se cambia desde la app.
        let user = try f.transport.cli(["save", "DB", "--replace"], cwd: f.project, stdin: Data("pisado".utf8))
        #expect(user.exitCode == 77)
        #expect(try await f.client.reveal(name: "DB", master: f.master) == Data(Self.secretValue.utf8))

        // El valor nunca va como argumento; vacío no guarda nada; global desde cualquier carpeta.
        #expect(try f.transport.cli(["save", "OTRO", "valor"], cwd: f.project).exitCode == 64)
        #expect(try f.transport.cli(["save", "VACIO"], cwd: f.project, stdin: Data("\n".utf8)).exitCode == 64)
        #expect(try await f.client.list().first { $0.name == "VACIO" } == nil)
        #expect(try f.transport.cli(["save", "G", "--global"], cwd: f.other, stdin: Data("abc".utf8)).exitCode == 0)
        #expect(try await f.client.list().first { $0.name == "G" }?.meta.scope == .global)
        #expect(try await f.client.audit().contains { $0.action == "save" && $0.name == "SHOPIFY_TOKEN" })
    }

    @Test("Cambiar la meta conserva el valor; un valor manipulado no se usa", arguments: LocalVaultTransport.shells)
    func metaEIntegridad(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        try await f.client.updateMeta(name: "DB", meta: VaultSecretMeta(scope: .global, createdAt: 1, updatedAt: 9))
        #expect(try f.transport.cli(["exec", "--env", "P=DB", "--", "true"], cwd: f.other).exitCode == 0)
        #expect(try await f.client.reveal(name: "DB", master: f.master) == Data(Self.secretValue.utf8))

        let valueURL = f.transport.home.appendingPathComponent(VaultScript.valueRelativePath("DB"))
        var lines = try String(contentsOf: valueURL, encoding: .utf8).split(separator: "\n").map(String.init)
        lines[2] = "mac=" + String(repeating: "0", count: 64)
        try (lines.joined(separator: "\n") + "\n").write(to: valueURL, atomically: true, encoding: .utf8)
        let output = try f.transport.cli(["exec", "--env", "P=DB", "--", "sh", "-c", "echo $P"], cwd: f.project)
        #expect(output.exitCode == 68)
        #expect(output.stderr.contains("ARGOS_VAULT_CORRUPT"))
        await #expect(throws: VaultError.corruptValue("DB")) { _ = try await f.client.reveal(name: "DB", master: f.master) }
    }

    @Test("El desbloqueo caduca solo y la clave queda en una carpeta privada", arguments: LocalVaultTransport.shells)
    func caducidad(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        try await f.client.unlock(master: f.master, duration: 60, now: Date(timeIntervalSinceNow: -120))
        #expect(try await f.client.status() == .locked)
        #expect(try f.transport.cli(["exec", "--env", "P=TOKEN", "--", "true"]).exitCode == 65)
        let runtime = f.transport.home.appendingPathComponent("\(VaultScript.directory)/run")
        #expect(!FileManager.default.fileExists(atPath: runtime.appendingPathComponent("key").path), "al caducar se borra")

        try await f.client.unlock(master: f.master)
        let mode = try FileManager.default.attributesOfItem(atPath: runtime.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
        let keyMode = try FileManager.default.attributesOfItem(atPath: runtime.appendingPathComponent("key").path)[.posixPermissions] as? Int
        #expect(keyMode == 0o600)
    }

    @Test("Cada uso queda en la auditoría, también los denegados", arguments: LocalVaultTransport.shells)
    func auditoria(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        _ = try f.transport.cli(["exec", "--env", "P=DB", "--", "true"], cwd: f.project)
        _ = try f.transport.cli(["exec", "--env", "P=DB", "--", "true"], cwd: f.other)
        let entries = try await f.client.audit()
        #expect(entries.contains { $0.action == "exec" && $0.name == "DB" && $0.result == "ok" && $0.directory.hasSuffix("/proyectos/mi app") })
        #expect(entries.contains { $0.action == "exec" && $0.name == "DB" && $0.result == "denied" && $0.directory.hasSuffix("/otro") })
        #expect(entries.contains { $0.action == "store" && $0.name == "TOKEN" })
        #expect(entries.contains { $0.action == "unlock" })
    }

    @Test("Argumentos inválidos se rechazan sin ejecutar nada", arguments: LocalVaultTransport.shells)
    func argumentos(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let marker = f.project.appendingPathComponent("ejecutado")
        let touch = ["touch", marker.path]
        #expect(try f.transport.cli(["exec", "--env", "1MAL=DB", "--"] + touch, cwd: f.project).exitCode == 64)
        #expect(try f.transport.cli(["exec", "--env", "P=DB;id", "--"] + touch, cwd: f.project).exitCode == 64)
        #expect(try f.transport.cli(["exec", "--env", "P=DB"] + touch, cwd: f.project).exitCode == 64)
        #expect(try f.transport.cli(["exec", "--"] + touch, cwd: f.project).exitCode == 64)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(try f.transport.cli(["nada"]).exitCode == 64)
        #expect(try f.transport.cli(["help"]).stdout.contains("argos-secret exec"))
    }
}
