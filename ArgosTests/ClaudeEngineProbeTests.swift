//
//  ClaudeEngineProbeTests.swift
//  ArgosTests
//
//  Motores (fase 6d): la lectura de Claude Code en un servidor (versión, sesión sin la cuenta,
//  hooks) y la prueba sin teclado, contra un `claude` de mentira en un `$HOME` temporal. El shell
//  de login también es de mentira: el del Mac podría encontrar un `claude` de verdad.
//

import Foundation
import Testing
@testable import Argos

@Suite("Motores: Claude Code en cada servidor")
struct ClaudeEngineProbeTests {

    /// `$HOME` con un `claude` que responde como el real (con correo y organización que no
    /// deben salir) y un shell de login que lo encuentra.
    static func home(config: Bool = true, settings: String? = nil, answer: String = "ok") throws -> URL {
        let home = try LocalShell.makeTemporaryDirectory()
        let bin = home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = """
        #!/bin/sh
        case "$1" in
          --version) echo '2.1.3 (Claude Code)' ;;
          auth) touch "$HOME/auth-ran"; echo '{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty", "email": "persona@example.com", "orgName": "Empresa Ejemplo", "subscriptionType": "max"}' ;;
          -p) cat > "$HOME/prompt.txt"; pwd > "$HOME/cwd.txt"; echo '\(answer)' ;;
        esac
        """
        try write(claude, to: bin.appendingPathComponent("claude"), executable: true)
        try write("#!/bin/sh\necho \"$HOME/.local/bin/claude\"\n", to: home.appendingPathComponent("login-shell"), executable: true)
        if config {
            let dir = home.appendingPathComponent(".claude", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let settings { try write(settings, to: dir.appendingPathComponent("settings.json"), executable: false) }
        }
        return home
    }

    private static func write(_ text: String, to url: URL, executable: Bool) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    }

    private static func run(_ command: String, shell: String, home: URL) throws -> LocalShell.Result {
        let login = ShellQuoting.singleQuoted(home.appendingPathComponent("login-shell").path)
        return try LocalShell.run("SHELL=\(login) " + command.replacingOccurrences(of: "sh -c ", with: "\(shell) -c "), home: home)
    }

    @Test("Con sesión de suscripción y los hooks: versión, plan y hooks, sin correo ni organización",
          arguments: LocalVaultTransport.shells)
    func readsStatus(shell: String) throws {
        let settings = "{\"hooks\": {\"Stop\": [\"\(ClaudeHookInstaller.marker)\"], \"PreToolUse\": [\"\(VaultHookInstaller.marker)\"]}}"
        let home = try Self.home(settings: settings)
        defer { LocalShell.remove(home) }
        let result = try Self.run(ClaudeEngineProbe.command, shell: shell, home: home)
        #expect(!result.stdout.contains("example.com") && !result.stdout.contains("Ejemplo"), "la cuenta no sale")
        let status = try #require(ClaudeEngineProbe.parse(result.stdout), "salida: \(result.stdout) \(result.stderr)")
        #expect(status == ClaudeEngineStatus(installed: true, version: "2.1.3", loggedIn: true, authMethod: "claude.ai",
                                             subscription: "max", apiProvider: "firstParty", argosHooks: true, vaultHooks: true))
        let summary = ClaudeEngineSummary(status: status, test: nil)
        #expect(summary.state == "listo · 2.1.3")
        #expect(summary.stateTone == .ok)
        #expect(summary.session == "Suscripción (Max)")
        #expect(summary.headless == "sin probar")
        #expect(summary.notes == "Hooks de Argos y de la bóveda instalados.")
    }

    @Test("Sin configuración de Claude no lo arranca (lo crearía): cuenta como sin sesión", arguments: LocalVaultTransport.shells)
    func noConfigNoRun(shell: String) throws {
        let home = try Self.home(config: false)
        defer { LocalShell.remove(home) }
        let status = try #require(ClaudeEngineProbe.parse(try Self.run(ClaudeEngineProbe.command, shell: shell, home: home).stdout))
        #expect(status.installed && status.loggedIn == false)
        #expect(status.version == "2.1.3")
        #expect(status.argosHooks == nil)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("auth-ran").path))
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude").path), "no escribe en el HOME")
        let summary = ClaudeEngineSummary(status: status, test: nil)
        #expect(summary.state == "sin sesión" && summary.stateTone == .warning)
    }

    @Test("Probar: la pregunta va por stdin, en una carpeta temporal que se borra", arguments: LocalVaultTransport.shells)
    func headlessTest(shell: String) throws {
        let home = try Self.home()
        defer { LocalShell.remove(home) }
        let result = try Self.run(ClaudeEngineProbe.testCommand, shell: shell, home: home)
        let test = try #require(ClaudeEngineProbe.parseTest(result.stdout), "salida: \(result.stdout) \(result.stderr)")
        #expect(test.ok)
        let prompt = try String(contentsOf: home.appendingPathComponent("prompt.txt"), encoding: .utf8)
        #expect(prompt == ClaudeEngineProbe.testPrompt + "\n")
        let cwd = try String(contentsOf: home.appendingPathComponent("cwd.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(cwd.contains("argos-engine."))
        #expect(!FileManager.default.fileExists(atPath: cwd), "la carpeta temporal se borra")

        let wrong = try Self.home(answer: "no puedo")
        defer { LocalShell.remove(wrong) }
        #expect(ClaudeEngineProbe.parseTest(try Self.run(ClaudeEngineProbe.testCommand, shell: shell, home: wrong).stdout)?.ok == false)
    }

    @Test("Lectura cortada, sin instalar, otros métodos de sesión y resultados de la prueba")
    func parsingAndSummary() throws {
        #expect(ClaudeEngineProbe.parse("ARGOS_ENGINE present yes\n") == nil, "cortada")
        let missing = try #require(ClaudeEngineProbe.parse("ARGOS_ENGINE present no\nARGOS_ENGINE_END\n"))
        #expect(!missing.installed && missing.loggedIn == nil)
        #expect(ClaudeEngineSummary(status: missing, test: nil).state == "no instalado")
        #expect(ClaudeEngineSummary(status: nil, test: nil).state == "no se pudo comprobar")

        var status = ClaudeEngineStatus(installed: true, loggedIn: true, authMethod: "console", argosHooks: false)
        #expect(ClaudeEngineSummary.session(status) == "clave de API")
        status.apiProvider = "bedrock"
        #expect(ClaudeEngineSummary.session(status) == "Amazon Bedrock")
        status = ClaudeEngineStatus(installed: true, loggedIn: true, authMethod: "claude.ai", subscription: "null")
        #expect(ClaudeEngineSummary.session(status) == "Suscripción")
        #expect(ClaudeEngineSummary(status: status, test: nil).notes.contains("settings.json"))

        #expect(ClaudeEngineProbe.parseTest("ARGOS_ENGINE_TEST missing 0\n") == nil)
        #expect(ClaudeEngineProbe.parseTest("basura\n") == nil)
        let failed = try #require(ClaudeEngineProbe.parseTest("ARGOS_ENGINE_TEST fail 75\n"))
        #expect(!failed.ok && failed.seconds == 75)
        let summary = ClaudeEngineSummary(status: status, test: failed)
        #expect(summary.headless.hasPrefix("falló") && summary.headlessTone == .problem)
    }

    @MainActor
    @Test("La última prueba se recuerda en el dispositivo, por servidor")
    func remembersTest() throws {
        let suite = "argos-tests-engines-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        #expect(ClaudeEnginesModel.storedTest(id, in: defaults) == nil)
        let test = ClaudeEngineTest(ok: true, at: Date(timeIntervalSince1970: 1_800_000_000), seconds: 4)
        ClaudeEnginesModel.store(test, for: id, in: defaults)
        #expect(ClaudeEnginesModel.storedTest(id, in: defaults) == test)
        #expect(ClaudeEnginesModel.storedTest(UUID(), in: defaults) == nil)
    }

    @MainActor
    @Test("El modelo lee cada servidor y prueba solo los que tienen sesión")
    func modelFlow() async throws {
        let home = try Self.home()
        defer { LocalShell.remove(home) }
        let suite = "argos-tests-engines-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let candidate = WorkHubCandidate(id: id, name: "dev", host: "127.0.0.1", port: 22, user: "victor", fingerprint: nil,
                                         transport: LoginShellTransport(home: home))
        let model = ClaudeEnginesModel(candidates: [candidate], defaults: defaults)
        await model.load()
        #expect(model.servers.first?.status?.loggedIn == true)
        await model.testAll()
        #expect(model.servers.first?.test?.ok == true)
        #expect(ClaudeEnginesModel.storedTest(id, in: defaults)?.ok == true)
    }

    @MainActor
    @Test("El freno de encargos se lee al abrir y se guarda en el servidor")
    func brakeFlow() async throws {
        let home = try Self.home()
        defer { LocalShell.remove(home) }
        let suite = "argos-tests-engines-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let candidate = WorkHubCandidate(id: id, name: "dev", host: "127.0.0.1", port: 22, user: "victor", fingerprint: nil,
                                         transport: LoginShellTransport(home: home))
        let model = ClaudeEnginesModel(candidates: [candidate], defaults: defaults)
        await model.load()
        #expect(model.servers.first?.brake == .standard)
        await model.setBrake(.off, for: id)
        #expect(model.servers.first?.brake == .off && model.servers.first?.brakeError == nil)

        let reopened = ClaudeEnginesModel(candidates: [candidate], defaults: defaults)
        await reopened.load()
        #expect(reopened.servers.first?.brake == .off, "lo ven los demás dispositivos")
    }
}

/// `LocalWorkTransport` con el shell de login de mentira de `ClaudeEngineProbeTests.home`.
private struct LoginShellTransport: WorkTransport {
    let home: URL

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        let login = ShellQuoting.singleQuoted(home.appendingPathComponent("login-shell").path)
        let result = try LocalShell.run("SHELL=\(login) " + command, home: home)
        return WorkCommandOutput(stdout: result.stdout, stderr: result.stderr, exitCode: Int(result.exitCode))
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        throw WorkLogError.failed("sin stdin")
    }
}
