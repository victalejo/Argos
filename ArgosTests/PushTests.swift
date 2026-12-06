//
//  PushTests.swift
//  ArgosTests
//
//  Avisos push opcionales: el script del servidor (ejecutado de verdad con sh y dash y un
//  `curl` simulado), el hook en settings.json y las reglas puras del relay y de push.conf.
//

import Foundation
import Testing
@testable import Argos

@Suite("Push: script del servidor", .serialized)
struct PushScriptTests {

    final class Box {
        let home: URL
        let shell: String
        init(shell: String, conf: String?) throws {
            self.shell = shell
            home = try LocalShell.makeTemporaryDirectory()
            let bin = home.appendingPathComponent("bin", isDirectory: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: home.appendingPathComponent(".config/argos"), withIntermediateDirectories: true)
            // `curl` simulado: apunta sus argumentos y lo que recibe por stdin (la petición).
            let fake = """
                #!/bin/sh
                printf '%s\\n' "$@" >> "$HOME/curl-args"
                cat >> "$HOME/curl-stdin"
                printf '\\n--\\n' >> "$HOME/curl-stdin"
                """
            try fake.write(to: bin.appendingPathComponent("curl"), atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("curl").path)
            if let conf { try conf.write(to: home.appendingPathComponent(".config/argos/push.conf"), atomically: true, encoding: .utf8) }
        }

        func run(event: String, cwd: String = "/srv/mi proyecto", extra: String = "") throws -> Int32 {
            let json = #"{"session_id":"s","cwd":"\#(cwd)","hook_event_name":"\#(event)","message":"SECRETO: Claude necesita permiso para rm -rf\#(extra)"}"#
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-c", PushScript.source, PushScript.processName]
            process.environment = ["HOME": home.path, "PATH": "\(home.path)/bin:/usr/bin:/bin"]
            let input = Pipe()
            process.standardInput = input
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            input.fileHandleForWriting.write(Data(json.utf8))
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            return process.terminationStatus
        }

        var stdin: String { (try? String(contentsOf: home.appendingPathComponent("curl-stdin"), encoding: .utf8)) ?? "" }
        var args: String { (try? String(contentsOf: home.appendingPathComponent("curl-args"), encoding: .utf8)) ?? "" }
        func resetThrottle() { try? FileManager.default.removeItem(at: home.appendingPathComponent(".config/argos/push.last")) }
        func close() { LocalShell.remove(home) }
    }

    static let conf = "https://relay.example.com\tdev123.sec_ret-1\n"

    @Test("Stop → «done» con el nombre del proyecto; el secreto va por stdin y nunca en los argumentos",
          arguments: CheckpointRepo.shells)
    func stopSendsDone(shell: String) throws {
        let box = try Box(shell: shell, conf: Self.conf)
        defer { box.close() }
        #expect(try box.run(event: "Stop") == 0)
        #expect(box.stdin.contains(#"url = "https://relay.example.com/v1/notify""#))
        #expect(box.stdin.contains(#"header = "Authorization: Bearer dev123.sec_ret-1""#))
        #expect(box.stdin.contains(#"data = "{\"kind\":\"done\",\"project\":\"mi proyecto\"}""#), Comment(rawValue: box.stdin))
        #expect(!box.args.contains("sec_ret") && !box.args.contains("relay.example"), "nada sensible en `ps`")
        #expect(!box.stdin.contains("SECRETO") && !box.stdin.contains("rm -rf"), "el mensaje de Claude nunca sale")
    }

    @Test("Notification → «needs»; otros eventos no avisan; sin conf o sin curl no hace nada")
    func kindsAndSilence() throws {
        let box = try Box(shell: "/bin/sh", conf: Self.conf)
        defer { box.close() }
        #expect(try box.run(event: "Notification") == 0)
        #expect(box.stdin.contains(#"\"kind\":\"needs\""#))
        #expect(try box.run(event: "PreToolUse") == 0)
        #expect(box.stdin.components(separatedBy: "\n--\n").filter { !$0.isEmpty }.count == 1)

        let none = try Box(shell: "/bin/sh", conf: nil)
        defer { none.close() }
        #expect(try none.run(event: "Stop") == 0 && none.stdin.isEmpty)
    }

    @Test("Un aviso idéntico seguido no se repite; otro tipo o proyecto sí")
    func throttles() throws {
        let box = try Box(shell: "/bin/sh", conf: Self.conf)
        defer { box.close() }
        _ = try box.run(event: "Stop")
        _ = try box.run(event: "Stop")
        _ = try box.run(event: "Stop", cwd: "/srv/otro")
        _ = try box.run(event: "Notification")
        #expect(box.stdin.components(separatedBy: "\n--\n").filter { !$0.isEmpty }.count == 3)
    }

    @Test("names=0 no manda el nombre; varios dispositivos; solo https y tokens seguros")
    func optionsAndValidation() throws {
        let conf = """
            https://a.example.com\tidA.secA\tnames=0
            http://inseguro.example.com\tidB.secB
            https://c.example.com/ruta\tidC.sec"malo
            https://d.example.com/\tidD.secD
            """ + "\n"
        let box = try Box(shell: "/bin/sh", conf: conf)
        defer { box.close() }
        _ = try box.run(event: "Stop")
        let sent = box.stdin
        #expect(sent.contains(#"Bearer idA.secA"#) && sent.contains(#"\"project\":\"\""#))
        #expect(sent.contains(#"Bearer idD.secD"#) && sent.contains(#"url = "https://d.example.com/v1/notify""#))
        #expect(!sent.contains("inseguro") && !sent.contains("idC"), "http y tokens con comillas se ignoran")
    }

    @Test("Un nombre con comillas o barras no rompe el JSON")
    func sanitizesProjectName() throws {
        let box = try Box(shell: "/bin/sh", conf: Self.conf)
        defer { box.close() }
        _ = try box.run(event: "Stop", cwd: #"/srv/a$(x)`y`b"#)
        #expect(!box.stdin.contains("$(") && !box.stdin.contains("`"))
        #expect(box.stdin.contains(#"\"project\":\"axyb\""#), Comment(rawValue: box.stdin))
    }
}

@Suite("Push: hook y reglas")
struct PushRulesTests {

    @Test("El hook va aparte del indicador y de los puntos y se quita limpio")
    func hookInstaller() throws {
        let status = ClaudeHookInstaller.installing(into: [:])
        let withCheckpoint = CheckpointHookInstaller.installing(into: status)
        let withPush = PushHookInstaller.installing(into: withCheckpoint)
        #expect(PushHookInstaller.isInstalled(in: withPush) && PushHookInstaller.hasAny(in: withPush))
        #expect(CheckpointHookInstaller.isInstalled(in: withPush))
        let removed = PushHookInstaller.removing(from: withPush)
        #expect(!PushHookInstaller.hasAny(in: removed))
        #expect(try ClaudeHookInstaller.serialize(removed) == ClaudeHookInstaller.serialize(withCheckpoint), "quitarlo deja lo demás intacto")
        #expect(!PushHookInstaller.hasAny(in: status), "el indicador solo no lo instala")
        let twice = PushHookInstaller.installing(into: withPush)
        #expect(try ClaudeHookInstaller.serialize(twice) == ClaudeHookInstaller.serialize(withPush), "idempotente")
        #expect(PushHookInstaller.command.hasSuffix("# argos-push") && !PushHookInstaller.command.contains("argos-claude-status"))
    }

    @Test("Dirección del relay: solo https, sin consulta ni credenciales, canónica")
    func relayURL() throws {
        #expect(try PushRelayRules.validatedURL(" https://Relay.Example.com/ ").absoluteString == "https://relay.example.com")
        #expect(try PushRelayRules.validatedURL("https://r.workers.dev:8443/argos/").absoluteString == "https://r.workers.dev:8443/argos")
        for bad in ["http://r.example.com", "ftp://x", "https://", "https://u:p@r.example.com", "https://r.example.com/?a=1", "https://r.example.com/#x", "no es url", "https://r.example.com/a b", "https://ex\"ample.com"] {
            #expect(throws: PushRelayError.self, Comment(rawValue: bad)) { try PushRelayRules.validatedURL(bad) }
        }
        #expect(throws: PushRelayError.insecureURL) { try PushRelayRules.validatedURL("http://r.example.com") }
    }

    @Test("Registro: interpreta la respuesta y rechaza tokens raros")
    func registration() throws {
        let url = try PushRelayRules.validatedURL("https://r.example.com")
        let ok = try PushRelayRules.parseRegistration(Data(#"{"id":"abc_123","secret":"s-e_c"}"#.utf8), relayURL: url)
        #expect(ok.deviceID == "abc_123" && ok.confLine == "https://r.example.com\tabc_123.s-e_c")
        for bad in [#"{"id":"a b","secret":"x"}"#, #"{"id":"a","secret":"x\ny"}"#, #"{"id":"a"}"#, "no json", #"{"id":"","secret":"x"}"#] {
            #expect(throws: PushRelayError.badResponse, Comment(rawValue: bad)) { try PushRelayRules.parseRegistration(Data(bad.utf8), relayURL: url) }
        }
        let body = try PushRelayRules.registerBody(deviceToken: Data([0x0a, 0xff, 0x00]), sandbox: true)
        let decoded = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(decoded == ["token": "0aff00", "env": "sandbox"])
    }

    @Test("push.conf: añade, reemplaza por dispositivo, conserva los demás y se vacía al quitar el último")
    func confEditing() throws {
        let url = try PushRelayRules.validatedURL("https://r.example.com")
        let a = PushRelayCredentials(relayURL: url, deviceID: "idA", secret: "sa")
        var b = PushRelayCredentials(relayURL: url, deviceID: "idB", secret: "sb")
        b.includesProjectName = false
        var conf = PushRelayRules.addingDevice(a, to: "")
        conf = PushRelayRules.addingDevice(b, to: conf)
        #expect(conf == "https://r.example.com\tidA.sa\nhttps://r.example.com\tidB.sb\tnames=0\n")
        let renewed = PushRelayCredentials(relayURL: url, deviceID: "idA", secret: "nuevo")
        #expect(PushRelayRules.addingDevice(renewed, to: conf).contains("idA.nuevo") && !PushRelayRules.addingDevice(renewed, to: conf).contains("idA.sa"))
        #expect(PushRelayRules.containsDevice("idB", in: conf))
        #expect(PushRelayRules.removingDevice("idA", from: conf) == "https://r.example.com\tidB.sb\tnames=0\n")
        #expect(PushRelayRules.removingDevice("idB", from: PushRelayRules.removingDevice("idA", from: conf) ?? "") == nil)
        #expect(!PushRelayRules.containsDevice("idA", in: PushRelayRules.removingDevice("idA", from: conf) ?? ""))
    }
}
