//
//  ClaudeAssistScriptTests.swift
//  ArgosTests
//
//  El script de las ayudas con Claude ejecutado de verdad con /bin/sh (y dash si lo hay)
//  y un `claude` simulado: el prompt llega por stdin (exacto, aunque stdin siga abierto),
//  nunca en la línea de órdenes; aislado y sin herramientas; plazo, topes y reserva para
//  un CLI viejo.
//

import Foundation
import Testing
@testable import Argos

@Suite("Ayudas con Claude: script remoto", .serialized)
struct ClaudeAssistScriptTests {

    static let fakeClaude = #"""
        #!/bin/sh
        printf '%s\n' "$*" >> "$HOME/claude-args"
        pwd > "$HOME/claude-cwd"
        printf '%s|%s\n' "${CLAUDE_CODE_OAUTH_TOKEN:-}" "${ANTHROPIC_API_KEY:-}" > "$HOME/claude-env"
        cat > "$HOME/claude-stdin"
        case "$(cat "$HOME/claude-mode" 2>/dev/null)" in
          echo) printf 'Respuesta: '; cat "$HOME/claude-stdin" ;;
          hang) exec sleep 30 ;;
          huge) i=0; while [ $i -lt 4000 ]; do printf '0123456789012345678901234567890123456789\n'; i=$((i+1)); done ;;
          oldcli)
            case "$*" in *--settings*) echo "error: unknown option '--settings'" >&2; exit 1 ;; esac
            echo "reserva" ;;
          fail) echo "algo falló" >&2; exit 2 ;;
          *) echo "hola" ;;
        esac
        """#

    final class Box {
        let home: URL
        let claude: URL

        init(mode: String) throws {
            home = try LocalShell.makeTemporaryDirectory()
            let bin = home.appendingPathComponent("bin", isDirectory: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            claude = bin.appendingPathComponent("claude")
            try ClaudeAssistScriptTests.fakeClaude.write(to: claude, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
            try mode.write(to: home.appendingPathComponent("claude-mode"), atomically: true, encoding: .utf8)
        }

        deinit { LocalShell.remove(home) }

        func read(_ name: String) -> String {
            (try? String(contentsOf: home.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }

        /// Ejecuta el script con `shell` mandándole `payload` por stdin, que se deja ABIERTO
        /// hasta que termina (como hace la app con `runAgentExec`).
        func run(shell: String, payload: [UInt8], seconds: Int = 20, environment extra: [String: String] = [:]) throws -> String {
            let script = ClaudeAssistScript.command(claudePath: claude.path, seconds: seconds)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-c", script]
            var environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "TMPDIR": home.path, "ANTHROPIC_API_KEY": "clave-api"]
            environment.merge(extra) { _, new in new }
            process.environment = environment
            process.currentDirectoryURL = home
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            input.fileHandleForWriting.write(Data(payload))
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try? input.fileHandleForWriting.close()
            return String(decoding: data, as: UTF8.self)
        }
    }

    static var shells: [String] {
        ["/bin/sh", "/bin/dash"].filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @Test(arguments: shells)
    func elPromptLlegaPorStdinYNuncaEnLaLineaDeOrdenes(shell: String) throws {
        let box = try Box(mode: "echo")
        let prompt = "Explica esto:\nlínea con ñ y 'comillas' y $(rm -rf /)\n"
        let output = try box.run(shell: shell, payload: ClaudeAssistScript.stdinPayload(oauthToken: "tok-123", prompt: prompt))
        #expect(ClaudeAssistScript.parse(output) == .success("Respuesta: " + prompt.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(box.read("claude-stdin") == prompt)
        let args = box.read("claude-args")
        #expect(!args.contains("Explica"), "el prompt no va en argv")
        #expect(!args.contains("tok-123"), "el token no va en argv")
        #expect(args.contains("--model haiku"))
        #expect(args.contains("--permission-mode dontAsk"))
        #expect(args.contains("--tools  "), "--tools vacío: sin herramientas")
        #expect(args.contains("disableAllHooks"))
        #expect(args.contains("--strict-mcp-config"))
        #expect(args.contains("--no-session-persistence"))
        #expect(args.contains("--disallowedTools Bash,"))
        #expect(box.read("claude-env") == "tok-123|\n", "suscripción: token exportado y sin ANTHROPIC_API_KEY")
        let cwd = box.read("claude-cwd").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(cwd.contains("argos-assist."), "corre desde una carpeta temporal propia")
        #expect(!FileManager.default.fileExists(atPath: cwd), "la carpeta temporal se borra")
    }

    @Test(arguments: shells)
    func plazoVencido(shell: String) throws {
        let box = try Box(mode: "hang")
        let start = Date()
        let output = try box.run(shell: shell, payload: ClaudeAssistScript.stdinPayload(oauthToken: nil, prompt: "hola"), seconds: 5)
        #expect(ClaudeAssistScript.parse(output) == .failure(.timeout))
        #expect(Date().timeIntervalSince(start) < 15, "no espera a que el claude colgado termine")
        #expect(!box.read("claude-args").contains("plan"), "un plazo vencido no reintenta")
    }

    @Test(arguments: shells)
    func salidaAcotada(shell: String) throws {
        let box = try Box(mode: "huge")
        let output = try box.run(shell: shell, payload: ClaudeAssistScript.stdinPayload(oauthToken: nil, prompt: "hola"))
        guard case .success(let text) = ClaudeAssistScript.parse(output) else {
            Issue.record("esperaba respuesta")
            return
        }
        #expect(text.utf8.count <= ClaudeAssistScript.maxOutputBytes)
    }

    @Test(arguments: shells)
    func cliViejoReintentaEnModoPlanSinAmpliar(shell: String) throws {
        let box = try Box(mode: "oldcli")
        let output = try box.run(shell: shell, payload: ClaudeAssistScript.stdinPayload(oauthToken: nil, prompt: "hola"))
        #expect(ClaudeAssistScript.parse(output) == .success("reserva"))
        let calls = box.read("claude-args").split(separator: "\n")
        #expect(calls.count == 2)
        #expect(calls.last?.contains("--permission-mode plan") == true)
        #expect(calls.last?.contains("--disallowedTools Bash,") == true)
    }

    @Test(arguments: shells)
    func errorDeClaude(shell: String) throws {
        let box = try Box(mode: "fail")
        let output = try box.run(shell: shell, payload: ClaudeAssistScript.stdinPayload(oauthToken: nil, prompt: "hola"))
        #expect(ClaudeAssistScript.parse(output) == .failure(.failed("algo falló")))
    }

    @Test(arguments: shells)
    func entradaMalFormadaODemasiadoGrande(shell: String) throws {
        let box = try Box(mode: "echo")
        let bad = ClaudeAgentCommand.tokenLine(nil) + Array("abc\nhola".utf8)
        #expect(ClaudeAssistScript.parse(try box.run(shell: shell, payload: bad)) == .failure(.badInput))
        let tooBig = ClaudeAgentCommand.tokenLine(nil) + Array("\(ClaudeAssistScript.maxInputBytes + 1)\nx".utf8)
        #expect(ClaudeAssistScript.parse(try box.run(shell: shell, payload: tooBig)) == .failure(.badInput))
        #expect(box.read("claude-args").isEmpty, "no llega a llamar a claude")
    }

    @Test func cargaRecortadaSinPartirCaracteres() {
        let prompt = String(repeating: "ñ", count: ClaudeAssistScript.maxInputBytes)
        let payload = ClaudeAssistScript.stdinPayload(oauthToken: "t", prompt: prompt)
        let text = String(decoding: payload, as: UTF8.self)
        let lines = text.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        #expect(lines[0] == "t")
        #expect(Int(lines[1]) == ClaudeAssistScript.maxInputBytes)
        #expect(lines[2].utf8.count == ClaudeAssistScript.maxInputBytes)
        #expect(lines[2].allSatisfy { $0 == "ñ" })
    }

    @Test func modeloNoValidoUsaElDePorDefecto() {
        let command = ClaudeAssistScript.command(claudePath: "/c", model: "haiku; rm -rf /")
        #expect(command.contains("--model haiku "))
        #expect(!command.contains("haiku;"))
        #expect(ClaudeAssistScript.isValidModel("claude-haiku-4-5"))
    }

    @Test func lecturaDeLaSalida() {
        #expect(ClaudeAssistScript.parse("sin marcador") == .failure(.noResponse))
        #expect(ClaudeAssistScript.parse("\nARGOS_AS_EXIT:0\n") == .failure(.empty))
        #expect(ClaudeAssistScript.parse("dice ARGOS_AS_EXIT:9 dentro\nok\nARGOS_AS_EXIT:0\n") == .success("dice ARGOS_AS_EXIT:9 dentro\nok"))
    }
}
