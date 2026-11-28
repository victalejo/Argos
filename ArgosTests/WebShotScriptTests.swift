//
//  WebShotScriptTests.swift
//  ArgosTests
//
//  El despachador real captura la web con /bin/sh y un HOME temporal: un servidor web de
//  verdad (python3 -m http.server) en la carpeta del proyecto y navegadores FALSOS (uno que
//  habla CDP por la tubería, otro de línea de comandos y otro que se cuelga). Comprueba el
//  antes y el después del encargo, las rutas, los motivos (sin navegador, sin memoria, sin
//  puerto, plazo) y que no queda ningún proceso del navegador vivo.
//

import Foundation
import Testing
@testable import Argos

@Suite(.serialized)
struct WebShotScriptTests {

    final class Box {
        let home: URL
        let tasks: URL
        let project: URL
        var servers: [Process] = []

        init() throws {
            home = try LocalShell.makeTemporaryDirectory()
            tasks = home.appendingPathComponent(ClaudeTaskScript.directoryRelativePath, isDirectory: true)
            project = home.appendingPathComponent("proyecto-web", isDirectory: true)
            for dir in [tasks.appendingPathComponent("incoming"), home.appendingPathComponent(WebShotScript.directoryRelativePath),
                        project, home.appendingPathComponent("tmp"), home.appendingPathComponent("bin")] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try ClaudeTaskScript.script.write(to: tasks.appendingPathComponent("dispatch.sh"), atomically: true, encoding: .utf8)
            try WebShotTests.png(width: 4, height: 6).write(to: home.appendingPathComponent("fixture.png"))
            try Self.fakes.forEach { name, text in
                let url = home.appendingPathComponent("bin/\(name)")
                try text.write(to: url, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        }

        /// Variables del despachador para la prueba (navegador falso, perfiles en el HOME).
        func env(browser: String?, extra: String = "") -> String {
            let b = browser.map { "ARGOS_SHOTS_BROWSER=\"$HOME/bin/\($0)\"" } ?? "ARGOS_SHOTS_BROWSER="
            return "TMPDIR=\"$HOME/tmp\" \(b) \(extra)"
        }

        @discardableResult
        func sh(_ command: String) throws -> String { try LocalShell.run(command, home: home).stdout }

        func dispatch(_ args: String, browser: String? = "cdp-chrome", extra: String = "") throws {
            try sh("\(env(browser: browser, extra: extra)) sh \"$HOME/.config/argos/tasks/dispatch.sh\" \(args)")
        }

        func configure(_ settings: WebShotSettings, raw: String = "") throws {
            try (settings.configText + raw).write(
                to: home.appendingPathComponent(WebShotScript.configRelativePath(projectKey: "proyecto")), atomically: true, encoding: .utf8
            )
        }

        /// Un encargo ya en la carpeta del proyecto (sin pasar por la cola).
        func makeTask(_ folder: String, target: String = "terminal", directory: URL? = nil) throws -> URL {
            let dir = tasks.appendingPathComponent("proyecto/\(folder)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "v=1\ntitle=Prueba\ntarget=\(target)\ndir=\((directory ?? project).path)\ncommit=0\npush=0\n"
                .write(to: dir.appendingPathComponent("meta"), atomically: true, encoding: .utf8)
            return dir
        }

        func index(_ task: URL) -> WebShotSet {
            let text = (try? String(contentsOf: task.appendingPathComponent("shots/index"), encoding: .utf8)) ?? ""
            return WebShotSet(lines: text.split(separator: "\n").map(String.init))
        }

        var browserLog: String {
            (try? String(contentsOf: home.appendingPathComponent("browser.log"), encoding: .utf8)) ?? ""
        }

        /// Servidor web real en `directory` (su carpeta de trabajo es la que se busca).
        func serve(in directory: URL) throws -> Int {
            for _ in 0..<5 {
                let port = Int.random(in: 20_000...60_000)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                process.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1"]
                process.currentDirectoryURL = directory
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                servers.append(process)
                for _ in 0..<50 {
                    if (try? sh("lsof -nP -iTCP:\(port) -sTCP:LISTEN -t"))?.isEmpty == false { return port }
                    Thread.sleep(forTimeInterval: 0.2)
                }
                process.terminate()
            }
            throw CocoaError(.featureUnsupported)
        }

        func wait(for path: URL, seconds: Double = 60) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if FileManager.default.fileExists(atPath: path.path) { return true }
                Thread.sleep(forTimeInterval: 0.3)
            }
            return false
        }

        /// Procesos que aún llevan un perfil temporal de esta prueba.
        var leftovers: String {
            (try? sh("pgrep -f \"$HOME/tmp/argos-shots\" || true"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        func close() {
            servers.forEach { $0.terminate() }
            _ = try? sh("pkill -KILL -f \"$HOME/tmp/argos-shots\" || true")
            LocalShell.remove(home)
        }

        static let fakes: [String: String] = [
            // Habla CDP por las fd 3/4 como Chrome con --remote-debugging-pipe.
            "cdp-chrome": #"""
                #!/usr/bin/python3
                import base64, json, os, sys
                home = os.environ["HOME"]
                with open(home + "/browser.log", "a") as log:
                    log.write("cdp " + " ".join(sys.argv[1:]) + "\n")
                png = base64.b64encode(open(home + "/fixture.png", "rb").read()).decode()
                buf = b""; url = ""
                def out(m): os.write(4, json.dumps(m).encode() + b"\0")
                while True:
                    c = os.read(3, 65536)
                    if not c: break
                    buf += c
                    while b"\0" in buf:
                        raw, _, buf = buf.partition(b"\0"); m = json.loads(raw)
                        meth = m["method"]; sid = m.get("sessionId"); r = {}
                        if meth == "Target.createTarget": r = {"targetId": "T"}
                        elif meth == "Target.attachToTarget": r = {"sessionId": "S"}
                        elif meth == "Emulation.setDeviceMetricsOverride":
                            with open(home + "/browser.log", "a") as log: log.write("width %d mobile %s\n" % (m["params"]["width"], m["params"]["mobile"]))
                        elif meth == "Page.navigate":
                            url = m["params"]["url"]
                            with open(home + "/browser.log", "a") as log: log.write("url " + url + "\n")
                            out({"id": m["id"], "result": {"frameId": "F"}, "sessionId": sid})
                            out({"method": "Page.loadEventFired", "params": {}, "sessionId": sid})
                            continue
                        elif meth == "Page.getNavigationHistory":
                            final = "https://fuera.example/" if "/fuera" in url else url
                            r = {"currentIndex": 0, "entries": [{"url": final}]}
                        elif meth == "Page.getLayoutMetrics": r = {"cssContentSize": {"width": 1440, "height": 20000}}
                        elif meth == "Page.captureScreenshot":
                            with open(home + "/browser.log", "a") as log: log.write("clip %d\n" % m["params"]["clip"]["height"])
                            r = {"data": png}
                        elif meth == "Browser.close": sys.exit(0)
                        out({"id": m["id"], "result": r, "sessionId": sid})
                """#,
            // Línea de comandos: --screenshot=<ruta> --window-size=…
            "cli-chrome": #"""
                #!/bin/sh
                echo "cli $*" >> "$HOME/browser.log"
                for a; do case "$a" in --screenshot=*) out=${a#--screenshot=} ;; esac; done
                [ -n "$out" ] && cp "$HOME/fixture.png" "$out"
                exit 0
                """#,
            // Se cuelga con un hijo que lleva el perfil en su línea de comandos.
            "hang-chrome": #"""
                #!/bin/sh
                for a; do case "$a" in --user-data-dir=*) p=$a ;; esac; done
                /usr/bin/python3 -c 'import time; time.sleep(300)' "$p" &
                exec /usr/bin/python3 -c 'import time; time.sleep(300)' "$p"
                """#,
        ]
    }

    @Test func capturaAntesYDespuesDelEncargoConSusRutasYSoloLocalhost() throws {
        let box = try Box()
        defer { box.close() }
        let port = try box.serve(in: box.project)
        try box.configure(WebShotSettings(enabled: true, port: 1), raw: "route=/login\nroute=http://evil.example/\nroute=//evil\n")

        // Encola un encargo en agente cuya rama es la carpeta del proyecto (el puerto fijo
        // no cuenta en agente: se busca el del worktree).
        let agent = "11111111-2222-4333-8444-555555555555"
        var request = ClaudeTaskRequest(prompt: "Arregla la portada", session: "proj", window: 0)
        request.target = .agent(id: agent, worktree: box.project.path, branch: "argos/encargo-x")
        let incoming = box.tasks.appendingPathComponent("incoming")
        try "Arregla la portada".write(to: incoming.appendingPathComponent("x1.prompt"), atomically: true, encoding: .utf8)
        try request.metaText(directory: box.project.path).write(to: incoming.appendingPathComponent("x1.meta"), atomically: true, encoding: .utf8)
        try "read -r token; echo x1 >> \"$HOME/launched\"\n".write(to: incoming.appendingPathComponent("x1.launch.sh"), atomically: true, encoding: .utf8)
        try "true\n".write(to: incoming.appendingPathComponent("x1.send.sh"), atomically: true, encoding: .utf8)
        try box.dispatch("enqueue proyecto x1")

        let task = box.tasks.appendingPathComponent("proyecto/000001-x1")
        #expect(try String(contentsOf: task.appendingPathComponent("reason"), encoding: .utf8) == "shots\n", "espera a la captura")
        #expect(!FileManager.default.fileExists(atPath: box.home.appendingPathComponent("launched").path), "no empieza antes de capturar")
        #expect(box.wait(for: box.home.appendingPathComponent("launched")), "al acabar la captura «antes», se lanza")
        let before = box.index(task)
        #expect(before.ports[.before] == port)
        #expect(before.shots.filter { $0.phase == .before }.count == 4, "raíz y /login, escritorio y móvil")
        #expect(before.shot(.before, .desktop, page: 0)?.extent == .cut, "la página de 20000 px se recorta")

        // Claude termina (hook Stop del agente): captura «después» y queda listado.
        let running = Date().addingTimeInterval(20)
        while Date() < running, (try? String(contentsOf: task.appendingPathComponent("state"), encoding: .utf8)) != "running\n" {
            Thread.sleep(forTimeInterval: 0.2)
        }
        try box.sh("printf '{\"session_id\":\"\(agent)\"}' | \(box.env(browser: "cdp-chrome")) sh \"$HOME/.config/argos/tasks/dispatch.sh\" stop ''")
        let end = Date().addingTimeInterval(60)
        while Date() < end, box.index(task).shots.filter({ $0.phase == .after }).count < 4 { Thread.sleep(forTimeInterval: 0.3) }
        let listed = ClaudeTask.parse(listOutput: try box.sh(ClaudeTaskScript.listCommand)).first
        #expect(listed?.state == .done)
        #expect(listed?.webShots.shots.count == 8)
        #expect(listed?.webShots.ports[.after] == port)
        #expect(FileManager.default.fileExists(atPath: task.appendingPathComponent("shots/despues-movil-1.png").path))

        let urls = box.browserLog.split(separator: "\n").filter { $0.hasPrefix("url ") }
        #expect(Set(urls) == ["url http://localhost:\(port)/", "url http://localhost:\(port)/login"])
        #expect(box.browserLog.contains("width 390 mobile True") && box.browserLog.contains("width 1440 mobile False"))
        #expect(box.browserLog.contains("clip \(WebShotScript.maxHeight)"))
        #expect(box.browserLog.contains("--headless=new") && box.browserLog.contains("--user-data-dir="))
        #expect(box.browserLog.contains("cdp --host-resolver-rules=\(WebShotScript.hostRules) "), "ningún otro host se resuelve")
        #expect(box.leftovers.isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: box.home.appendingPathComponent("tmp").path))?.isEmpty == true,
                "los perfiles temporales se borran")
    }

    @Test func elPuertoFijoSeUsaEnLaTerminalYLaPaginaQueSaleDeLocalhostNoSeGuarda() throws {
        let box = try Box()
        defer { box.close() }
        let other = box.home.appendingPathComponent("otro")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        _ = try box.serve(in: box.project)
        let fixed = try box.serve(in: other)
        try box.configure(WebShotSettings(enabled: true, port: fixed, routes: ["/fuera"]))
        let task = try box.makeTask("000001-a")
        try box.dispatch("shots-before proyecto 000001-a")
        let set = box.index(task)
        #expect(set.ports[.before] == fixed)
        #expect(set.shots.count == 2, "solo la raíz: /fuera redirige fuera de localhost")
        #expect(set.notes[.before] == .offsite)
        #expect(FileManager.default.fileExists(atPath: task.appendingPathComponent("shots/antes.done").path))
    }

    @Test func sinNavegadorSinMemoriaOSinPuertoNoCapturaYDejaElMotivo() throws {
        let box = try Box()
        defer { box.close() }
        try box.configure(WebShotSettings(enabled: true))
        let noPort = try box.makeTask("000001-a")
        try box.dispatch("shots-before proyecto 000001-a")
        #expect(box.index(noPort).notes[.before] == .noPort)

        _ = try box.serve(in: box.project)
        let noBrowser = try box.makeTask("000002-b")
        try box.dispatch("shots-before proyecto 000002-b", browser: nil)
        #expect(box.index(noBrowser).notes[.before] == .noBrowser)

        try "MemTotal: 11000000 kB\nMemAvailable: 1000000 kB\n".write(to: box.home.appendingPathComponent("meminfo"), atomically: true, encoding: .utf8)
        let lowMemory = try box.makeTask("000003-c")
        try box.dispatch("shots-before proyecto 000003-c", extra: "ARGOS_MEMINFO=\"$HOME/meminfo\"")
        #expect(box.index(lowMemory).notes[.before] == .memory)
        #expect(box.browserLog.isEmpty, "nunca se abrió el navegador")

        try box.configure(WebShotSettings(enabled: false))
        let off = try box.makeTask("000004-d")
        try "pending\n".write(to: off.appendingPathComponent("state"), atomically: true, encoding: .utf8)
        try box.dispatch("tick")
        #expect(!FileManager.default.fileExists(atPath: off.appendingPathComponent("shots").path), "apagado: nada")
    }

    @Test func sinPythonCapturaLaVentanaConElNavegadorDeLineaDeComandos() throws {
        let box = try Box()
        defer { box.close() }
        let port = try box.serve(in: box.project)
        try box.configure(WebShotSettings(enabled: true))
        let task = try box.makeTask("000001-a")
        try box.dispatch("shots-before proyecto 000001-a", browser: "cli-chrome", extra: "ARGOS_SHOTS_CDP=0")
        let set = box.index(task)
        #expect(set.shots.count == 2)
        #expect(set.shot(.before, .mobile, page: 0)?.extent == .viewport)
        #expect(box.browserLog.contains("--window-size=390,844") && box.browserLog.contains("--user-agent="))
        #expect(box.browserLog.contains("--window-size=1440,900") && box.browserLog.contains("http://localhost:\(port)/"))
        let hosts = "--host-resolver-rules=\(WebShotScript.hostRules) "
        #expect(box.browserLog.split(separator: "\n").allSatisfy { $0.contains(hosts) }, "también sin CDP")
    }

    @Test func unNavegadorColgadoSeMataEnSuPlazoSinDejarHuerfanos() throws {
        let box = try Box()
        defer { box.close() }
        _ = try box.serve(in: box.project)
        try box.configure(WebShotSettings(enabled: true))
        let task = try box.makeTask("000001-a")
        let started = Date()
        try box.dispatch("shots-before proyecto 000001-a", browser: "hang-chrome", extra: "ARGOS_SHOTS_CDP=0 ARGOS_SHOTS_SECONDS=2")
        #expect(Date().timeIntervalSince(started) < 40)
        #expect(box.index(task).notes[.before] == .timeout)
        #expect(box.index(task).shots.isEmpty)
        #expect(box.leftovers.isEmpty, "ni el navegador ni sus hijos siguen vivos")
    }

    @Test func soloSeConservanLasCapturasDeLosUltimosEncargos() throws {
        let box = try Box()
        defer { box.close() }
        try box.configure(WebShotSettings(enabled: true))
        let keep = WebShotScript.keepTasks
        for n in 1...(keep + 2) {
            let task = try box.makeTask(String(format: "%06d-t%d", n, n))
            try FileManager.default.createDirectory(at: task.appendingPathComponent("shots"), withIntermediateDirectories: true)
        }
        try box.dispatch("shots-before proyecto \(String(format: "%06d-t%d", keep + 2, keep + 2))")
        let remaining = try FileManager.default.contentsOfDirectory(atPath: box.tasks.appendingPathComponent("proyecto").path)
            .filter { FileManager.default.fileExists(atPath: box.tasks.appendingPathComponent("proyecto/\($0)/shots").path) }
        #expect(remaining.count == keep)
        #expect(!remaining.contains("000001-t1") && !remaining.contains("000002-t2"))
    }

    @Test func laLecturaDeLaAppVePuertosConSuCarpetaYElNavegador() throws {
        let box = try Box()
        defer { box.close() }
        let port = try box.serve(in: box.project)
        try box.configure(WebShotSettings(enabled: true, routes: ["/login"]))
        let command = WebShotScript.readCommand(projectKey: "proyecto", projectPath: box.project.path)
        let reading = WebShotReading(output: try box.sh("ARGOS_SHOTS_BROWSER=\"$HOME/bin/cli-chrome\" sh -c \(ShellQuoting.singleQuoted(command))"))
        #expect(reading.dispatcher == .shots)
        #expect(reading.settings.routes == ["/login"])
        #expect(reading.browser?.hasSuffix("/bin/cli-chrome") == true)
        // En macOS la ruta real es /private/var/…: la app elige con la que dice el servidor.
        let real = try #require(reading.realProjectPath)
        #expect(real.hasSuffix(box.project.path))
        #expect(WebShotPortPicker.pick(reading.ports, projectPath: real, fixed: nil) == port)
    }
}
