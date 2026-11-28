//
//  CommandWatchScriptTests.swift
//  ArgosTests
//
//  El vigilante real (`watch.sh`) y el hook real contra un tmux propio (`TMUX_TMPDIR`
//  temporal: no toca las sesiones del usuario), con /bin/sh y con dash como `sh`.
//

import Foundation
import Testing
@testable import Argos

@Suite("Avísame cuando termine (vigilante con tmux)", .enabled(if: LocalTmux.path != nil), .serialized)
struct CommandWatchScriptTests {

    static let dash = FileManager.default.isExecutableFile(atPath: "/bin/dash") ? "/bin/dash" : nil
    static let slow = "sh -c 'sleep 3; exit 3'"

    final class Box {
        let home: URL
        let watchDirectory: URL
        let socketDirectory: URL
        let env: [String: String]

        /// `useDash`: `sh` es dash (enlace en el PATH), así el vigilante corre bajo dash.
        init(useDash: Bool = false) throws {
            home = try LocalShell.makeTemporaryDirectory()
            watchDirectory = home.appendingPathComponent(CommandWatchScript.directoryRelativePath, isDirectory: true)
            try FileManager.default.createDirectory(at: watchDirectory, withIntermediateDirectories: true)
            try CommandWatchScript.script.write(to: watchDirectory.appendingPathComponent("watch.sh"), atomically: true, encoding: .utf8)
            socketDirectory = URL(fileURLWithPath: "/tmp/cw-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: socketDirectory, withIntermediateDirectories: true)
            let tmuxBin = ((LocalTmux.path ?? "/usr/bin/tmux") as NSString).deletingLastPathComponent
            var path = "\(tmuxBin):/usr/bin:/bin:/usr/sbin:/sbin"
            if useDash, let dash = CommandWatchScriptTests.dash {
                let bin = home.appendingPathComponent("bin", isDirectory: true)
                try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
                try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("sh").path, withDestinationPath: dash)
                path = bin.path + ":" + path
            }
            env = ["HOME": home.path, "TMUX_TMPDIR": socketDirectory.path, "PATH": path]
        }

        @discardableResult
        func sh(_ command: String) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.environment = env
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }

        /// Sesión `name` con `shell` interactivo en su panel (espera a que dé el prompt).
        func session(_ name: String, shell: String) throws {
            try sh("tmux -f /dev/null new-session -d -s \(name) -x 120 -y 30 \(ShellQuoting.singleQuoted(shell))")
            Thread.sleep(forTimeInterval: 0.8)
        }

        func type(_ name: String, _ line: String) throws {
            try sh("tmux send-keys -t \(name) \(ShellQuoting.singleQuoted(line)) Enter")
        }

        func watch(_ arguments: [String]) throws -> String {
            try sh(CommandWatchScript.command(arguments))
        }

        /// Arma (reintenta mientras el comando aún no ha arrancado) con intervalo de 1 s.
        func arm(_ id: String, session: String, maxSeconds: Int = 600) throws -> CommandWatchArmResult {
            var result = CommandWatchArmResult.idle
            for _ in 0..<30 {
                result = CommandWatchArmResult.parse(try watch(["arm", id, session, "0", String(maxSeconds), "1"]))
                guard result == .idle else { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            return result
        }

        func done(_ id: String) -> CommandWatchDone? {
            let file = watchDirectory.appendingPathComponent("\(id).done")
            return (try? String(contentsOf: file, encoding: .utf8)).flatMap { CommandWatchDone(text: $0, expectedID: id) }
        }

        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: watchDirectory.appendingPathComponent(name).path)
        }

        func waitForDone(_ id: String, seconds: Double = 15) -> CommandWatchDone? {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if let done = done(id) { return done }
                Thread.sleep(forTimeInterval: 0.2)
            }
            return nil
        }

        /// Procesos cuyo comando lleva `text` (o cuyo padre es `parent`).
        func processes(containing text: String) throws -> [String] {
            try sh("ps -eo pid=,ppid=,args=").split(separator: "\n").map(String.init).filter { $0.contains(text) }
        }

        func close() {
            _ = try? sh("tmux kill-server")
            LocalShell.remove(home)
            LocalShell.remove(socketDirectory)
        }
    }

    @Test(arguments: [false, true])
    func sinHookAvisaSinCodigo(useDash: Bool) throws {
        guard !useDash || Self.dash != nil else { return }
        let box = try Box(useDash: useDash)
        defer { box.close() }
        try box.session("s", shell: useDash ? "exec /bin/dash -i" : "exec /bin/sh -i")
        #expect(try box.arm("00000000000000a1", session: "s") == .idle, "sin nada en marcha")
        try box.type("s", Self.slow)
        #expect(try box.arm("00000000000000a2", session: "s") == .armed(id: "00000000000000a2", hasExitCode: false))
        #expect(try box.arm("00000000000000a3", session: "s") == .alreadyWatching(id: "00000000000000a2"), "uno por panel")
        let done = try #require(box.waitForDone("00000000000000a2"))
        #expect(done.reason == .done && done.exitCode == nil)
        #expect(done.session == "s" && done.window == 0)
        #expect(done.command.contains("sleep 3"))
        #expect(!box.exists("00000000000000a2.watch"))
        #expect(try box.processes(containing: "watch.sh run 00000000000000a2").isEmpty)
    }

    @Test(arguments: [ShellIntegrationBlock.Shell.zsh, .bash])
    func conHookDaElCodigoDeSalida(shell: ShellIntegrationBlock.Shell) throws {
        let box = try Box()
        defer { box.close() }
        let rc = box.home.appendingPathComponent("rc-\(shell.rawValue)", isDirectory: shell == .zsh)
        switch shell {
        case .zsh:
            try FileManager.default.createDirectory(at: rc, withIntermediateDirectories: true)
            try ("PS1='%% '\n" + ShellRcBlockKind.commandWatch.installing(into: "", shell: .zsh))
                .write(to: rc.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
            try box.session("s", shell: "ZDOTDIR=\(rc.path) exec zsh -i")
        case .bash:
            try ("PS1='$ '\n" + ShellRcBlockKind.commandWatch.installing(into: "", shell: .bash))
                .write(to: rc, atomically: true, encoding: .utf8)
            try box.session("s", shell: "exec /bin/bash --rcfile \(rc.path) -i")
        }
        try box.type("s", "true")
        Thread.sleep(forTimeInterval: 0.4)
        try box.type("s", Self.slow)
        #expect(try box.arm("00000000000000b1", session: "s") == .armed(id: "00000000000000b1", hasExitCode: true))
        let done = try #require(box.waitForDone("00000000000000b1"))
        #expect(done.reason == .done && done.exitCode == 3 && done.failed)
        if shell == .zsh { #expect(done.command == Self.slow, "zsh guarda la orden tal cual") }
    }

    @Test func cancelarNoDejaProcesos() throws {
        let box = try Box(useDash: Self.dash != nil)
        defer { box.close() }
        try box.session("s", shell: "exec /bin/sh -i")
        try box.type("s", "sleep 100")
        #expect(try box.arm("00000000000000c1", session: "s") == .armed(id: "00000000000000c1", hasExitCode: false))
        Thread.sleep(forTimeInterval: 1.5)
        let running = try box.processes(containing: "watch.sh run 00000000000000c1")
        #expect(running.count == 1)
        let pid = running.first?.split(separator: " ").first.map(String.init) ?? "-"
        #expect(try box.sh(CommandWatchScript.listCommand).contains("watch|00000000000000c1|0|s"))
        #expect(try box.watch(["cancel", "00000000000000c1"]).contains("cancelled"))
        Thread.sleep(forTimeInterval: 0.6)
        #expect(try box.processes(containing: "watch.sh run 00000000000000c1").isEmpty)
        let children = try box.sh("ps -eo ppid=,pid=").split(separator: "\n")
            .filter { $0.split(separator: " ").first.map(String.init) == pid }
        #expect(children.isEmpty, "ni su sleep queda vivo")
        #expect(!box.exists("00000000000000c1.watch") && !box.exists("00000000000000c1.done"))
        #expect(try box.watch(["cancel", "../../x"]).contains("bad-id"))
    }

    @Test func avisoAutomaticoYSondeo() throws {
        let box = try Box()
        defer { box.close() }
        try box.session("s", shell: "exec /bin/sh -i")
        let pane = try box.sh("tmux display-message -p -t s '#{pane_id}'").trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Int(Date().timeIntervalSince1970)
        // Sin umbral, nada.
        try box.watch(["auto", pane, "4", String(now - 600), String(now)])
        #expect(try box.sh(CommandWatchScript.pollCommand).isEmpty)
        try box.sh(CommandWatchScript.thresholdCommand(minutes: 5))
        #expect(try box.sh(CommandWatchScript.thresholdReadCommand).trimmingCharacters(in: .whitespacesAndNewlines) == "5")
        try box.watch(["auto", pane, "4", String(now - 60), String(now)])
        #expect(try box.sh(CommandWatchScript.pollCommand).isEmpty, "más corto que el umbral")
        try box.watch(["auto", pane, "4", String(now - 600), String(now)])
        let first = CommandWatchPoll.parse(lines: try box.sh(CommandWatchScript.pollCommand).components(separatedBy: "\n"))
        let done = try #require(first.finished.first)
        #expect(first.finished.count == 1 && done.exitCode == 4 && done.session == "s" && done.duration == 600)
        #expect(box.exists("\(done.id).seen") && !box.exists("\(done.id).done"), "leído: pasa a .seen")
        let again = CommandWatchPoll.parse(lines: try box.sh(CommandWatchScript.pollCommand).components(separatedBy: "\n"))
        #expect(again.finished.map(\.id) == [done.id], "otro dispositivo también lo ve un rato")
        var ledger = CommandWatchLedger()
        #expect(ledger.takeNew(first.finished).count == 1 && ledger.takeNew(again.finished).isEmpty)
        try box.sh(CommandWatchScript.thresholdCommand(minutes: nil))
        #expect(try box.sh(CommandWatchScript.thresholdReadCommand).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func plazoMaximoYVentanaCerrada() throws {
        let box = try Box()
        defer { box.close() }
        try box.session("s", shell: "exec /bin/sh -i")
        try box.sh("tmux new-window -t s")
        Thread.sleep(forTimeInterval: 0.6)
        try box.type("s:0", "sleep 100")
        try box.type("s:1", "sleep 100")
        // Plazo de 1 s (el script acepta cualquiera; la app nunca baja de 60).
        var timed = CommandWatchArmResult.idle
        for _ in 0..<30 where timed == .idle {
            timed = CommandWatchArmResult.parse(try box.watch(["arm", "00000000000000d1", "s", "0", "1", "1"]))
            Thread.sleep(forTimeInterval: 0.1)
        }
        #expect(timed == .armed(id: "00000000000000d1", hasExitCode: false))
        var closed = CommandWatchArmResult.idle
        for _ in 0..<30 where closed == .idle {
            closed = CommandWatchArmResult.parse(try box.watch(["arm", "00000000000000d2", "s", "1", "600", "1"]))
            Thread.sleep(forTimeInterval: 0.1)
        }
        #expect(closed == .armed(id: "00000000000000d2", hasExitCode: false))
        try box.sh("tmux kill-window -t s:1")
        #expect(box.waitForDone("00000000000000d1")?.reason == .timeout)
        #expect(box.waitForDone("00000000000000d2")?.reason == .closed)
        #expect(try box.processes(containing: "watch.sh run 00000000000000d").isEmpty)
    }
}
