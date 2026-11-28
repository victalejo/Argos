//
//  CommandWatchTests.swift
//  ArgosTests
//
//  «Avísame cuando termine»: parseo del `.done` y de la sección del sondeo, respuesta de
//  `arm`, saneado y resumen de la orden, textos del aviso, registro de entregados y el
//  bloque del hook en los rc.
//

import Foundation
import Testing
@testable import Argos

@Suite("Avísame cuando termine (lógica)")
struct CommandWatchTests {

    static let sample = """
        argos-watch 1
        id=0123456789abcdef
        reason=done
        exit=1
        session=web
        window=2
        command=npm run build --prod
        started=1800000000
        finished=1800000192
        """

    @Test func leeUnDoneCompleto() throws {
        let done = try #require(CommandWatchDone(text: Self.sample))
        #expect(done.id == "0123456789abcdef")
        #expect(done.reason == .done && done.exitCode == 1 && done.failed)
        #expect(done.session == "web" && done.window == 2)
        #expect(done.title == "npm run build")
        #expect(done.duration == 192)
    }

    @Test func rechazaLoQueNoEsDeFiar() {
        #expect(CommandWatchDone(text: Self.sample.replacingOccurrences(of: "argos-watch 1", with: "argos-watch 2")) == nil,
                "versión más nueva")
        #expect(CommandWatchDone(text: Self.sample.replacingOccurrences(of: "id=0123456789abcdef", with: "id=../../x")) == nil)
        #expect(CommandWatchDone(text: Self.sample.replacingOccurrences(of: "reason=done", with: "reason=boom")) == nil)
        #expect(CommandWatchDone(text: Self.sample, expectedID: "ffffffffffffffff") == nil, "id distinto del archivo")
        let odd = Self.sample
            .replacingOccurrences(of: "exit=1", with: "exit=999")
            .replacingOccurrences(of: "window=2", with: "window=-1")
            .replacingOccurrences(of: "started=1800000000", with: "started=1900000000")
        let done = CommandWatchDone(text: odd)
        #expect(done?.exitCode == nil && done?.window == nil && done?.started == nil)
        #expect(done?.failed == false, "sin código no es un fallo")
    }

    @Test func saneaControlesBidiYLongitud() {
        let nasty = "rm\u{202E}fdp.exe\u{0007}\t x\u{200F}y"
        #expect(CommandWatchText.clean(nasty, limit: 100) == "rmfdp.exe xy")
        #expect(CommandWatchText.clean(String(repeating: "a", count: 500), limit: 300).count == 300)
        #expect(CommandWatchText.clean("👩‍💻 ok", limit: 10) == "👩‍💻 ok", "el ZWJ de los emojis se conserva")
        let done = CommandWatchDone(text: Self.sample.replacingOccurrences(of: "session=web", with: "session=a\u{202E}b"))
        #expect(done?.session == "ab")
    }

    @Test(arguments: [
        ("npm run build", "npm run build"),
        ("TOKEN=abc make build", "make build"),
        ("mysql -psecreto db", "mysql"),
        ("/usr/bin/python3 -m pytest tests", "python3"),
        ("pytest tests/test_x.py", "pytest"),
        ("cargo test --release", "cargo test"),
        ("git push origin main extra", "git push origin"),
        ("curl 'https://x?token=1'", "curl"),
        ("", ""),
    ])
    func resumeLaOrden(command: String, expected: String) {
        #expect(CommandWatchText.summary(of: command) == expected)
    }

    @Test func seccionDelSondeo() {
        let lines = [
            "watch|00000000000000aa|1|api",
            "watch|zz|1|malo",
            "watch|00000000000000aa|1|api",
            "@@watch 0123456789abcdef",
        ] + Self.sample.components(separatedBy: "\n") + [
            "@@watch 0123456789abcdef",
        ] + Self.sample.components(separatedBy: "\n") + [
            "@@watch 1111111111111111",
            "basura",
        ]
        let poll = CommandWatchPoll.parse(lines: lines)
        #expect(poll.active == [CommandWatchActive(id: "00000000000000aa", session: "api", window: 1)])
        #expect(poll.finished.map(\.id) == ["0123456789abcdef"], "repetido una vez; lo inválido fuera")
        let output = "@@argos-poll:watches\n" + lines.joined(separator: "\n") + "\n@@argos-poll:end\n"
        #expect(WorkspacePollCommand.parse(output, requested: [.watches]).commandWatches == poll)
        #expect(WorkspacePollCommand.script(for: [.watches]).contains("watch.sh\" list"))
    }

    @Test func respuestaDeArmar() {
        #expect(CommandWatchArmResult.parse("armed 00000000000000aa 1\n") == .armed(id: "00000000000000aa", hasExitCode: true))
        #expect(CommandWatchArmResult.parse("ruido\narmed 00000000000000aa 0") == .armed(id: "00000000000000aa", hasExitCode: false))
        #expect(CommandWatchArmResult.parse("already 00000000000000bb") == .alreadyWatching(id: "00000000000000bb"))
        #expect(CommandWatchArmResult.parse("idle") == .idle)
        #expect(CommandWatchArmResult.parse("error no-pane") == .noPane)
        #expect(CommandWatchArmResult.parse("armed ../x 1") == .failed("armed ../x 1"))
    }

    @Test func textosDelAviso() throws {
        var done = try #require(CommandWatchDone(text: Self.sample))
        #expect(CommandWatchNotice.title(done) == "❌ npm run build falló (1)")
        let notice = CommandWatchNotice.make(done, serverName: "dev", hideNames: false)
        #expect(notice.body == "web · ventana 2 · 3 min 12 s · dev")
        let locked = CommandWatchNotice.make(done, serverName: "dev", hideNames: true)
        #expect(!locked.title.contains("npm") && !locked.body.contains("web") && !locked.body.contains("dev"))
        done = CommandWatchDone(
            id: done.id, reason: .done, exitCode: nil, session: "s", window: nil, command: "make",
            started: nil, finished: done.finished
        )
        #expect(CommandWatchNotice.title(done) == "✅ make terminó")
        #expect(CommandWatchNotice.formatDuration(45) == "45 s")
        #expect(CommandWatchNotice.formatDuration(7500) == "2 h 5 min")
        #expect(CommandWatchNotice.attentionDetail(done) == "make · terminó")
    }

    @Test func entraEnLaBandeja() throws {
        let failed = try #require(CommandWatchDone(text: Self.sample))
        let ok = try #require(CommandWatchDone(text: Self.sample
            .replacingOccurrences(of: "id=0123456789abcdef", with: "id=00000000000000ff")
            .replacingOccurrences(of: "exit=1", with: "exit=0")))
        let server = UUID()
        var inbox = AttentionInbox()
        inbox.absorb(serverID: server, finishedCommands: [ok, failed])
        let items = AttentionList.build(inbox: inbox, servers: [])
        #expect(items.map(\.kind) == [.commandFailed, .commandFinished], "un fallo va antes")
        #expect(items.first?.destination == .terminal(SessionHandle(serverID: server, sessionID: "web"), window: 2))
        #expect(items.first?.detail == "npm run build · falló (1) · ventana 2 · 3 min 12 s")
        #expect(!items.contains { $0.needsResponse })
        inbox.resolve(id: try #require(items.first?.id))
        #expect(inbox.finishedCommands.count == 1)
        inbox.markSeen(serverID: server, session: "web")
        #expect(inbox.finishedCommands.isEmpty, "mirar la sesión lo da por visto")
    }

    @MainActor
    @Test func elViewModelAbsorbeElSondeo() async throws {
        let done = try #require(CommandWatchDone(text: Self.sample))
        let vm = SessionsViewModel(service: MockSSHService())
        let active = CommandWatchActive(id: "00000000000000aa", session: "api", window: 1)
        let poll = CommandWatchPoll(active: [active], finished: [done])
        #expect(vm.absorbCommandWatches(poll).map(\.id) == [done.id])
        #expect(vm.absorbCommandWatches(poll).isEmpty, "el .seen releído no se repite")
        #expect(vm.commandWatch(session: "api", window: 1) == active)
        await #expect(throws: CommandWatchError.failed("Función no disponible.")) {
            try await vm.armCommandWatch(session: "api", window: 2)
        }
    }

    @Test func noRepiteAvisos() throws {
        let done = try #require(CommandWatchDone(text: Self.sample))
        var ledger = CommandWatchLedger()
        let now = Date(timeIntervalSince1970: 1_800_000_200)
        #expect(ledger.takeNew([done, done], now: now).count == 1)
        #expect(ledger.takeNew([done], now: now.addingTimeInterval(60)).isEmpty)
        let data = try JSONEncoder().encode(ledger)
        var restored = try JSONDecoder().decode(CommandWatchLedger.self, from: data)
        #expect(restored.takeNew([done], now: now.addingTimeInterval(120)).isEmpty, "sobrevive a reiniciar")
        #expect(restored.takeNew([done], now: now.addingTimeInterval(2 * 86_400)).count == 1, "caduca")
    }

    @Test func armarEntrecomillaYAcotaElPlazo() {
        let command = CommandWatchScript.armCommand(id: "00000000000000aa", session: "a'b; rm", window: 3, maxSeconds: 10)
        #expect(command.contains("'a'\\''b; rm'"))
        #expect(command.contains("'60' '3'"), "plazo mínimo de 60 s")
        #expect(CommandWatchScript.thresholdCommand(minutes: nil).hasPrefix("rm -f"))
        #expect(CommandWatchScript.thresholdCommand(minutes: 5).contains("'5'"))
    }

    @Test func elHookConviveConLasMarcasDePrompt() {
        let original = "export A=1\n"
        let both = ShellRcBlockKind.commandWatch.installing(
            into: ShellIntegrationBlock.installing(into: original, shell: .zsh), shell: .zsh
        )
        #expect(ShellRcBlockKind.osc133.isCurrent(in: both, shell: .zsh))
        #expect(ShellRcBlockKind.commandWatch.isCurrent(in: both, shell: .zsh))
        #expect(ShellRcBlockKind.commandWatch.installing(into: both, shell: .zsh) == both, "idempotente")
        let withoutHook = ShellRcBlockKind.commandWatch.removing(from: both)
        #expect(withoutHook == ShellIntegrationBlock.installing(into: original, shell: .zsh))
        #expect(!CommandWatchHook.block(for: .zsh).contains("133;"), "no duplica OSC 133")
        let report = ShellRcProbe.Report(
            loginShell: "/bin/zsh", home: "/h", files: [.zsh: .file(Data(both.utf8), mode: "644")], complete: true
        )
        #expect(ShellRcProbe.status(report, kind: .commandWatch) == .installed)
        let edits = try? ShellRcEdit.plan(report, enable: false, kind: .commandWatch)
        #expect(edits?.count == 1 && edits?.first.map { String(decoding: $0.content, as: UTF8.self) } == withoutHook)
    }

    @Test(arguments: [(ShellIntegrationBlock.Shell.zsh, "/bin/zsh"), (.bash, "/bin/bash")])
    func elHookEsSintaxisValida(shell: ShellIntegrationBlock.Shell, binary: String) throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let file = home.appendingPathComponent("hook")
        try CommandWatchHook.block(for: shell).write(to: file, atomically: true, encoding: .utf8)
        let result = try LocalShell.run("\(binary) -n \(ShellQuoting.singleQuoted(file.path))", home: home)
        #expect(result.exitCode == 0, "\(result.stderr)")
        let script = home.appendingPathComponent("watch.sh")
        try CommandWatchScript.script.write(to: script, atomically: true, encoding: .utf8)
        for interpreter in ["/bin/sh", "/bin/dash"] where FileManager.default.isExecutableFile(atPath: interpreter) {
            let check = try LocalShell.run("\(interpreter) -n \(ShellQuoting.singleQuoted(script.path))", home: home)
            #expect(check.exitCode == 0, "\(interpreter): \(check.stderr)")
        }
    }
}
