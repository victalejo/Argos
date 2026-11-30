//
//  VaultHookTests.swift
//  ArgosTests
//
//  Los hooks de la bóveda tal como los ejecuta Claude Code (comando de settings.json con el
//  JSON del evento por stdin): `{{secret:NOMBRE}}` se cambia por `argos-secret exec` sin
//  que el valor aparezca en ningún sitio, se bloquea leer la bóveda y los archivos escritos
//  con `write`, y lo demás pasa sin tocar. También `SessionStart` y el instalador.
//

import Foundation
import Testing
@testable import Argos

@Suite("Bóveda: hooks de Claude Code", .serialized)
struct VaultHookTests {

    typealias Fixture = VaultScriptTests.Fixture

    static func updatedCommand(_ output: [String: Any]?) -> String? {
        (output?["updatedInput"] as? [String: Any])?["command"] as? String
    }

    @Test("{{secret:X}} se inyecta sin que el valor viaje y se conservan los demás campos", arguments: LocalVaultTransport.shells)
    func reescribe(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let output = try f.transport.preToolUse("Bash", [
            "command": #"echo "db={{secret:DB}} api={{secret:TOKEN}} otra vez {{secret:DB}}"; echo 'comillas' "$HOME" >/dev/null"#,
            "description": "Prueba", "timeout": 5000,
        ], cwd: f.project, mode: "bypassPermissions")
        #expect(output?["permissionDecision"] as? String == "allow")
        let input = try #require(output?["updatedInput"] as? [String: Any])
        #expect(input["description"] as? String == "Prueba")
        #expect(input["timeout"] as? Int == 5000)
        let command = try #require(input["command"] as? String)
        #expect(command.contains("exec --env ARGOS_SECRET_DB=DB --env ARGOS_SECRET_TOKEN=TOKEN --"))
        #expect(!command.contains(VaultScriptTests.secretValue))
        #expect(!command.contains("{{secret:"))

        // Lo reescrito se ejecuta de verdad: el valor llega y sale tachado.
        let run = try f.transport.run(command, cwd: f.project)
        #expect(run.exitCode == 0, "\(run.stderr)")
        #expect(run.stdout == "db=[secret:DB] api=[secret:TOKEN] otra vez [secret:DB]\n")
        VaultScriptTests.expectHidden(run, [VaultScriptTests.secretValue, "tok-abcdef-123456"])
    }

    @Test("Fuera del modo sin permisos, el comando reescrito se pregunta", arguments: LocalVaultTransport.shells)
    func preguntaSinBypass(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let output = try f.transport.preToolUse("Bash", ["command": "curl -u u:{{secret:TOKEN}} x"], cwd: f.project)
        #expect(output?["permissionDecision"] as? String == "ask")
        #expect(Self.updatedCommand(output)?.contains("ARGOS_SECRET_TOKEN") == true)
    }

    @Test("Comillas simples, saltos y barras del comando original sobreviven", arguments: LocalVaultTransport.shells)
    func comillas(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let original = "printf '%s\\n' 'it'\"'\"'s' \"{{secret:TOKEN}}\"\necho \"a\\\\b\""
        let output = try f.transport.preToolUse("Bash", ["command": original], cwd: f.project, mode: "bypassPermissions")
        let command = try #require(Self.updatedCommand(output))
        let run = try f.transport.run(command, cwd: f.project)
        // Lo reescrito corre con bash: se compara con bash.
        let plain = original.replacingOccurrences(of: "{{secret:TOKEN}}", with: "[secret:TOKEN]")
        let expected = try f.transport.run("bash -c " + ShellQuoting.singleQuoted(plain), cwd: f.project)
        #expect(run.stdout == expected.stdout)
    }

    @Test("Se bloquea leer la bóveda, la clave y los modos de la app", arguments: LocalVaultTransport.shells)
    func bloqueos(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let home = f.transport.home.path
        let denied: [(String, [String: Any])] = [
            ("Bash", ["command": "cat ~/.config/argos/vault/secrets/DB/value"]),
            ("Bash", ["command": "ls /dev/shm/argos-vault-1000"]),
            ("Read", ["file_path": "\(home)/.config/argos/vault/run/key"]),
            ("Grep", ["pattern": "x", "path": "\(home)/.config/argos/vault"]),
            ("Bash", ["command": "~/.config/argos/bin/argos-secret dump"]),
            ("Bash", ["command": "argos-secret  unlock < x"]),
            ("Write", ["file_path": "\(home)/.config/argos/bin/argos-secret", "content": "x"]),
        ]
        for (tool, input) in denied {
            let output = try f.transport.preToolUse(tool, input, cwd: f.project)
            #expect(output?["permissionDecision"] as? String == "deny", "\(tool) \(input)")
        }
        let allowed: [(String, [String: Any])] = [
            ("Bash", ["command": "git status && ls -la"]),
            ("Bash", ["command": "~/.config/argos/bin/argos-secret list"]),
            ("Read", ["file_path": "\(f.project.path)/main.go"]),
            ("WebFetch", ["url": "https://example.com/.config/argos/vault"]),
        ]
        for (tool, input) in allowed {
            #expect(try f.transport.preToolUse(tool, input, cwd: f.project) == nil, "\(tool) \(input)")
        }
    }

    @Test("Los archivos escritos con write quedan protegidos (no .envrc ni otros)", arguments: LocalVaultTransport.shells)
    func archivosProtegidos(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        #expect(try f.transport.cli(["write", ".env", "DB_PASSWORD=DB"], cwd: f.project).exitCode == 0)
        let env = try String(contentsOf: f.transport.home.appendingPathComponent("\(VaultScript.directory)/files"), encoding: .utf8)
            .split(separator: "\n").map(String.init).first ?? ""
        let denied: [(String, [String: Any], URL)] = [
            ("Read", ["file_path": env], f.project),
            ("Edit", ["file_path": env, "old_string": "a", "new_string": "b"], f.project),
            ("Bash", ["command": "cat .env"], f.project),
            ("Bash", ["command": "grep PASS ./.env | head"], f.project),
            ("Bash", ["command": "source ../.env"], try f.transport.folder("proyectos/mi app/src")),
            ("Bash", ["command": "argos-secret write .env X=DB; cat .env"], f.project),
        ]
        for (tool, input, cwd) in denied {
            let output = try f.transport.preToolUse(tool, input, cwd: cwd)
            #expect(output?["permissionDecision"] as? String == "deny", "\(tool) \(input)")
        }
        let allowed: [(String, [String: Any], URL)] = [
            ("Bash", ["command": "cat .envrc .env.example"], f.project),
            ("Bash", ["command": "cat .env"], f.other),
            ("Bash", ["command": "~/.config/argos/bin/argos-secret write .env API=TOKEN"], f.project),
        ]
        for (tool, input, cwd) in allowed {
            #expect(try f.transport.preToolUse(tool, input, cwd: cwd) == nil, "\(tool) \(input)")
        }
    }

    @Test("Sin bóveda en el servidor los hooks no dicen nada")
    func sinBoveda() throws {
        let transport = try LocalVaultTransport(shell: "/bin/sh")
        let script = URL(fileURLWithPath: transport.installedScript)
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try VaultScript.source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        #expect(try transport.preToolUse("Bash", ["command": "echo {{secret:X}}"], cwd: transport.home) == nil)
        #expect(try transport.runHook(event: "SessionStart", json: ["cwd": transport.home.path], cwd: transport.home).stdout.isEmpty)
        // Ni siquiera con el script ausente.
        try FileManager.default.removeItem(at: script)
        #expect(try transport.preToolUse("Bash", ["command": "ls"], cwd: transport.home) == nil)
    }

    @Test("SessionStart cuenta a Claude qué secretos hay aquí, sin valores", arguments: LocalVaultTransport.shells)
    func contexto(shell: String) async throws {
        let f = try await Fixture(shell: shell, approval: true)
        let inside = try f.transport.runHook(event: "SessionStart", json: ["cwd": f.project.path], cwd: f.project).stdout
        #expect(inside.contains("DB (proyecto, pide aprobacion), TOKEN (global)"))
        #expect(inside.contains("{{secret:NOMBRE}}"))
        #expect(!inside.contains(VaultScriptTests.secretValue))
        let outside = try f.transport.runHook(event: "SessionStart", json: ["cwd": f.other.path], cwd: f.other).stdout
        #expect(outside.contains("TOKEN (global)") && !outside.contains("DB"))
        let dash = try f.transport.cli(["context"], cwd: f.project, stdin: Data("{}".utf8))
        #expect(dash.stdout == inside)
    }

    // MARK: - Instalador

    @Test func elInstaladorConservaLoAjenoYEsIdempotente() throws {
        let user: [String: Any] = [
            "model": "opus",
            "hooks": ["PreToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": "mi-hook"]]]]],
        ]
        let installed = VaultHookInstaller.installing(into: user)
        #expect(VaultHookInstaller.isInstalled(in: installed))
        #expect(VaultHookInstaller.hasAny(in: installed))
        #expect(!VaultHookInstaller.isInstalled(in: user))
        let pre = (installed["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]
        #expect(pre?.count == 2)
        #expect(pre?.first?["matcher"] as? String == "Bash")
        #expect(pre?.last?["matcher"] as? String == VaultHookInstaller.toolMatcher)
        let twice = VaultHookInstaller.installing(into: installed)
        #expect(((twice["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]])?.count == 2)
        let removed = VaultHookInstaller.removing(from: installed)
        #expect(NSDictionary(dictionary: removed).isEqual(to: user))
    }

    @Test("Desbloquear instala los hooks en settings.json", arguments: LocalVaultTransport.shells)
    func desbloquearInstala(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let data = try Data(contentsOf: f.transport.settingsURL)
        let settings = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(VaultHookInstaller.isInstalled(in: settings))
    }
}
