//
//  ClaudeStatusScriptTests.swift
//  ArgosTests
//
//  `argos status` DE VERDAD, con /bin/sh y /bin/dash sobre un HOME temporal: límites de uso
//  (frescos, viejos, reiniciados), presupuesto, presencia (latido de la app y un `tmux`
//  falso con la actividad de sus clientes), memoria de un /proc falso con `--necesito`,
//  JSON estable, entrada rara y el latido que escribe la app.
//

import Foundation
import Testing
@testable import Argos

@Suite("argos status: script real", .serialized)
struct ClaudeStatusScriptTests {

    static let shells = ClaudeAskScriptTests.shells

    private struct Box {
        let sandbox: ClaudeAskScriptTests.Sandbox
        var home: URL { sandbox.home }
        let bin: URL
        let proc: URL
        let now = Int(Date().timeIntervalSince1970)

        init(shell: String) throws {
            sandbox = try ClaudeAskScriptTests.Sandbox(shell: shell)
            bin = sandbox.home.appendingPathComponent("fakebin")
            proc = sandbox.home.appendingPathComponent("fakeproc")
            for dir in [bin, proc] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        }

        func write(_ text: String, _ relative: String) throws {
            let url = home.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        /// `tmux` falso: la sesión `web` con un cliente activo hace `clientAge` segundos.
        func fakeTmux(clientAge: Int) throws {
            let script = """
                #!/bin/sh
                [ "$1" = -u ] && shift
                case "$1" in
                  display-message) echo web ;;
                  list-clients) echo \(now - clientAge) ;;
                esac
                """
            let url = bin.appendingPathComponent("tmux")
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        func limits(fiveHour: Int, sevenDay: Int, savedAgo: Int, resetIn: Int = 3600) throws {
            let json = #"{"model":{"id":"x"},"rate_limits":{"five_hour":{"used_percentage":\#(fiveHour).4,"resets_at":\#(now + resetIn)},"#
                + #""seven_day":{"resets_at":\#(now + 86_400),"used_percentage":\#(sevenDay)}}}"#
            try write("\(now - savedAgo)\n\(json)\n", ".config/argos/claude-limits.json")
        }

        func status(_ args: String, pane: Bool = false, in directory: URL? = nil) throws -> LocalShell.Result {
            let env = "PATH=\"\(bin.path):$PATH\" ARGOS_PROC=\"\(proc.path)\"" + (pane ? " TMUX_PANE=%1" : "")
            return try LocalShell.run(
                "\(env) \(sandbox.shell) \"$HOME/\(ClaudeAskCLI.binRelativePath)\" status \(args)",
                home: home, workingDirectory: directory
            )
        }

        func json(_ args: String = "", pane: Bool = false) throws -> [String: Any] {
            let out = try status("--json \(args)", pane: pane)
            #expect(out.exitCode == 0)
            return try #require(try JSONSerialization.jsonObject(with: Data(out.stdout.utf8)) as? [String: Any], "\(out.stdout)")
        }

        func remove() { sandbox.remove() }
    }

    @Test("Uso: porcentajes, reinicio y consejo; viejo o sin datos se dice", arguments: shells)
    func usage(shell: String) throws {
        let box = try Box(shell: shell)
        defer { box.remove() }
        let none = try box.status("uso")
        #expect(none.exitCode == 0)
        #expect(none.stdout.contains("sin datos"))

        try box.limits(fiveHour: 91, sevenDay: 40, savedAgo: 60)
        let text = try box.status("uso")
        #expect(text.stdout.contains("ventana de 5 h: 91 %"))
        #expect(text.stdout.contains("semanal: 40 %"))
        #expect(text.stdout.contains("vas al 91 %: elige un plan corto"))
        let usage = try #require(try box.json("uso")["usage"] as? [String: Any])
        #expect(usage["five_hour"] as? Int == 91)
        #expect(usage["seven_day"] as? Int == 40)
        #expect(usage["fresh"] as? Bool == true)

        try box.limits(fiveHour: 50, sevenDay: 10, savedAgo: 3600)
        #expect(try box.status("uso").stdout.contains("sin lectura reciente"))
        #expect(try box.json("uso")["usage"].flatMap { ($0 as? [String: Any])?["fresh"] as? Bool } == false)

        // Ventana ya reiniciada: cuenta como 0.
        try box.limits(fiveHour: 99, sevenDay: 10, savedAgo: 60, resetIn: -10)
        #expect(try box.status("uso").stdout.contains("ventana de 5 h: 0 %"))
    }

    @Test("Presupuesto del proyecto actual")
    func budget() throws {
        let box = try Box(shell: "/bin/dash")
        defer { box.remove() }
        let project = box.home.appendingPathComponent("tienda")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        // La clave es la ruta real tal como la codifica Claude Code.
        let real = try LocalShell.run("pwd -P", home: box.home, workingDirectory: project).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let key = ClaudeUsageProjects.key(forPath: real)
        try box.write("v=1\nwindow_pct=60\ndaily_usd=20\n", ".config/argos/budgets/\(key)")
        try box.write("v=1\nkind=daily\n", ".config/argos/budgets/\(key).blocked")
        try box.limits(fiveHour: 10, sevenDay: 10, savedAgo: 10)
        let out = try box.status("uso", in: project)
        #expect(out.stdout.contains("60 % de la ventana de 5 h"))
        #expect(out.stdout.contains("20 USD al día"))
        #expect(out.stdout.contains("AGOTADO (daily)"))
        #expect(out.stdout.contains("presupuesto del proyecto está agotado"))
    }

    @Test("Mirando: tmux y latidos de la app", arguments: shells)
    func watching(shell: String) throws {
        let box = try Box(shell: shell)
        defer { box.remove() }
        #expect(try box.status("mirando").stdout.contains("Usuario: ausente"))
        // Cliente de tmux con actividad hace 30 s: mirando.
        try box.fakeTmux(clientAge: 30)
        #expect(try box.status("mirando", pane: true).stdout.contains("Usuario: mirando"))
        // Hace 10 min: cerca.
        try box.fakeTmux(clientAge: 600)
        #expect(try box.status("mirando", pane: true).stdout.contains("Usuario: cerca"))
        // Sin panel, la app en segundo plano hace un momento: cerca.
        try box.write("\(box.now - 20) background iPhone\n", ".config/argos/presence/dev-1")
        let watching = try #require(try box.json("mirando")["watching"] as? [String: Any])
        #expect(watching["state"] as? String == "cerca")
        // La app delante en otro dispositivo: mirando. Un latido de hace una hora no cuenta.
        try box.write("\(box.now - 5) foreground Mac\n", ".config/argos/presence/dev-2")
        try box.write("\(box.now - 3600) foreground Viejo\n", ".config/argos/presence/dev-3")
        try box.write("basura\n", ".config/argos/presence/dev-4")
        let again = try #require(try box.json("mirando")["watching"] as? [String: Any])
        #expect(again["state"] as? String == "mirando")
        let devices = try #require(again["devices"] as? [[String: Any]])
        #expect(Set(devices.compactMap { $0["name"] as? String }) == ["iPhone", "Mac"])
        #expect(try box.status("mirando").stdout.contains("pregunta ya"))
    }

    @Test("Memoria: /proc, nivel y --necesito con el umbral del guardia", arguments: shells)
    func memory(shell: String) throws {
        let box = try Box(shell: shell)
        defer { box.remove() }
        // 8 GB de RAM con 3 GB libres y 2 GB de swap libre de 2: 50 % libre.
        try "MemTotal: 8388608 kB\nMemAvailable: 3145728 kB\nSwapTotal: 2097152 kB\nSwapFree: 2097152 kB\n"
            .write(to: box.proc.appendingPathComponent("meminfo"), atomically: true, encoding: .utf8)
        try "1.25 0.80 0.50 1/200 999\n".write(to: box.proc.appendingPathComponent("loadavg"), atomically: true, encoding: .utf8)
        let out = try box.status("memoria --necesito 2G")
        #expect(out.exitCode == 0)
        #expect(out.stdout.contains("disponible: 3072 MB de 8192 MB"))
        #expect(out.stdout.contains("carga (1 min): 1.25"))
        #expect(out.stdout.contains("¿caben 2048 MB más?: si"))
        let memory = try #require(try box.json("memoria --necesito 4G")["memory"] as? [String: Any])
        #expect(memory["enough"] as? Bool == false)   // 5 GB libres − 4 GB < 20 % de 10 GB
        #expect(memory["level"] as? String == "normal")
        #expect((memory["margin_kb"] as? Int ?? 0) < 0)
        // Historial de recursos: el mínimo de la última hora y las OOM de 24 h.
        try box.write("m \(box.now - 120) 8388608 1048576 0 0 10 100 1 1 -\nm \(box.now - 60) 8388608 2097152 0 0 10 100 1 1 -\n", ".config/argos/metrics/minute.log")
        try box.write("o \(box.now - 600) claude\n", ".config/argos/metrics/oom.log")
        let history = try box.status("memoria")
        #expect(history.stdout.contains("mínimo disponible en la última hora: 1024 MB"))
        #expect(history.stdout.contains("sin memoria 1 veces"))
        // Tamaño raro: lo dice y sigue.
        #expect(try box.status("memoria --necesito muchísimo").exitCode == 0)
    }

    @Test("Siempre sale con 0, rápido, y el JSON completo es estable", arguments: shells)
    func robust(shell: String) throws {
        let box = try Box(shell: shell)
        defer { box.remove() }
        try box.write("no es un número\n{roto", ".config/argos/claude-limits.json")
        let start = Date()
        let out = try box.status("cosa --rara '$(touch pwned)'")
        #expect(out.exitCode == 0)
        #expect(Date().timeIntervalSince(start) < 2.5)
        #expect(!FileManager.default.fileExists(atPath: box.home.appendingPathComponent("pwned").path))
        let all = try box.json()
        #expect(all["v"] as? Int == 1)
        #expect(all["usage"] != nil && all["watching"] != nil && all["memory"] != nil)
    }

    @Test("Un tmux colgado no pasa del plazo de 2 s")
    func hardDeadline() throws {
        let box = try Box(shell: "/bin/sh")
        defer { box.remove() }
        let url = box.bin.appendingPathComponent("tmux")
        try "#!/bin/sh\nsleep 30\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        let start = Date()
        #expect(try box.status("mirando", pane: true).exitCode == 0)
        #expect(Date().timeIntervalSince(start) < 4)
    }

    @Test("El latido de la app: comando seguro y una vez por minuto")
    func presence() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let command = ClaudePresence.writeCommand(deviceID: "../ab", deviceName: "Mac de O'Brien; rm -rf ~", mode: .foreground)
        #expect(try LocalShell.run(command, home: home).exitCode == 0)
        let file = home.appendingPathComponent(".config/argos/presence/ab")
        let line = try String(contentsOf: file, encoding: .utf8)
        #expect(line.hasSuffix(" foreground Mac de OBrien rm -rf\n"))
        let now = Date()
        #expect(ClaudePresence.isDue(mode: .foreground, lastMode: nil, lastWrite: nil, now: now))
        #expect(!ClaudePresence.isDue(mode: .foreground, lastMode: .foreground, lastWrite: now.addingTimeInterval(-30), now: now))
        #expect(ClaudePresence.isDue(mode: .background, lastMode: .foreground, lastWrite: now.addingTimeInterval(-30), now: now))
        #expect(ClaudePresence.isDue(mode: .foreground, lastMode: .foreground, lastWrite: now.addingTimeInterval(-61), now: now))
        #expect(ClaudePresence.mode(for: .asleep) == nil)
        #expect(ClaudePresence.mode(for: .hidden) == .background)
    }
}
