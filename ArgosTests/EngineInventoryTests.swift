//
//  EngineInventoryTests.swift
//  ArgosTests
//
//  Motores (fase 5, paso 2): Codex, OpenCode y Muse Code en un servidor, con el script real
//  ejecutado con sh y dash contra CLI de mentira en un `$HOME` temporal. Los shells de login,
//  `uname` y `pgrep` también son de mentira (van delante en el PATH): los del Mac podrían
//  encontrar CLI de verdad, y así se prueba la rama de Linux y la del servicio de OpenCode.
//

import Foundation
import Testing
@testable import Argos

@Suite("Motores: los demás CLI de cada servidor", .serialized)
struct EngineInventoryTests {

    /// Credenciales de OpenCode como las da `auth list --format json`, con ids de conexión y
    /// textos raros (llaves y comillas dentro de cadenas) que no deben confundir al lector.
    static let openCodeAuth = #"""
    [
      {
        "id": "minimax-coding-plan",
        "name": "MiniMax Token Plan (minimax.io)",
        "connections": [
          { "type": "credential", "id": "SECRETO-CONEXION-1", "label": "MiniMax", "method": "key" }
        ]
      },
      {
        "id": "venice",
        "name": "Venice AI",
        "connections": [{"type":"credential","id":"SECRETO-CONEXION-2","label":"Venice {x} \"y\"","method":"key"}]
      },
      {"id": "deepseek", "name": "Raro, {con} \"comillas\" [y] corchetes", "connections": []}
    ]
    """#

    struct Options {
        var codexConfig = true
        var openCodeData = true
        var sandboxWorks = false
        var openCodeService = false
        var museIsOther = false
        var codexAnswer = "ok"
        /// Muse con su archivo de credencial (nunca se lee: basta con que exista).
        var museLoggedIn = false
        /// Último `run.usage` de Muse que dejó su agente.
        var museUsage: String?
    }

    static func home(_ options: Options = Options()) throws -> URL {
        let home = try LocalShell.makeTemporaryDirectory()
        func dir(_ path: String) throws -> URL {
            let url = home.appendingPathComponent(path, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let shells = try dir("fake-shells")
        for name in ["bash", "zsh", "sh"] {
            try write("#!/bin/sh\nexit 0\n", to: shells.appendingPathComponent(name))
        }
        try write(#"""
        #!/bin/sh
        echo 'Bienvenido al servidor (MOTD)'
        printf 'ARGOS_CLI codex \n'
        printf 'ARGOS_CLI opencode %s\n' "$HOME/tools/opencode"
        printf 'ARGOS_CLI muse \n'
        """#, to: shells.appendingPathComponent("login"))
        try write("#!/bin/sh\necho Linux\n", to: shells.appendingPathComponent("uname"))
        try write("#!/bin/sh\n[ -f \"$HOME/service-running\" ]\n", to: shells.appendingPathComponent("pgrep"))

        try write(#"""
        #!/bin/sh
        case "$1" in
          --version) echo 'codex-cli 0.179.0' ;;
          login) touch "$HOME/codex-login-ran"; echo 'Logged in using an API key - sk-proj-***SECRETO1234' ;;
          sandbox) [ -f "$HOME/sandbox-ok" ] ;;
          exec)
            echo "$*" > "$HOME/codex-args"
            [ -n "$OPENAI_API_KEY" ] && touch "$HOME/key-leaked"
            pwd > "$HOME/cwd.txt"
            cat > "$HOME/prompt.txt"
            out=
            while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done
            cat "$HOME/codex-answer" > "$out" ;;
        esac
        """#, to: try dir(".npm-global/bin").appendingPathComponent("codex"))
        try options.codexAnswer.write(to: home.appendingPathComponent("codex-answer"), atomically: true, encoding: .utf8)
        try write(#"""
        #!/bin/sh
        case "$1" in
          --version) echo 'opencode v2.6.6' ;;
          auth) echo "$*" > "$HOME/opencode-args"; cat "$HOME/opencode-auth.json" ;;
          run)
            echo "$*" > "$HOME/opencode-run-args"; pwd > "$HOME/opencode-cwd.txt"; cat > "$HOME/opencode-prompt.txt"
            printf '%s\n' '{"type":"step_start","timestamp":1,"sessionID":"ses_t","part":{"type":"step-start"}}' \
              '{"type":"text","timestamp":2,"sessionID":"ses_t","part":{"type":"text","text":"ok","time":{"start":1}}}' ;;
        esac
        """#, to: try dir("tools").appendingPathComponent("opencode"))
        try openCodeAuth.write(to: home.appendingPathComponent("opencode-auth.json"), atomically: true, encoding: .utf8)
        let muse = options.museIsOther ? "muse 0.3 (reproductor de música)" : "Muse Code 1.5.1 (1.5.1-R11278.1)"
        try write(#"""
        #!/bin/sh
        case "$1" in
          --version) echo '\#(muse)' ;;
          exec)
            echo "$*" > "$HOME/muse-args"; pwd > "$HOME/muse-cwd.txt"
            f=; while [ $# -gt 0 ]; do [ "$1" = --prompt-file ] && f=$2; shift; done
            cat "$f" > "$HOME/muse-prompt.txt"
            printf '%s\n' '{"schema_version":1,"payload_type":"run.terminal.completed","payload":{"kind":"run_terminal","terminal":"completed","text":"ok","reason":null}}' ;;
        esac
        """#, to: try dir(".local/bin").appendingPathComponent("muse"))
        if options.museLoggedIn { try "{}\n".write(to: try dir(".config/muse").appendingPathComponent("auth.json"), atomically: true, encoding: .utf8) }
        if let usage = options.museUsage {
            try usage.write(to: try dir(".config/argos/engines").appendingPathComponent("muse-usage.json"), atomically: true, encoding: .utf8)
        }

        if options.codexConfig { _ = try dir(".codex") }
        if options.openCodeData { _ = try dir(".local/share/opencode") }
        if options.sandboxWorks { try "".write(to: home.appendingPathComponent("sandbox-ok"), atomically: true, encoding: .utf8) }
        if options.openCodeService {
            try "".write(to: home.appendingPathComponent("service-running"), atomically: true, encoding: .utf8)
        }
        return home
    }

    private static func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// El comando con los shells de mentira delante en el PATH y el shell pedido.
    static func environment(_ home: URL) -> String {
        let shells = home.appendingPathComponent("fake-shells").path
        return "PATH=\(ShellQuoting.singleQuoted(shells)):/usr/bin:/bin SHELL=\(ShellQuoting.singleQuoted(shells + "/login")) "
    }

    private static func run(_ command: String, shell: String, home: URL, extra: String = "") throws -> LocalShell.Result {
        try LocalShell.run(extra + environment(home) + command.replacingOccurrences(of: "sh -c ", with: "\(shell) -c "), home: home)
    }

    private static func exists(_ home: URL, _ path: String) -> Bool {
        FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path)
    }

    @Test("Lee versión, sesión, aislamiento y proveedores sin sacar claves ni ids de conexión",
          arguments: LocalVaultTransport.shells)
    func readsEverything(shell: String) throws {
        let home = try Self.home()
        defer { LocalShell.remove(home) }
        let result = try Self.run(EngineInventory.command, shell: shell, home: home)
        #expect(!result.stdout.contains("SECRETO"), "ni la clave de Codex ni los ids de conexión salen")
        let engines = try #require(EngineInventory.parse(result.stdout), "salida: \(result.stdout) \(result.stderr)")
        #expect(engines[.codex] == EngineCLIStatus(installed: true, version: "0.179.0", session: .apiKey, sandbox: false))
        #expect(engines[.opencode] == EngineCLIStatus(installed: true, version: "2.6.6",
                                                       providers: ["minimax-coding-plan", "venice", "deepseek"]))
        #expect(engines[.muse] == EngineCLIStatus(installed: true, version: "1.5.1", session: .loggedOut))
        let args = try String(contentsOf: home.appendingPathComponent("opencode-args"), encoding: .utf8)
        #expect(args.contains("auth list --standalone --format json"), "sin servicio no deja uno arrancado")
    }

    @Test("Con el servicio de OpenCode y el aislamiento de Codex funcionando", arguments: LocalVaultTransport.shells)
    func serviceAndSandbox(shell: String) throws {
        let home = try Self.home(Options(sandboxWorks: true, openCodeService: true))
        defer { LocalShell.remove(home) }
        let engines = try #require(EngineInventory.parse(try Self.run(EngineInventory.command, shell: shell, home: home).stdout))
        #expect(engines[.codex]?.sandbox == true)
        let args = try String(contentsOf: home.appendingPathComponent("opencode-args"), encoding: .utf8)
        #expect(args.trimmingCharacters(in: .whitespacesAndNewlines) == "auth list --format json")
    }

    @Test("Sin configuración no pregunta por la sesión (la crearía) y otro «muse» no cuenta",
          arguments: LocalVaultTransport.shells)
    func noConfigNoQuestions(shell: String) throws {
        let home = try Self.home(Options(codexConfig: false, openCodeData: false, museIsOther: true))
        defer { LocalShell.remove(home) }
        let engines = try #require(EngineInventory.parse(try Self.run(EngineInventory.command, shell: shell, home: home).stdout))
        #expect(engines[.codex] == EngineCLIStatus(installed: true, version: "0.179.0", session: .loggedOut))
        #expect(engines[.opencode]?.providers == [])
        #expect(engines[.muse] == EngineCLIStatus(installed: false))
        #expect(!Self.exists(home, "codex-login-ran") && !Self.exists(home, ".codex"), "no escribe en el HOME")
        #expect(!Self.exists(home, "opencode-args") && !Self.exists(home, ".local/share/opencode"))
    }

    @Test("Sin ninguno instalado", arguments: LocalVaultTransport.shells)
    func nothingInstalled(shell: String) throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let shells = home.appendingPathComponent("fake-shells", isDirectory: true)
        try FileManager.default.createDirectory(at: shells, withIntermediateDirectories: true)
        for name in ["bash", "zsh", "sh", "login"] {
            try Self.write("#!/bin/sh\nexit 0\n", to: shells.appendingPathComponent(name))
        }
        let engines = try #require(EngineInventory.parse(try Self.run(EngineInventory.command, shell: shell, home: home).stdout))
        #expect(engines == [.codex: EngineCLIStatus(installed: false), .opencode: EngineCLIStatus(installed: false),
                            .muse: EngineCLIStatus(installed: false)])
    }

    @Test("Probar Codex: la pregunta por stdin, en solo lectura, sin la clave de API y en una carpeta que se borra",
          arguments: LocalVaultTransport.shells)
    func codexTest(shell: String) throws {
        let home = try Self.home()
        defer { LocalShell.remove(home) }
        let result = try Self.run(EngineInventory.codexTestCommand, shell: shell, home: home, extra: "OPENAI_API_KEY=x ")
        let test = try #require(ClaudeEngineProbe.parseTest(result.stdout), "salida: \(result.stdout) \(result.stderr)")
        #expect(test.ok)
        let args = try String(contentsOf: home.appendingPathComponent("codex-args"), encoding: .utf8)
        #expect(args.hasPrefix("exec --skip-git-repo-check --sandbox read-only -o "))
        #expect(args.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(" -"))
        #expect(try String(contentsOf: home.appendingPathComponent("prompt.txt"), encoding: .utf8) == EngineInventory.testPrompt + "\n")
        #expect(!Self.exists(home, "key-leaked"), "usa la sesión de ChatGPT, como los agentes")
        let cwd = try String(contentsOf: home.appendingPathComponent("cwd.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(cwd.contains("argos-engine.") && !FileManager.default.fileExists(atPath: cwd))

        let wrong = try Self.home(Options(codexAnswer: "no puedo"))
        defer { LocalShell.remove(wrong) }
        #expect(ClaudeEngineProbe.parseTest(try Self.run(EngineInventory.codexTestCommand, shell: shell, home: wrong).stdout)?.ok == false)
    }

    @Test("Muse: la sesión por su archivo (sin leerlo) y la cuota del último turno", arguments: LocalVaultTransport.shells)
    func museSessionAndQuota(shell: String) throws {
        let future = (Int(Date().timeIntervalSince1970) + 3600) * 1000
        let usage = #"{"schema_version":1,"payload_type":"run.usage","payload":{"allowance":{"tier":null,"window":{"used_percent":12.5,"resets_at_ms":"#
            + "\(future)},\"weekly\":{\"used_percent\":3,\"resets_at_ms\":\(future)}}}}\n"
        let home = try Self.home(Options(museLoggedIn: true, museUsage: usage))
        defer { LocalShell.remove(home) }
        let engines = try #require(EngineInventory.parse(try Self.run(EngineInventory.command, shell: shell, home: home).stdout))
        #expect(engines[.muse] == EngineCLIStatus(installed: true, version: "1.5.1", session: .meta, quota: 12))
    }

    @Test("Probar OpenCode y Muse: sin escribir, con el modelo de los encargos y en una carpeta que se borra",
          arguments: LocalVaultTransport.shells)
    func openCodeAndMuseTests(shell: String) throws {
        let home = try Self.home(Options(museLoggedIn: true))
        defer { LocalShell.remove(home) }
        let openCode = try Self.run(EngineInventory.testCommand(.opencode), shell: shell, home: home)
        #expect(ClaudeEngineProbe.parseTest(openCode.stdout)?.ok == true, "salida: \(openCode.stdout) \(openCode.stderr)")
        let args = try String(contentsOf: home.appendingPathComponent("opencode-run-args"), encoding: .utf8)
        #expect(args.trimmingCharacters(in: .whitespacesAndNewlines)
            == "run --format json --agent plan -m \(OpenCodeAgentScript.defaultModel)")
        #expect(try String(contentsOf: home.appendingPathComponent("opencode-prompt.txt"), encoding: .utf8)
            == EngineInventory.testPrompt + "\n")

        let muse = try Self.run(EngineInventory.testCommand(.muse), shell: shell, home: home)
        #expect(ClaudeEngineProbe.parseTest(muse.stdout)?.ok == true, "salida: \(muse.stdout) \(muse.stderr)")
        let museArgs = try String(contentsOf: home.appendingPathComponent("muse-args"), encoding: .utf8)
        #expect(museArgs.hasPrefix("exec --json --trust-workspace --approval-mode never --disable-write --no-session-log --prompt-file "))
        #expect(try String(contentsOf: home.appendingPathComponent("muse-prompt.txt"), encoding: .utf8)
            == EngineInventory.testPrompt + "\n")
        for file in ["opencode-cwd.txt", "muse-cwd.txt"] {
            let cwd = try String(contentsOf: home.appendingPathComponent(file), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(cwd.contains("argos-engine.") && !FileManager.default.fileExists(atPath: cwd))
        }
    }

    @Test("Lectura cortada, datos desconocidos y lo que dice cada fila")
    func parsingAndSummary() throws {
        #expect(EngineInventory.parse("ARGOS_ENGINES codex present yes\n") == nil, "cortada")
        let odd = try #require(EngineInventory.parse("""
        ARGOS_ENGINES grok present yes
        ARGOS_ENGINES codex present yes
        ARGOS_ENGINES codex session raro
        ARGOS_ENGINES codex sandbox quizá
        ARGOS_ENGINES codex present no
        ARGOS_ENGINES_END
        """))
        #expect(odd == [.codex: EngineCLIStatus(installed: true)], "lo que no se conoce se ignora; gana el primer dato")

        let codex = EngineCLIStatus(installed: true, version: "0.179.0", session: .chatGPT, sandbox: true)
        var summary = EngineCLISummary(cli: .codex, status: codex, test: nil)
        #expect(summary.state == "listo · 0.179.0" && summary.stateTone == .ok && summary.session == "ChatGPT")
        #expect(summary.headless == "sin probar" && summary.testable)
        #expect(summary.notes.contains("agente aparte"))
        var limited = codex
        limited.sandbox = false
        #expect(EngineCLISummary(cli: .codex, status: limited, test: nil).notes.contains("«Todos los permisos»"))
        summary = EngineCLISummary(cli: .codex, status: EngineCLIStatus(installed: true, session: .loggedOut),
                                   test: nil)
        #expect(summary.state == "sin sesión" && !summary.testable && summary.notes.contains("codex login --device-auth"))
        let failed = ClaudeEngineTest(ok: false, at: Date(), seconds: 75)
        #expect(EngineCLISummary(cli: .codex, status: codex, test: failed).headlessTone == .problem)

        summary = EngineCLISummary(cli: .opencode, status: EngineCLIStatus(installed: true, version: "2.6.6",
                                                                           providers: ["minimax-coding-plan", "deepseek"]),
                                   test: ClaudeEngineTest(ok: true, at: Date(), seconds: 9))
        #expect(summary.state == "listo · 2.6.6" && summary.session == "minimax-coding-plan, deepseek" && summary.testable)
        #expect(summary.headlessTone == .ok && summary.notes.contains("MiniMax") && summary.notes.contains("frenados"))
        summary = EngineCLISummary(cli: .opencode, status: EngineCLIStatus(installed: true, providers: []), test: nil)
        #expect(summary.state == "sin proveedores" && summary.notes.contains("opencode auth login") && !summary.testable)
        summary = EngineCLISummary(cli: .muse, status: EngineCLIStatus(installed: true, version: "1.5.1", session: .loggedOut),
                                   test: nil)
        #expect(summary.state == "sin sesión" && summary.notes.contains("muse login") && !summary.testable)
        summary = EngineCLISummary(cli: .muse, status: EngineCLIStatus(installed: true, version: "1.5.1", session: .meta, quota: 12),
                                   test: nil)
        #expect(summary.state == "listo · 1.5.1" && summary.session == "cuenta de Meta · 12 % de cuota" && summary.testable)
        #expect(summary.notes.contains("agente aparte"))
        summary = EngineCLISummary(cli: .muse, status: EngineCLIStatus(installed: true, version: "1.5.1"), test: nil)
        #expect(summary.state == "instalado · 1.5.1" && summary.session == "no se pudo saber" && summary.testable)
        #expect(EngineCLISummary(cli: .muse, status: EngineCLIStatus(installed: false), test: nil).state == "no instalado")
        #expect(EngineCLISummary(cli: .codex, status: nil, test: nil).state == "no se pudo comprobar")
    }

    @Test("Los agentes buscan cada CLI en los mismos sitios que Motores")
    func sameCodexPaths() {
        #expect(SSHService.locateCodexScript.contains(EngineCLI.codex.fallbackPaths.joined(separator: " ")))
        for cli in EngineCLI.allCases {
            #expect(SSHService.locateScript(cli).contains(cli.fallbackPaths.joined(separator: " ")))
            #expect(SSHService.locateScript(cli).contains("command -v \(cli.rawValue)'"))
        }
    }

    @MainActor
    @Test("El modelo lee los CLI, prueba cada uno donde tiene sesión y recuerda el resultado por motor")
    func modelFlow() async throws {
        let home = try Self.home(Options(sandboxWorks: true))
        defer { LocalShell.remove(home) }
        let suite = "argos-tests-engines-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let candidate = WorkHubCandidate(id: id, name: "dev", host: "127.0.0.1", port: 22, user: "victor", fingerprint: nil,
                                         transport: FakeShellsTransport(home: home))
        let model = ClaudeEnginesModel(candidates: [candidate], defaults: defaults)
        await model.load()
        let server = try #require(model.servers.first)
        #expect(server.engines?[.codex]?.session == .apiKey && server.enginesError == nil)
        #expect(server.summary(for: .opencode).session == "minimax-coding-plan, venice, deepseek")
        await model.testAll()
        #expect(model.servers.first?.cliTests[.codex]?.ok == true)
        #expect(model.servers.first?.cliTests[.opencode]?.ok == true)
        #expect(model.servers.first?.cliTests[.muse] == nil, "Muse sin sesión no se prueba")
        #expect(ClaudeEnginesModel.storedTest(id, engine: "codex", in: defaults)?.ok == true)
        #expect(ClaudeEnginesModel.storedTest(id, in: defaults) == nil, "Claude y Codex se recuerdan aparte")

        let reopened = ClaudeEnginesModel(candidates: [candidate], defaults: defaults)
        #expect(reopened.servers.first?.cliTests[.codex]?.ok == true)
        #expect(reopened.servers.first?.cliTests[.opencode]?.ok == true)
    }
}

/// `sh` local con los shells de mentira de `EngineInventoryTests.home`.
private struct FakeShellsTransport: WorkTransport {
    let home: URL

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        // Con el PATH de mentira delante, `sh` sería el shell falso: va por su ruta.
        let absolute = command.hasPrefix("sh -c ") ? "/bin/" + command : command
        let result = try LocalShell.run(EngineInventoryTests.environment(home) + absolute, home: home)
        return WorkCommandOutput(stdout: result.stdout, stderr: result.stderr, exitCode: Int(result.exitCode))
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        throw WorkLogError.failed("sin stdin")
    }
}
