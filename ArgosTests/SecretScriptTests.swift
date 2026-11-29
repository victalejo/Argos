//
//  SecretScriptTests.swift
//  ArgosTests
//
//  Los scripts del gestor de secretos EJECUTADOS con /bin/dash (y /bin/sh) en un HOME
//  temporal: instalación, request/wait, save (buzón 0600 que se sobrescribe y borra), exec
//  con FIFO (el hijo ve la variable; ni el disco, ni los argumentos, ni la salida del script
//  la tienen), list sin valores, escritura confinada en el proyecto y plazos sin procesos
//  colgados.
//

import Foundation
import Testing
@testable import Argos

@Suite("Secretos · scripts en el servidor", .serialized, .timeLimit(.minutes(2)))
struct SecretScriptTests {

    /// HOME temporal con la herramienta instalada y un proyecto `proj`.
    struct Sandbox {
        let home: URL
        let project: URL
        var secrets: URL { home.appendingPathComponent(".config/argos/secrets") }

        init() throws {
            home = try LocalShell.makeTemporaryDirectory()
            project = home.appendingPathComponent("proj")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let install = try SecretShell.run(SecretScripts.installCommand, home: home)
            precondition(install.status == 0, install.stderr)
        }

        func cli(_ arguments: String, stdin: String? = nil, timeout: Int = 30, shell: String = "/bin/dash") throws -> SecretShell.Output {
            try SecretShell.run(
                "\(shell) \"$HOME/.config/argos/bin/argos-secret\" \(arguments)", home: home, cwd: project, stdin: stdin,
                environment: ["ARGOS_SECRET_TIMEOUT": String(timeout)], limit: TimeInterval(timeout + 20)
            )
        }

        func apply(_ operation: SecretRemoteOperation) throws -> SecretOperationResult {
            let output = try SecretShell.run(operation.command, home: home, stdin: operation.stdinLine.map { $0 + "\n" })
            guard let result = SecretOperationResult.parse(output.stdout) else {
                Issue.record("Sin estado: \(output.stdout) \(output.stderr)")
                return SecretOperationResult(status: "?", detail: "")
            }
            return result
        }

        func poll() throws -> SecretPollReading {
            let output = try SecretShell.run(SecretScripts.pollSection, home: home)
            return SecretPollParser.parse(output.stdout.split(separator: "\n").map(String.init))
        }

        func permissions(_ url: URL) throws -> Int {
            (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
        }

        /// Todo el contenido de los archivos del HOME (para buscar un valor que no debería estar).
        func allFileContents(excluding excluded: Set<String> = []) -> String {
            var text = ""
            let enumerator = FileManager.default.enumerator(at: home, includingPropertiesForKeys: [.isRegularFileKey])
            while let url = enumerator?.nextObject() as? URL {
                guard !excluded.contains(url.lastPathComponent),
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let data = try? Data(contentsOf: url) else { continue }
                text += String(decoding: data, as: UTF8.self)
            }
            return text
        }

        func remove() { LocalShell.remove(home) }
    }

    private func requestID(in output: String) -> String? {
        output.split(separator: " ").map(String.init).first { SecretRequestID.isValid($0) && $0.contains("-") && $0.first?.isNumber == true }
    }

    @Test("Instala el script y la skill, y la segunda vez no hace nada")
    func install() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let script = box.home.appendingPathComponent(".config/argos/bin/argos-secret")
        let skill = box.home.appendingPathComponent(".claude/skills/argos-secretos/SKILL.md")
        #expect(try box.permissions(script) == 0o755)
        #expect(try String(contentsOf: skill, encoding: .utf8).contains("Nunca pidas al usuario que pegue un secreto en el chat"))
        let before = try FileManager.default.attributesOfItem(atPath: script.path)[.modificationDate] as? Date
        #expect(try SecretShell.run(SecretScripts.installCommand, home: box.home).status == 0)
        #expect(try FileManager.default.attributesOfItem(atPath: script.path)[.modificationDate] as? Date == before)
        #expect(try String(contentsOf: script, encoding: .utf8) == SecretScripts.cliScript)
    }

    @Test("request crea la petición (0600), el sondeo la ve y wait recibe la respuesta", arguments: ["/bin/dash", "/bin/sh"])
    func requestAndWait(shell: String) throws {
        let box = try Sandbox()
        defer { box.remove() }
        let output = try box.cli("request STRIPE_KEY --into env:.env --reason 'Pagos en local'", shell: shell)
        #expect(output.status == 0, "\(output.stderr)")
        let id = try #require(requestID(in: output.stdout))
        let file = box.secrets.appendingPathComponent("req/\(id).req")
        #expect(try box.permissions(file) == 0o600)
        #expect(try box.permissions(box.secrets) == 0o700)

        let reading = try box.poll()
        let request = try #require(reading.requests.first)
        #expect(request.id == id && request.names == ["STRIPE_KEY"] && request.into == "env:.env" && request.reason == "Pagos en local")
        #expect(request.workingDirectory == box.project.path)

        #expect(try box.apply(.respond(requestID: id, outcome: "ok")).succeeded)
        #expect(try box.poll().requests.isEmpty)   // respondida: ya no se muestra
        let waited = try box.cli("wait \(id)", shell: shell)
        #expect(waited.status == 0 && waited.stdout.contains("Hecho"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("Argumentos inválidos y destinos fuera del proyecto se rechazan sin crear nada")
    func rejectsBadInput() throws {
        let box = try Sandbox()
        defer { box.remove() }
        for arguments in ["request 1BAD --into env", "request K --into env:../x", "request K --into env:/etc/x", "request K --into tmux:x",
                          "request K", "exec K", "generate K --length 9", "wait ../../x"] {
            #expect(try box.cli(arguments).status == 2, "\(arguments)")
        }
        #expect(try box.poll().requests.isEmpty)
    }

    @Test("wait sin respuesta termina por plazo y rechazos llegan con su motivo")
    func waitTimeoutAndDenied() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let id = try #require(requestID(in: try box.cli("request K --into tmux").stdout))
        let start = ContinuousClock.now
        let waited = try box.cli("wait \(id)", timeout: 2)
        #expect(waited.status == 124)
        #expect(ContinuousClock.now - start < .seconds(15))
        #expect(try box.apply(.respond(requestID: id, outcome: "denied el usuario lo rechazó")).succeeded)
        let denied = try box.cli("wait \(id)")
        #expect(denied.status == 1 && denied.stdout.contains("rechazó"))
    }

    @Test("save deja el valor en un buzón 0600, rechaza el valor en argumentos y la app lo recoge y lo borra")
    func save() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let value = "re_live_QwErTy9876543210\n"
        let refused = try box.cli("save RESEND_KEY re_live_QwErTy9876543210")
        #expect(refused.status == 2)
        #expect(try box.poll().mailbox.isEmpty)

        let saved = try box.cli("save RESEND_KEY --reason 'Creada en Resend'", stdin: value)
        #expect(saved.status == 0)
        #expect(!saved.stdout.contains("re_live") && !saved.stderr.contains("re_live"))
        let entry = try #require(try box.poll().mailbox.first)
        #expect(entry.name == "RESEND_KEY" && entry.reason == "Creada en Resend" && !entry.raw)
        let file = box.secrets.appendingPathComponent("box/\(entry.id).val")
        #expect(try box.permissions(file) == 0o600)

        let read = try box.apply(.readMailbox(id: entry.id))
        #expect(SecretMailboxValue.decode(try #require(read.mailboxValue), raw: false) == "re_live_QwErTy9876543210")
        #expect(try box.apply(.shredMailbox(id: entry.id)).succeeded)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try box.poll().mailbox.isEmpty)
        #expect(!box.allFileContents().contains("re_live_QwErTy"))
        #expect(try box.cli("save EMPTY", stdin: "").status == 2)
    }

    @Test("exec: el hijo ve la variable y ni la salida del script, ni el disco, ni los argumentos la tienen")
    func execThroughFIFO() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let value = "pg://user:p'a\"s$s w0rd@db/x\n2ª línea"
        let child = #"sh -c 'printf "%s" "$DATABASE_URL" | od -An -v -tx1 | tr -d " \n"; printf "\n"; ps -ww -o args= -p $$'"#
        async let run = Task.detached { try box.cli("exec DATABASE_URL --reason Migraciones -- \(child)") }.value
        var request: SecretRequest?
        for _ in 0..<100 where request == nil {
            try await Task.sleep(for: .milliseconds(100))
            request = try box.poll().requests.first
        }
        let pending = try #require(request)
        #expect(pending.operation == .exec && pending.command.contains("od -An"))
        let fifo = box.secrets.appendingPathComponent("run/\(pending.id)/fifo")
        #expect(try box.permissions(fifo) == 0o600)
        let delivery = SecretRemoteOperation.deliver(requestID: pending.id, values: [("DATABASE_URL", value)])
        #expect(!delivery.arguments.joined().contains("w0rd"))
        #expect(try box.apply(delivery).succeeded)
        let output = try await run
        #expect(output.status == 0, "\(output.stderr)")
        let lines = output.stdout.split(separator: "\n").map(String.init)
        let hex = Data(value.utf8).map { String(format: "%02x", $0) }.joined()
        #expect(lines.first == hex)
        #expect(!output.stdout.contains("w0rd") && !output.stderr.contains("w0rd"))
        #expect(!box.allFileContents().contains("w0rd"))
        #expect(!FileManager.default.fileExists(atPath: fifo.deletingLastPathComponent().path))
    }

    @Test("exec sin respuesta caduca, no ejecuta nada y no deja procesos ni FIFOs")
    func execTimeout() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let marker = box.project.appendingPathComponent("ejecutado")
        let start = ContinuousClock.now
        let output = try box.cli("exec K -- touch \(marker.path)", timeout: 3)
        #expect(output.status == 2 && output.stderr.contains("sin respuesta"))
        // Holgado: con el equipo cargado cada `sleep 1` del vigilante puede tardar más.
        #expect(ContinuousClock.now - start < .seconds(60))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: box.secrets.appendingPathComponent("run").path)) ?? []
        #expect(leftovers.isEmpty)
        #expect(try box.poll().requests.isEmpty)
        // Un `sleep 1` huérfano (padre 1) sería el del vigilante.
        let sleeps = try SecretShell.run("sleep 2; ps -ax -o ppid= -o args= | awk '$1 == 1 && $2 == \"sleep\" && $3 == \"1\"'", home: box.home)
        #expect(sleeps.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test("exec rechazado: no ejecuta la orden")
    func execDenied() async throws {
        let box = try Sandbox()
        defer { box.remove() }
        let marker = box.project.appendingPathComponent("ejecutado")
        async let run = Task.detached { try box.cli("exec K -- touch \(marker.path)") }.value
        var request: SecretRequest?
        for _ in 0..<100 where request == nil {
            try await Task.sleep(for: .milliseconds(100))
            request = try box.poll().requests.first
        }
        #expect(try box.apply(.refuseExec(requestID: try #require(request).id, message: "no")).succeeded)
        let output = try await run
        #expect(output.status == 2 && output.stderr.contains("rechazado"))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test(".env: reemplaza solo su línea, 0600, avisa de .gitignore y se puede añadir")
    func writesDotenv() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let env = box.project.appendingPathComponent(".env")
        try "A=1\nexport STRIPE_KEY=old\nB=2".write(to: env, atomically: true, encoding: .utf8)
        #expect(try SecretShell.run("git init -q .", home: box.home, cwd: box.project).status == 0)
        let value = "sk_live_'q\"$x\\y"
        let operation = try SecretRemoteOperation.write(
            name: "STRIPE_KEY", origin: "STRIPE_KEY", value: value, destination: .envFile(".env"), root: box.project.path,
            session: nil, device: "Mac de prueba"
        ).get()
        #expect(!operation.command.contains("sk_live"))
        let result = try box.apply(operation)
        #expect(result.succeeded && result.gitState == .notIgnored && result.tracked == false)
        let written = try String(contentsOf: env, encoding: .utf8)
        let line = try EnvFileQuoting.line(name: "STRIPE_KEY", value: value, style: .dotenv).get()
        #expect(written == DotenvEditor.replacing(key: "STRIPE_KEY", with: line, in: "A=1\nexport STRIPE_KEY=old\nB=2"))
        #expect(try box.permissions(env) == 0o600)
        let readBack = try SecretShell.run(". ./.env; printf '%s' \"$STRIPE_KEY\"", home: box.home, cwd: box.project)
        #expect(readBack.stdout == value)

        let ignore = try box.apply(.addToGitignore(path: ".env", root: box.project.path))
        #expect(ignore.succeeded && ignore.gitState == .ignored)
        let placements = try box.poll().placements
        #expect(placements.map(\.name) == ["STRIPE_KEY"])
        #expect(placements.first?.present == true && placements.first?.destination == .envFile(".env"))

        try FileManager.default.removeItem(at: env)
        #expect(try box.poll().placements.first?.present == false)

        let remove = SecretRemoteOperation.remove(name: "STRIPE_KEY", destination: .envFile(".env"), root: box.project.path, session: nil)
        #expect(try box.apply(remove).succeeded)
        #expect(try box.poll().placements.isEmpty)
    }

    @Test("Nunca escribe a través de enlaces, en FIFOs ni fuera del proyecto")
    func confinement() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let outside = box.home.appendingPathComponent("fuera")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.project.appendingPathComponent("lnk"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: box.project.appendingPathComponent(".env.local"), withDestinationURL: outside.appendingPathComponent("x"))
        #expect(try SecretShell.run("mkfifo ff", home: box.home, cwd: box.project).status == 0)
        for (path, status) in [("lnk/.env", "symlink"), (".env.local", "symlink"), ("ff", "notregular"), ("nada/.env", "nodir")] {
            let operation = try SecretRemoteOperation.write(
                name: "K", origin: "K", value: "v", destination: .envFile(path), root: box.project.path, session: nil, device: "d"
            ).get()
            #expect(try box.apply(operation).status == status, "\(path)")
        }
        #expect((try FileManager.default.contentsOfDirectory(atPath: outside.path)).isEmpty)
    }

    @Test("Archivo de credenciales completo, 0600, byte a byte")
    func writesFile() throws {
        let box = try Sandbox()
        defer { box.remove() }
        try FileManager.default.createDirectory(at: box.project.appendingPathComponent("keys"), withIntermediateDirectories: true)
        let json = "{\n  \"private_key\": \"-----BEGIN KEY-----\\nabc\\n\",\n  \"x\": \"%s 'q'\"\n}\n"
        let operation = try SecretRemoteOperation.write(
            name: "GCP_SA", origin: "GCP_SA", value: json, destination: .file("keys/sa.json"), root: box.project.path, session: nil, device: "d"
        ).get()
        #expect(try box.apply(operation).succeeded)
        let file = box.project.appendingPathComponent("keys/sa.json")
        #expect(try String(contentsOf: file, encoding: .utf8) == json)
        #expect(try box.permissions(file) == 0o600)
    }

    @Test("systemd: EnvironmentFile en la ruta fija, 0600, con su drop-in")
    func writesSystemd() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let operation = try SecretRemoteOperation.write(
            name: "API_TOKEN", origin: "API_TOKEN", value: "t0k$n", destination: .systemd("api.service"), root: box.project.path,
            session: nil, device: "d"
        ).get()
        #expect(try box.apply(operation).succeeded)
        let file = box.secrets.appendingPathComponent("systemd/api.service.env")
        #expect(try String(contentsOf: file, encoding: .utf8) == "API_TOKEN='t0k$n'\n")
        #expect(try box.permissions(file) == 0o600)
        let dropIn = box.home.appendingPathComponent(".config/systemd/user/api.service.d/argos-secrets.conf")
        #expect(try String(contentsOf: dropIn, encoding: .utf8).contains("EnvironmentFile=-%h/.config/argos/secrets/systemd/api.service.env"))
    }

    @Test("list muestra nombres, destinos y pendientes, nunca valores")
    func listWithoutValues() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let operation = try SecretRemoteOperation.write(
            name: "STRIPE_KEY", origin: "STRIPE_KEY", value: "sk_live_NOVISIBLE123", destination: .envFile(".env"), root: box.project.path,
            session: nil, device: "Mac"
        ).get()
        #expect(try box.apply(operation).succeeded)
        _ = try box.cli("request OTHER --into gh")
        let list = try box.cli("list")
        #expect(list.status == 0)
        #expect(list.stdout.contains("STRIPE_KEY") && list.stdout.contains("env:.env") && list.stdout.contains("OTHER"))
        #expect(!list.stdout.contains("NOVISIBLE"))
        #expect(try box.cli("list --all").stdout.contains(box.project.path))
    }

    @Test("Un servidor no confiable no cuela peticiones inválidas por el sondeo")
    func pollIgnoresGarbage() throws {
        let lines = [
            "now 100",
            "R\t../../x\tv=1", "R\t1700000000-1-aaaa\tv=1", "R\t1700000000-1-aaaa\top=request",
            "R\t1700000000-1-aaaa\tnames=A;rm", "R\t1700000000-1-aaaa\tinto=env", "R\t1700000000-1-aaaa\tproject=/p",
            "R\t1700000000-1-aaaa\thome=/h", "R\t1700000000-1-aaaa\tcreated=1",
            "P\tK\t/p\tenv:../x\t1\t1\tK", "P\tK\t/p\tenv:.env\t1\t1\tK", "P\tK K\t/p\tgh\t1\t-\tK",
            "B\t1700000000-2-bbbb\tv=1", "B\t1700000000-2-bbbb\top=save", "B\t1700000000-2-bbbb\tnames=GOOD",
            "B\t1700000000-2-bbbb\tproject=relative", "B\t1700000000-2-bbbb\tcreated=1",
        ]
        let reading = SecretPollParser.parse(lines)
        #expect(reading.serverNow == 100)
        #expect(reading.requests.isEmpty)        // names inválido
        #expect(reading.mailbox.isEmpty)         // project relativo
        #expect(reading.placements.count == 1)
    }
}
