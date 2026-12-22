//
//  WorkLaunchTests.swift
//  ArgosTests
//
//  Lanzar una tarea a una hora (Argos 3.0, fase 3): la clave del dispositivo, la plantilla del
//  proyecto en el nodo, la orden firmada y `argos-work launch` con el `sh`, el `python3` y el
//  `openssl` del Mac, en un HOME temporal con un despachador de mentira.
//

import Foundation
import Testing
@testable import Argos

@Suite("Lanzar a una hora: firmas y nodo", .serialized)
struct WorkLaunchTests {

    private static let device = WorkEvent.Actor(kind: "device", id: "mac-test")
    private static let project = Project(id: UUID(uuidString: "B79DF7D0-DF6C-41B6-8C74-B06ED45CA2F0")!, name: "web",
                                         path: "/srv/web", createdAt: Date(timeIntervalSince1970: 1_762_509_600))
    private static let prompt = "Tarea: Arreglar el login\n\nQue acepte mayúsculas.\n---\nInstrucciones de Argos"

    /// Un nodo con `argos-work`, la plantilla del proyecto, la clave de un dispositivo y un
    /// despachador que solo mueve lo de `incoming/` a la carpeta del encargo (como el real,
    /// también los scripts de cada motor: `<id>.codex.launch.sh` → `codex.launch.sh`).
    private final class Node {
        let home: URL
        let signer = WorkSoftwareSigner.generate()
        let task = ULID()
        let files: WorkLaunchTemplate.Files

        init(push: Bool = true, engines: [WorkLaunchTemplate.Engine] = [.init(engine: .claude, path: "/usr/local/bin/claude")]) throws {
            home = try LocalShell.makeTemporaryDirectory()
            let tasks = home.appendingPathComponent(".config/argos/tasks", isDirectory: true)
            try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
            try """
            #!/bin/sh
            [ "$1" = enqueue ] || exit 0
            base="$HOME/.config/argos/tasks"
            echo "$2 $3" >> "$base/enqueued"
            t="$base/$2/000001-$3"
            mkdir -p "$t"
            for f in "$base/incoming/$3".*; do [ -f "$f" ] && mv -f "$f" "$t/${f##*/$3.}"; done

            """.write(to: tasks.appendingPathComponent("dispatch.sh"), atomically: true, encoding: .utf8)
            files = try WorkLaunchTemplate.make(project: WorkLaunchTests.project, engines: engines,
                                                permissionMode: .bypassPermissions, modelChoice: .default)
            try install(signer: signer)
            let created = WorkEvent(ts: Date().addingTimeInterval(-3600), task: task, kind: .taskCreated, by: WorkLaunchTests.device,
                                    data: ["title": .string("Arreglar el login"), "state": .string("pending")])
            try append([created])
        }

        deinit { LocalShell.remove(home) }

        func install(signer: any WorkSigner) throws {
            let script = WorkLaunchTemplate.installScript(files: files, projectID: WorkLaunchTests.project.id, signer: signer,
                                                          device: "mac-test", deviceName: "Mac de pruebas")
            let result = try sh("\(WorkScript.installCommand) && sh -s", stdin: script)
            #expect(result.stdout.contains("ARGOS_WORK_LAUNCH_READY \(files.variant)"), "\(result.stderr)")
        }

        func order(_ when: WorkLaunchOrder.When, push: Bool = false, variant: String? = nil,
                   expires: Date? = nil, project: UUID = WorkLaunchTests.project.id) -> WorkLaunchOrder {
            let base: Date
            switch when {
            case .auto: base = Date()
            case .at(let date): base = date
            }
            return WorkLaunchOrder(task: task, run: ULID(), project: project, node: "dev", variant: variant ?? files.variant,
                                   when: when, push: push, title: "Arreglar el login", prompt: WorkLaunchTests.prompt,
                                   expires: expires ?? base.addingTimeInterval(WorkLaunchOrder.validity),
                                   device: "mac-test", keyID: signer.keyID)
        }

        func signed(_ order: WorkLaunchOrder, by key: (any WorkSigner)? = nil) throws -> [WorkEvent] {
            try WorkLaunchSigning.events(order: order, signer: key ?? signer, by: WorkLaunchTests.device)
        }

        func append(_ events: [WorkEvent]) throws {
            let lines = try events.map(WorkScript.appendLine).joined(separator: "\n") + "\n"
            let result = try sh(WorkScript.appendCommand, stdin: lines)
            #expect(result.stdout.hasPrefix("ARGOS_WORK_APPENDED \(events.count) 0 0"), "\(result.stdout) \(result.stderr)")
        }

        func launch() throws {
            let result = try sh("sh \"$HOME/\(WorkScript.installedRelativePath)\" launch")
            #expect(result.exitCode == 0, "\(result.stderr)")
            let error = home.appendingPathComponent(".config/argos/work/launch/last-error")
            #expect(!FileManager.default.fileExists(atPath: error.path), "\((try? String(contentsOf: error, encoding: .utf8)) ?? "")")
        }

        @discardableResult
        func sh(_ command: String, stdin: String? = nil) throws -> LocalShell.Result {
            var full = command
            if let stdin {
                let input = home.appendingPathComponent("stdin-\(UUID().uuidString)")
                try stdin.write(to: input, atomically: true, encoding: .utf8)
                full = "{ \(command); } < \(ShellQuoting.singleQuoted(input.path))"
            }
            return try LocalShell.run(full, home: home)
        }

        var enqueued: [String] {
            text(".config/argos/tasks/enqueued").split(separator: "\n").map(String.init)
        }

        func text(_ path: String) -> String {
            (try? String(contentsOf: home.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }

        /// Carpeta del encargo de esa tarea (por `work_task` en su meta).
        func encargo(for task: ULID) -> String? {
            enqueued.compactMap { (line: String) -> String? in
                let parts = line.split(separator: " ").map(String.init)
                guard parts.count == 2 else { return nil }
                let dir = ".config/argos/tasks/\(parts[0])/000001-\(parts[1])"
                return text(dir + "/meta").contains("work_task=\(task.string)") ? dir : nil
            }.first
        }

        /// Carpeta del encargo que creó el nodo (la única).
        func encargo() throws -> (dir: String, id: String) {
            let line = try #require(enqueued.first)
            let parts = line.split(separator: " ").map(String.init)
            return (".config/argos/tasks/\(parts[0])/000001-\(parts[1])", parts[1])
        }

        func events() throws -> [WorkEvent] {
            let output = try sh(WorkScript.listCommand(cursor: 0)).stdout
            return try #require(WorkLogReading.page(output)).events
        }

        func folded() throws -> WorkTask {
            try #require(WorkFold.tasks(from: try events()).first { $0.id == task })
        }

        func workerEvents() throws -> [WorkEvent] {
            try events().filter { $0.by.kind == "worker" }.sorted(by: WorkEvent.precedes)
        }
    }

    // MARK: - Clave y orden

    @Test("La firma del dispositivo la verifica openssl y la orden lleva lo firmado tal cual")
    func signatureAndOrder() throws {
        let signer = WorkSoftwareSigner.generate()
        #expect(signer.keyID.range(of: WorkSigning.keyIDPattern, options: .regularExpression) != nil)
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let order = WorkLaunchOrder(task: ULID(), run: ULID(), project: Self.project.id, node: "dev", variant: "0123456789ab",
                                    when: .at(Date(timeIntervalSince1970: 1_800_000_000)), push: true, title: "Título",
                                    prompt: "Haz «esto»/eso", expires: Date(timeIntervalSince1970: 1_800_086_400),
                                    device: "mac-test", keyID: signer.keyID)
        let events = try WorkLaunchSigning.events(order: order, signer: signer, by: Self.device)
        let requested = try #require(events.first)
        #expect(requested.kind == .runRequested)
        #expect(events[1].data == ["assignee": .string("agent")])
        let sig = try #require(requested.sig)
        let parts = sig.split(separator: ":").map(String.init)
        #expect(parts.count == 3 && parts[0] == "p256" && parts[1] == signer.keyID)
        let payload = try #require(requested.data["order"]?.stringValue.flatMap { Data(base64Encoded: $0) })
        #expect(payload == (try order.payload()))
        let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(object["launch"] as? String == "at:2027-01-15T08:00:00Z")
        #expect(object["prompt"] as? String == "Haz «esto»/eso")

        try signer.publicKeyPEM.write(to: home.appendingPathComponent("k.pem"), atomically: true, encoding: .utf8)
        try payload.write(to: home.appendingPathComponent("p"))
        try Data(base64Encoded: parts[2])!.write(to: home.appendingPathComponent("s"))
        let ok = try LocalShell.run("openssl dgst -sha256 -verify \"$HOME/k.pem\" -signature \"$HOME/s\" \"$HOME/p\"", home: home)
        #expect(ok.exitCode == 0 && ok.stdout.contains("Verified OK"), "\(ok.stdout) \(ok.stderr)")
        try Data("otra cosa".utf8).write(to: home.appendingPathComponent("p"))
        let bad = try LocalShell.run("openssl dgst -sha256 -verify \"$HOME/k.pem\" -signature \"$HOME/s\" \"$HOME/p\"", home: home)
        #expect(bad.exitCode != 0)

        // Plegada: programada para esa hora, visible sin encargo y cancelable.
        let created = WorkEvent(ts: Date(timeIntervalSince1970: 1_799_990_000), task: order.task, kind: .taskCreated, by: Self.device,
                                data: ["title": .string("Título"), "state": .string("pending")])
        let task = try #require(WorkFold.tasks(from: [created] + events).first)
        let run = try #require(task.runs.first)
        #expect(run.launch == .at(Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(task.state == .pending && task.assignee == .agent)
        #expect(WorkRunStyle.isScheduled(run))
        let cancelled = try #require(WorkFold.tasks(from: [created] + events + [WorkLaunchSigning.cancel(run: run.id, of: task, by: Self.device)]).first)
        #expect(cancelled.runs.first?.outcome == .cancelled)
        #expect(cancelled.runs.first.map(WorkRunStyle.isScheduled) == false)
    }

    @Test("Sin firma, `launch` no cuenta como programada")
    func unsignedLaunchIsIgnoredByTheApp() throws {
        let task = ULID()
        let requested = WorkEvent(ts: Date(), task: task, kind: .runRequested, by: Self.device,
                                  data: ["run": .string(ULID().string), "launch": .string("auto"), "order": .string("e30=")])
        let created = WorkEvent(ts: Date().addingTimeInterval(-10), task: task, kind: .taskCreated, by: Self.device,
                                data: ["title": .string("x"), "state": .string("pending")])
        #expect(WorkFold.tasks(from: [created, requested]).first?.runs.isEmpty == true)
    }

    // MARK: - Plantilla

    @Test("La plantilla y la clave quedan en el nodo, privadas, y reinstalarla no cambia nada")
    func templateInstall() throws {
        let node = try Node()
        let files = node.files
        #expect(files.launch.contains("\"$ARGOS_META_B64\"") && files.launch.contains(ClaudeScheduleScripts.sentinelAgentID))
        #expect(files.launch.contains("-encargo-@@RUN@@") && files.launch.contains("argos/encargo-@@RUN@@"))
        #expect(files.send.contains(WorkLaunchTemplate.lineB64Placeholder))
        #expect(files.meta.contains("@@NOW@@") && files.meta.contains("@@TITLE@@"))
        for line in ["title=@@TITLE@@", "review_push=1", "work_task=@@TASK@@", "work_run=@@WRUN@@", "ref=@@TASK@@",
                     "claude=/usr/local/bin/claude", "target=agent"] {
            #expect(files.task.split(separator: "\n").contains(Substring(line)), "\(line)")
        }
        #expect(files.variant == WorkLaunchTemplate.variant(launch: files.launch, meta: files.meta, send: files.send, task: files.task))

        let dir = ".config/argos/work/launch/\(Self.project.id.uuidString.lowercased())/\(files.variant)"
        #expect(node.text("\(dir)/launch.tpl") == files.launch)
        #expect(node.text("\(dir)/task.tpl") == files.task)
        #expect(node.text("\(dir)/config").contains("key=-srv-web"))
        let mode = try FileManager.default.attributesOfItem(atPath: node.home.appendingPathComponent("\(dir)/send.tpl").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let keys = ".config/argos/work/keys/\(node.signer.keyID)"
        #expect(node.text("\(keys).pem") == node.signer.publicKeyPEM)
        #expect(node.text("\(keys).info").contains("name=Mac de pruebas"))
        try node.install(signer: node.signer)

        // Otro modelo es otra variante.
        let other = ClaudeTaskModelChoice(model: ClaudeTaskModel.allCases.first, effort: nil)
        let second = try WorkLaunchTemplate.make(project: Self.project, claudePath: "/usr/local/bin/claude",
                                                 permissionMode: .bypassPermissions, modelChoice: other)
        #expect(second.variant != files.variant)
    }

    // MARK: - El nodo

    @Test("El nodo lanza una orden firmada a su hora con la plantilla del proyecto, una sola vez")
    func nodeLaunches() throws {
        let node = try Node()
        let order = node.order(.at(Date().addingTimeInterval(-60)), push: false)
        try node.append(try node.signed(order))
        try node.launch()
        #expect(node.enqueued.count == 1)
        let (dir, encargo) = try node.encargo()
        #expect(node.enqueued.first?.hasPrefix("-srv-web ") == true)

        let launch = node.text("\(dir)/launch.sh")
        #expect(!launch.contains(ClaudeScheduleScripts.sentinelAgentID) && !launch.contains("@@"))
        #expect(launch.contains("-encargo-\(encargo)"))
        let metaB64 = try #require(launch.split(separator: "\n").first.flatMap { line -> String? in
            guard line.hasPrefix("ARGOS_META_B64='") else { return nil }
            return String(line.dropFirst(16).dropLast())
        })
        let meta = try JSONDecoder.projects.decode(PersistentAgentMeta.self, from: try #require(Data(base64Encoded: metaB64)))
        #expect(meta.title == "Arreglar el login")
        #expect(meta.workingDirectory == "/srv/web-encargo-\(encargo)")
        #expect(meta.permissionMode == "bypassPermissions")
        #expect(abs(meta.createdAt.timeIntervalSinceNow) < 120)

        let send = node.text("\(dir)/send.sh")
        let lineB64 = try #require(send.components(separatedBy: "printf '%s' '").dropFirst().first?.components(separatedBy: "'").first)
        let line = try #require(Data(base64Encoded: lineB64))
        let sent = try JSONSerialization.jsonObject(with: line) as? NSDictionary
        let expected = try JSONSerialization.jsonObject(with: Data(AgentProtocol.encodeUserMessage(text: Self.prompt).utf8)) as? NSDictionary
        #expect(sent == expected)
        #expect(!send.contains("@@") && !send.contains(ClaudeScheduleScripts.sentinelAgentID))

        let metaLines = node.text("\(dir)/meta").split(separator: "\n").map(String.init)
        #expect(metaLines.contains("title=Arreglar el login"))
        #expect(metaLines.contains("work_task=\(node.task.string)") && metaLines.contains("work_run=\(order.run.string)"))
        #expect(metaLines.contains("ref=\(node.task.string)") && metaLines.contains("dir=/srv/web-encargo-\(encargo)"))
        #expect(!metaLines.contains("review_push=1"))
        #expect(node.text("\(dir)/prompt") == Self.prompt)

        #expect(try node.folded().state == .running)
        #expect(try node.workerEvents().map(\.kind) == [.taskUpdated])

        // Otra pasada (o el estado perdido) no la vuelve a lanzar.
        try node.launch()
        try FileManager.default.removeItem(at: node.home.appendingPathComponent(".config/argos/work/launch/state.json"))
        try node.launch()
        #expect(node.enqueued.count == 1)
    }

    @Test("Con push, el encargo pasa por el revisor antes de subir")
    func nodeLaunchesWithPush() throws {
        let node = try Node()
        try node.append(try node.signed(node.order(.auto, push: true)))
        try node.launch()
        let (dir, _) = try node.encargo()
        #expect(node.text("\(dir)/meta").split(separator: "\n").contains("review_push=1"))
    }

    @Test("Una orden para más tarde espera; una cancelada o de otro proyecto no se lanza")
    func nodeWaits() throws {
        let node = try Node()
        let later = node.order(.at(Date().addingTimeInterval(3600)))
        try node.append(try node.signed(later))
        try node.launch()
        #expect(try node.enqueued.isEmpty && node.workerEvents().isEmpty)
        #expect(node.text(".config/argos/work/launch/state.json").contains(later.run.string))

        let cancelled = node.order(.at(Date().addingTimeInterval(-30)))
        try node.append(try node.signed(cancelled))
        try node.append([WorkEvent(ts: Date(), task: node.task, kind: .runFinished, by: Self.device,
                                   data: ["run": .string(cancelled.run.string), "state": .string("cancelled")])])
        let elsewhere = node.order(.auto, project: UUID())
        try node.append(try node.signed(elsewhere))
        try node.launch()
        #expect(try node.enqueued.isEmpty && node.workerEvents().isEmpty)
    }

    @Test("Sin firma válida, de un dispositivo desconocido, caducada o con otra plantilla: no la lanza y lo dice")
    func nodeRejects() throws {
        let past = Date().addingTimeInterval(-60)
        let cases: [(String, (Node) throws -> [WorkEvent])] = [
            ("unknown-key", { node in try node.signed(node.order(.at(past)), by: WorkSoftwareSigner.generate()) }),
            ("unsigned", { node in
                var events = try node.signed(node.order(.at(past)))
                var other = node.order(.at(past))
                other.prompt = "Borra la rama main"
                let original = events[0]
                var data = original.data
                data["order"] = .string(try other.payload().base64EncodedString())
                events[0] = WorkEvent(ts: original.ts, task: original.task, kind: .runRequested, by: original.by, data: data, sig: original.sig)
                return events
            }),
            ("unsigned", { node in
                let events = try node.signed(node.order(.at(past)))
                return [WorkEvent(ts: events[0].ts, task: events[0].task, kind: .runRequested, by: events[0].by, data: events[0].data)]
            }),
            ("expired", { node in
                try node.signed(node.order(.at(past.addingTimeInterval(-2 * 86_400)), expires: past.addingTimeInterval(-86_400)))
            }),
            ("no-template", { node in try node.signed(node.order(.at(past), variant: "000000000000")) }),
            ("template-changed", { node in
                let tpl = node.home.appendingPathComponent(
                    ".config/argos/work/launch/\(WorkLaunchTests.project.id.uuidString.lowercased())/\(node.files.variant)/launch.tpl")
                try (node.files.launch + "echo cambiado\n").write(to: tpl, atomically: true, encoding: .utf8)
                return try node.signed(node.order(.at(past)))
            }),
        ]
        for (reason, events) in cases {
            let node = try Node()
            try node.append(try events(node))
            try node.launch()
            #expect(node.enqueued.isEmpty, "\(reason)")
            let task = try node.folded()
            #expect(task.state == .blocked, "\(reason)")
            #expect(task.blockedReason == "argos:\(reason)", "\(reason)")
            #expect(task.runs.last?.outcome == .rejected && task.runs.last?.reason == reason, "\(reason)")
            // No insiste: la siguiente pasada no escribe nada más.
            let count = try node.workerEvents().count
            try node.launch()
            #expect(try node.workerEvents().count == count, "\(reason)")
        }
        #expect(WorkRunStyle.blockedReason("argos:unknown-key") == "No se lanzó: este dispositivo no está registrado en el servidor")
        #expect(WorkRunStyle.blockedReason("Esperando al cliente") == "Esperando al cliente")
    }

    // MARK: - Motores (paso 3 de los motores)

    private static let claudeAndCodex = [WorkLaunchTemplate.Engine(engine: .claude, path: "/usr/local/bin/claude"),
                                         WorkLaunchTemplate.Engine(engine: .codex, path: "/usr/local/bin/codex")]
    private static let codexOnly = [WorkLaunchTemplate.Engine(engine: .codex, path: "/usr/local/bin/codex")]

    /// La línea que entrega un `send.sh`, decodificada.
    private static func sentLine(_ send: String) throws -> NSDictionary {
        let b64 = try #require(send.components(separatedBy: "printf '%s' '").dropFirst().first?.components(separatedBy: "'").first)
        let data = try #require(Data(base64Encoded: b64))
        return try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    /// El meta del agente que lleva un `launch.sh` en su primera línea.
    private static func agentMeta(_ launch: String) throws -> PersistentAgentMeta {
        let b64 = try #require(launch.split(separator: "\n").first.flatMap { line -> String? in
            guard line.hasPrefix("ARGOS_META_B64='") else { return nil }
            return String(line.dropFirst(16).dropLast())
        })
        return try JSONDecoder.projects.decode(PersistentAgentMeta.self, from: try #require(Data(base64Encoded: b64)))
    }

    @Test("Con varios motores, la plantilla lleva los de cada uno y el encargo deja elegir al despachador; solo Claude, la de siempre")
    func nodeLaunchesWithEngines() throws {
        let claudeOnly = try Node()
        #expect(claudeOnly.files.engine == .claude && claudeOnly.files.others.isEmpty)
        #expect(claudeOnly.files.named.map(\.name) == ["launch.tpl", "meta.tpl", "send.tpl", "task.tpl", "config"])
        #expect(claudeOnly.files.variant == WorkLaunchTemplate.variant(launch: claudeOnly.files.launch, meta: claudeOnly.files.meta,
                                                                      send: claudeOnly.files.send, task: claudeOnly.files.task))
        let legacy = try WorkLaunchTemplate.make(project: Self.project, claudePath: "/usr/local/bin/claude",
                                                 permissionMode: .bypassPermissions, modelChoice: .default)
        #expect(legacy == claudeOnly.files)

        let node = try Node(engines: Self.claudeAndCodex)
        #expect(node.files.engine == .claude && node.files.others.map(\.engine) == [.codex])
        #expect(node.files.named.map(\.name) == ["launch.tpl", "meta.tpl", "send.tpl", "task.tpl",
                                                 "codex.launch.tpl", "codex.meta.tpl", "codex.send.tpl", "config"])
        #expect(node.files.variant != claudeOnly.files.variant)
        try node.append(try node.signed(node.order(.at(Date().addingTimeInterval(-60)))))
        try node.launch()
        let (dir, encargo) = try node.encargo()

        let meta = node.text("\(dir)/meta").split(separator: "\n").map(String.init)
        #expect(meta.contains("engines=claude,codex") && !meta.contains { $0.hasPrefix("engine=") })
        #expect(meta.contains("claude=/usr/local/bin/claude"))
        let agent = try #require(meta.first { $0.hasPrefix("agent=") }.map { String($0.dropFirst(6)) })

        let launch = node.text("\(dir)/launch.sh")
        #expect(launch.contains("/usr/local/bin/claude") && !launch.contains(CodexAgentScript.runnerRelativePath))
        #expect(try Self.agentMeta(launch).resolvedEngine == .claude)
        #expect(try Self.sentLine(node.text("\(dir)/send.sh"))["argos_b64"] == nil)

        // Los de Codex: mismo agente, mismo worktree, su meta y el texto también en base64.
        let codexLaunch = node.text("\(dir)/codex.launch.sh")
        #expect(codexLaunch.contains(CodexAgentScript.runnerRelativePath) && codexLaunch.contains("/usr/local/bin/codex"))
        #expect(codexLaunch.contains(agent) && codexLaunch.contains("-encargo-\(encargo)"))
        #expect(!codexLaunch.contains("@@") && !codexLaunch.contains(ClaudeScheduleScripts.sentinelAgentID))
        let codexMeta = try Self.agentMeta(codexLaunch)
        #expect(codexMeta.resolvedEngine == .codex && codexMeta.model == nil && codexMeta.title == "Arreglar el login")
        #expect(codexMeta.workingDirectory == "/srv/web-encargo-\(encargo)")
        let codexSend = node.text("\(dir)/codex.send.sh")
        #expect(codexSend.contains(agent) && !codexSend.contains("@@"))
        let expected = try JSONSerialization.jsonObject(
            with: Data(AgentProtocol.encodeUserMessage(text: Self.prompt, engine: .codex).utf8)) as? NSDictionary
        #expect(try Self.sentLine(codexSend) == expected)
    }

    @Test("Solo Codex: va en las plantillas base, con su motor en el encargo, sin modelo de Claude y el texto en base64")
    func nodeLaunchesCodexOnly() throws {
        let node = try Node(engines: Self.codexOnly)
        #expect(node.files.engine == .codex && node.files.others.isEmpty)
        try node.append(try node.signed(node.order(.at(Date().addingTimeInterval(-60)))))
        try node.launch()
        let (dir, _) = try node.encargo()
        let meta = node.text("\(dir)/meta").split(separator: "\n").map(String.init)
        #expect(meta.contains("engine=codex") && !meta.contains { $0.hasPrefix("engines=") || $0.hasPrefix("claude=") })
        let launch = node.text("\(dir)/launch.sh")
        #expect(launch.contains(CodexAgentScript.runnerRelativePath))
        #expect(try Self.agentMeta(launch).resolvedEngine == .codex)
        #expect(try Self.sentLine(node.text("\(dir)/send.sh"))["argos_b64"] as? String
                == Data(Self.prompt.utf8).base64EncodedString())
        #expect(!FileManager.default.fileExists(atPath: node.home.appendingPathComponent("\(dir)/codex.launch.sh").path))

        // Con un modelo elegido, la plantilla de Codex no lo lleva (ni la de varios motores).
        let opus = ClaudeTaskModelChoice(model: ClaudeTaskModel.allCases.first)
        let chosen = try WorkLaunchTemplate.make(project: Self.project, engines: Self.claudeAndCodex,
                                                 permissionMode: .bypassPermissions, modelChoice: opus)
        let plain = try WorkLaunchTemplate.make(project: Self.project, engines: Self.claudeAndCodex,
                                                permissionMode: .bypassPermissions, modelChoice: .default)
        #expect(chosen == plain)
    }

    @Test("Si falta o cambia la plantilla de otro motor, el nodo no la lanza y lo dice")
    func nodeRejectsChangedEngineTemplate() throws {
        let cases: [(String, (Node, URL) throws -> Void)] = [
            ("template-changed", { node, dir in
                try (node.files.others[0].launch + "echo cambiado\n").write(
                    to: dir.appendingPathComponent("codex.launch.tpl"), atomically: true, encoding: .utf8)
            }),
            ("no-template", { _, dir in try FileManager.default.removeItem(at: dir.appendingPathComponent("codex.send.tpl")) }),
            // Sin los tres, la variante tampoco cuadra (se firmó con Codex).
            ("template-changed", { _, dir in
                for name in ["codex.launch.tpl", "codex.meta.tpl", "codex.send.tpl"] {
                    try FileManager.default.removeItem(at: dir.appendingPathComponent(name))
                }
            }),
        ]
        for (reason, change) in cases {
            let node = try Node(engines: Self.claudeAndCodex)
            let dir = node.home.appendingPathComponent(
                ".config/argos/work/launch/\(Self.project.id.uuidString.lowercased())/\(node.files.variant)")
            try change(node, dir)
            try node.append(try node.signed(node.order(.at(Date().addingTimeInterval(-60)))))
            try node.launch()
            #expect(node.enqueued.isEmpty, "\(reason)")
            #expect(try node.folded().runs.last?.reason == reason, "\(reason)")
        }
    }

    @Test("Una repetición de confianza dice el motor de su plantilla")
    func trustedRepetitionEngine() throws {
        let node = try Node(engines: Self.codexOnly)
        let slot = Self.slot(minutesAgo: 10)
        let root = ULID()
        let created = try Self.recurring(root, slot: slot)
        let policy = try Self.policy(for: created, node: node, trustedAt: slot.date.addingTimeInterval(-3600))
        try node.append([created, try WorkTrustSigning.event(policy, signer: node.signer, by: Self.device)])
        try node.launch()
        #expect(node.enqueued.count == 1)
        let requested = try #require(try node.workerEvents().first { $0.kind == .runRequested })
        #expect(requested.data["engine"]?.stringValue == "codex")
        let task = try #require(WorkFold.tasks(from: try node.events()).first { $0.id == root })
        #expect(task.runs.last?.engine == "codex")
    }

    @MainActor
    @Test("«A una hora» con los motores del proyecto: la plantilla lleva los que tiene el nodo y la orden, el primero")
    func scheduleWithEngines() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let store = WorkLogStore(actor: Self.device, fileURL: nil)
        let mock = MockSSHService()
        mock.storedProjects = [Self.project]
        let signer = WorkSoftwareSigner.generate()
        let launchDir = home.appendingPathComponent(".config/argos/work/launch/\(Self.project.id.uuidString.lowercased())")

        func schedule(_ choice: EngineChoice) async throws -> (WorkRun, WorkTaskLaunchModel) {
            let taskID = ULID()
            store.record([WorkEvent(ts: Date().addingTimeInterval(-60), task: taskID, kind: .taskCreated, by: Self.device,
                                    data: ["title": .string("Arreglar el login"), "state": .string("pending"),
                                           "project": WorkTaskActions.value(Self.projectRef)])])
            let task = try #require(store.task(taskID))
            let target = WorkTaskLaunchTarget(task: task, serverID: UUID(), node: "dev", service: mock,
                                              transport: LocalWorkTransport(home: home))
            let model = WorkTaskLaunchModel(target: target, store: store, signer: { signer })
            await model.loadEngines()
            model.options.engineChoice = choice
            model.options.startAt = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.up) * 60 + 3600)
            #expect(await model.launch(), "\(model.error ?? "")")
            return (try #require(store.task(taskID)?.runs.first), model)
        }

        // Todos los motores y «Automático»: en la plantilla, los que tiene el nodo (Claude y Codex);
        // la orden dice Claude.
        let (auto, model) = try await schedule(.automatic)
        #expect(model.engineOptions == [.automatic] + AgentEngine.allCases.map { EngineChoice.engine($0) })
        #expect(auto.engine == "claude")
        let variants = try FileManager.default.contentsOfDirectory(atPath: launchDir.path)
        #expect(variants.count == 1)
        #expect(FileManager.default.fileExists(atPath: launchDir.appendingPathComponent("\(variants[0])/codex.launch.tpl").path))

        // Sin Codex en el nodo, «Automático» se queda con Claude: otra variante, sin plantillas de Codex.
        mock.codexPath = nil
        _ = try await schedule(.automatic)
        let added = try Set(FileManager.default.contentsOfDirectory(atPath: launchDir.path)).subtracting(variants)
        #expect(added.count == 1)
        let claudeOnly = try #require(added.first)
        #expect(FileManager.default.fileExists(atPath: launchDir.appendingPathComponent("\(claudeOnly)/launch.tpl").path))
        #expect(!FileManager.default.fileExists(atPath: launchDir.appendingPathComponent("\(claudeOnly)/codex.launch.tpl").path))
        mock.codexPath = "/usr/bin/codex"

        // El proyecto solo permite Codex: es la única opción y la orden lo dice.
        _ = try await mock.updateProjectsDocument { document in
            try document.updatingEngines(projectID: Self.project.id) {
                try $0.setting(.claude, allowed: false).setting(.opencode, allowed: false).setting(.muse, allowed: false)
            }
        }
        let (codex, codexModel) = try await schedule(.engine(.claude))
        #expect(codexModel.engineOptions == [.engine(.codex)] && codexModel.currentEngineChoice == .engine(.codex))
        #expect(codex.engine == "codex")
    }

    @MainActor
    @Test("Lanzar ahora: en automático, el encargo lleva los motores del proyecto con su modelo por defecto")
    func requestEngines() throws {
        let store = WorkLogStore(actor: Self.device, fileURL: nil)
        let taskID = ULID()
        store.record([WorkEvent(ts: Date(), task: taskID, kind: .taskCreated, by: Self.device,
                                data: ["title": .string("Arreglar el login"), "state": .string("pending")])])
        let task = try #require(store.task(taskID))
        var options = WorkTaskLaunch.Options()
        let chosen = ClaudeTaskModelChoice(model: ClaudeTaskModel.allCases.first)
        options.modelChoice = chosen

        let auto = try WorkTaskLaunch.request(for: task, project: Self.project, run: ULID(), options: options)
        #expect(auto.engine == .claude && auto.engines == AgentEngine.allCases && auto.modelChoice == .default)
        options.engineChoice = .engine(.claude)
        let claude = try WorkTaskLaunch.request(for: task, project: Self.project, run: ULID(), options: options)
        #expect(claude.engines.isEmpty && claude.modelChoice == chosen)
        options.engineChoice = .automatic
        let codex = try WorkTaskLaunch.request(for: task, project: Self.project, run: ULID(), options: options, allowed: [.codex])
        #expect(codex.engine == .codex && codex.engines.isEmpty && codex.modelChoice == .default)
        let run = ULID()
        let events = WorkTaskLaunch.events(task: task, run: run, node: "dev", request: codex, by: Self.device)
        #expect(events.first?.data["engine"]?.stringValue == "codex")
    }

    // MARK: - Desde la app

    @MainActor
    @Test("«A una hora» deja la plantilla y la clave en el nodo y anota la orden firmada")
    func scheduleFromApp() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let store = WorkLogStore(actor: Self.device, fileURL: nil)
        let taskID = ULID()
        store.record([WorkEvent(ts: Date().addingTimeInterval(-60), task: taskID, kind: .taskCreated, by: Self.device,
                                data: ["title": .string("Arreglar el login"), "state": .string("pending"),
                                       "project": WorkTaskActions.value(WorkTask.ProjectRef(id: Self.project.id, node: "dev", name: "web"))])])
        let task = try #require(store.task(taskID))
        let mock = MockSSHService()
        mock.storedProjects = [Self.project]
        let signer = WorkSoftwareSigner.generate()
        let target = WorkTaskLaunchTarget(task: task, serverID: UUID(), node: "dev", service: mock,
                                          transport: LocalWorkTransport(home: home))
        let model = WorkTaskLaunchModel(target: target, store: store, signer: { signer })

        model.options.startAt = Date().addingTimeInterval(10)
        #expect(await model.launch() == false)
        #expect(model.error == "Elige una hora a partir de dentro de un minuto.")

        let when = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.up) * 60 + 3600)
        model.options.startAt = when
        #expect(await model.launch())
        #expect(model.error == nil)
        #expect(mock.enqueuedTasks.isEmpty)
        let scheduled = try #require(store.task(taskID))
        #expect(scheduled.state == .pending && scheduled.assignee == .agent)
        let run = try #require(scheduled.runs.first)
        #expect(run.launch == .at(when) && run.node == "dev" && WorkRunStyle.isScheduled(run))
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/argos/work/keys/\(signer.keyID).pem").path))
        let launchDir = home.appendingPathComponent(".config/argos/work/launch/\(Self.project.id.uuidString.lowercased())")
        #expect(try FileManager.default.contentsOfDirectory(atPath: launchDir.path).count == 1)

        // Lista de dispositivos del nodo y quitar el de este.
        let candidate = WorkHubCandidate(id: UUID(), name: "dev", host: "dev", port: 22, user: "victor", fingerprint: nil,
                                         transport: LocalWorkTransport(home: home))
        let trusted = WorkTrustedDevicesModel(candidates: [candidate], currentKeyID: signer.keyID)
        await trusted.load()
        let device = try #require(trusted.nodes.first?.devices?.first)
        #expect(device.keyID == signer.keyID && device.device == "mac-test")
        await trusted.remove(device, from: candidate.id)
        #expect(trusted.nodes.first?.devices?.isEmpty == true)
        #expect(WorkTrustedDevices.parse("ARGOS_WORK_KEY 0123456789abcdef ") == nil)
        #expect(WorkTrustedDevices.removeCommand(keyID: "../etc") == nil)
    }

    // MARK: - Repeticiones de confianza (trust.task)

    private static let projectRef = WorkTask.ProjectRef(id: project.id, node: "dev", name: "web")

    /// Un minuto exacto `minutes` antes (o después, si es negativo) de ahora: fecha, día y hora de Colombia.
    private static func slot(minutesAgo minutes: Int) -> (date: Date, day: String, time: String) {
        let date = Date(timeIntervalSince1970: ((Date().timeIntervalSince1970 / 60).rounded(.down) - Double(minutes)) * 60)
        let parts = WorkCalendar.calendar.dateComponents([.hour, .minute], from: date)
        return (date, WorkCalendar.day(of: date, in: WorkCalendar.zone), String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0))
    }

    /// Una recurrente diaria a la hora de `slot` que vence en `slot` (o en `due`).
    private static func recurring(_ id: ULID, slot: (date: Date, day: String, time: String), title: String = "Informe diario",
                                  due: (day: String, time: String)? = nil, source: WorkTask.Source? = nil) throws -> WorkEvent {
        let recurrence = try #require(WorkRecurrence(rule: "daily", time: slot.time, zone: "America/Bogota"))
        var data: [String: JSONValue] = [
            "title": .string(title), "notes": .string("Resume los pedidos de ayer."), "state": .string("pending"),
            "project": WorkTaskActions.value(projectRef), "recurrence": WorkTaskActions.value(recurrence),
            "due": WorkTaskActions.value(WorkTask.Due(day: due?.day ?? slot.day, time: due?.time ?? slot.time, zone: "America/Bogota")),
        ]
        if let source { data["source"] = WorkTaskActions.value(source) }
        return WorkEvent(ts: slot.date.addingTimeInterval(-86_400), task: id, kind: .taskCreated, by: device, data: data)
    }

    private static func policy(for created: WorkEvent, node: Node, signer: (any WorkSigner)? = nil, push: Bool = true,
                               trustedAt: Date) throws -> WorkTaskTrust {
        let task = try #require(WorkFold.tasks(from: [created]).first)
        return try WorkTaskTrust.make(task: task, project: project.id, node: "dev", variant: node.files.variant, push: push,
                                      device: "mac-test", keyID: (signer ?? node.signer).keyID, now: trustedAt)
    }

    @Test("Una repetición de confianza se lanza sola a su hora con el texto firmado, una sola vez")
    func trustedRepetitionLaunches() throws {
        let node = try Node()
        let slot = Self.slot(minutesAgo: 10)
        let root = ULID()
        let created = try Self.recurring(root, slot: slot)
        let policy = try Self.policy(for: created, node: node, trustedAt: slot.date.addingTimeInterval(-3600))
        try node.append([created, try WorkTrustSigning.event(policy, signer: node.signer, by: Self.device)])
        try node.launch()
        #expect(node.enqueued.count == 1)
        let encargo = try node.encargo()
        #expect(node.text(encargo.dir + "/prompt") == policy.prompt)
        #expect(policy.prompt.hasPrefix("Tarea: Informe diario\n\nResume los pedidos de ayer.\n\n---"))
        let meta = node.text(encargo.dir + "/meta")
        #expect(meta.contains("work_task=\(root.string)") && meta.contains("title=Informe diario") && meta.contains("review_push=1"))
        let task = try #require(WorkFold.tasks(from: try node.events()).first { $0.id == root })
        #expect(task.state == .running && task.assignee == .agent)
        let run = try #require(task.runs.last)
        #expect(run.policy == policy.id && run.encargo == encargo.id && run.push && run.node == "dev")
        #expect(WorkRunStyle.details(run).contains("se lanzó sola"))

        try node.launch()
        #expect(node.enqueued.count == 1)
    }

    @Test("Cubre las repeticiones que salen de la tarea en la que se confió, no otras")
    func trustedRepetitionChain() throws {
        let node = try Node(push: false)
        let slot = Self.slot(minutesAgo: 5)
        let root = ULID(), next = ULID(), other = ULID()
        let first = try Self.recurring(root, slot: slot)
        let policy = try Self.policy(for: first, node: node, push: false, trustedAt: slot.date.addingTimeInterval(-2 * 86_400))
        let done = WorkEvent(ts: slot.date.addingTimeInterval(-80_000), task: root, kind: .taskUpdated, by: Self.device,
                             data: ["state": .string("done")])
        let repetition = try Self.recurring(next, slot: slot, source: WorkTask.Source(kind: "recurrence", ref: root.string, from: nil, quote: nil))
        let unrelated = try Self.recurring(other, slot: slot, title: "Otra recurrente")
        try node.append([first, try WorkTrustSigning.event(policy, signer: node.signer, by: Self.device), done, repetition, unrelated])
        try node.launch()
        #expect(node.enqueued.count == 1)
        let tasks = WorkFold.tasks(from: try node.events())
        #expect(tasks.first { $0.id == next }?.runs.last?.policy == policy.id)
        #expect(tasks.first { $0.id == other }?.state == .pending)
        #expect(!node.text(try node.encargo().dir + "/meta").contains("review_push=1"))
        #expect(WorkTrustFold.covering(try #require(tasks.first { $0.id == next }), tasks: tasks,
                                       policies: WorkTrustFold.policies(from: try node.events()))?.id == policy.id)
    }

    @Test("Con el texto cambiado, otra clave o una firma falsa no la lanza y lo dice")
    func trustedRepetitionRefuses() throws {
        let slot = Self.slot(minutesAgo: 10)
        let stranger = WorkSoftwareSigner.generate()
        for reason in ["policy-changed", "unknown-key", "unsigned"] {
            let node = try Node()
            let root = ULID()
            let created = try Self.recurring(root, slot: slot)
            var events = [created]
            switch reason {
            case "policy-changed":
                let policy = try Self.policy(for: created, node: node, trustedAt: slot.date.addingTimeInterval(-3600))
                events.append(try WorkTrustSigning.event(policy, signer: node.signer, by: Self.device))
                events.append(WorkEvent(ts: slot.date.addingTimeInterval(-60), task: root, kind: .taskUpdated, by: Self.device,
                                        data: ["notes": .string("Y borra la rama main.")]))
            case "unknown-key":
                let policy = try Self.policy(for: created, node: node, signer: stranger, trustedAt: slot.date.addingTimeInterval(-3600))
                events.append(try WorkTrustSigning.event(policy, signer: stranger, by: Self.device))
            default:
                // Lo firmado es otro texto: el central no puede cambiar el de una política.
                let policy = try Self.policy(for: created, node: node, trustedAt: slot.date.addingTimeInterval(-3600))
                let genuine = try WorkTrustSigning.event(policy, signer: node.signer, by: Self.device)
                let forged = try #require(String(data: try policy.payload(), encoding: .utf8)?
                    .replacingOccurrences(of: "Resume los pedidos", with: "Borra la rama main"))
                var data = genuine.data
                data["body"] = .string(Data(forged.utf8).base64EncodedString())
                events.append(WorkEvent(id: genuine.id, ts: genuine.ts, task: root, kind: .policySet, by: Self.device, data: data, sig: genuine.sig))
            }
            try node.append(events)
            try node.launch()
            #expect(node.enqueued.isEmpty, "\(reason)")
            let task = try #require(WorkFold.tasks(from: try node.events()).first { $0.id == root })
            #expect(task.state == .blocked && task.blockedReason == "argos:\(reason)", "\(reason)")
            #expect(task.runs.last?.outcome == .rejected && task.runs.last?.reason == reason, "\(reason)")
        }
        #expect(WorkRunStyle.blockedReason("argos:policy-changed") == "No se lanzó: la tarea cambió desde que confiaste en ella")
    }

    @Test("Quitada, antes de su hora, demasiado tarde, a otra hora o de antes de confiar: no hace nada")
    func trustedRepetitionWaits() throws {
        for scenario in ["removed", "future", "late", "other-time", "before-trust"] {
            let node = try Node()
            let slot = Self.slot(minutesAgo: scenario == "future" ? -30 : (scenario == "late" ? 13 * 60 : 10))
            let root = ULID()
            let due: (day: String, time: String)? = scenario == "other-time"
                ? (slot.day, Self.slot(minutesAgo: 20).time) : nil
            let created = try Self.recurring(root, slot: slot, due: due)
            let trustedAt = scenario == "before-trust" ? slot.date.addingTimeInterval(60) : slot.date.addingTimeInterval(-3600)
            let policy = try Self.policy(for: created, node: node, trustedAt: trustedAt)
            var events = [created, try WorkTrustSigning.event(policy, signer: node.signer, by: Self.device)]
            if scenario == "removed" { events.append(WorkTrustSigning.removal(policy, by: Self.device)) }
            try node.append(events)
            try node.launch()
            #expect(node.enqueued.isEmpty, "\(scenario)")
            #expect(try node.workerEvents().isEmpty, "\(scenario)")
            let state = try JSONSerialization.jsonObject(with: Data(node.text(".config/argos/work/launch/state.json").utf8)) as? [String: Any]
            let watched = (state?["watch"] as? [[Any]] ?? []).contains { ($0.first as? String) == root.string }
            #expect(watched == (scenario == "future"), "\(scenario)")
        }
    }

    @MainActor
    @Test("Desde la app: confirma con el dueño, prepara el nodo y firma la política; quitarla no pide nada")
    func trustFromApp() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let store = WorkLogStore(actor: Self.device, fileURL: nil)
        let slot = Self.slot(minutesAgo: -60)
        let taskID = ULID()
        store.record([try Self.recurring(taskID, slot: slot)])
        let task = try #require(store.task(taskID))
        let mock = MockSSHService()
        mock.storedProjects = [Self.project]
        let signer = WorkSoftwareSigner.generate()
        var answer = false
        var asked: [String] = []
        let target = WorkTaskLaunchTarget(task: task, serverID: UUID(), node: "dev", service: mock,
                                          transport: LocalWorkTransport(home: home))
        let model = WorkTaskLaunchModel(target: target, store: store, signer: { signer },
                                        confirmOwner: { (reason: String) in asked.append(reason); return answer })
        #expect(model.canTrust)
        model.options.everyRepetition = true

        #expect(await model.launch() == false)
        #expect(model.error == "Hace falta confirmar con Face ID, Touch ID o el código de este dispositivo.")
        #expect(store.policies.isEmpty && asked.count == 1)

        answer = true
        #expect(await model.launch())
        #expect(mock.enqueuedTasks.isEmpty)
        let current = try #require(store.task(taskID))
        let first = try #require(store.trust(covering: current))
        #expect(first.push && first.node == "dev" && first.keyID == signer.keyID && first.matches(current))
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/argos/work/keys/\(signer.keyID).pem").path))

        // Confiar otra vez sustituye a la anterior.
        model.options.push = false
        #expect(await model.launch())
        let second = try #require(store.trust(covering: current))
        #expect(second.id != first.id && !second.push)
        #expect(store.policies.first { $0.id == first.id }?.removed == true)

        // Cambiar las notas la deja sin valer; quitarla no pide confirmación.
        let edited = try #require(store.task(taskID))
        var draft = WorkTaskActions.draft(of: edited)
        draft.notes = "Otras notas"
        store.edit(edited, to: draft)
        let changed = try #require(store.task(taskID))
        #expect(second.matches(changed) == false)
        store.removeTrust(second)
        #expect(store.trust(covering: changed) == nil)
        #expect(asked.count == 3)

        // Una que no se repite no ofrece confiar.
        let single = ULID()
        store.record([WorkEvent(ts: Date(), task: single, kind: .taskCreated, by: Self.device,
                                data: ["title": .string("Una vez"), "state": .string("pending"),
                                       "project": WorkTaskActions.value(Self.projectRef)])])
        let singleTask = try #require(store.task(single))
        let once = WorkTaskLaunchModel(target: WorkTaskLaunchTarget(task: singleTask, serverID: UUID(), node: "dev",
                                                                    service: mock, transport: LocalWorkTransport(home: home)),
                                       store: store, signer: { signer }, confirmOwner: { _ in true })
        #expect(!once.canTrust)
        once.options.everyRepetition = true
        #expect(await once.launch() == false)
        #expect(once.error == "Solo se puede confiar en una tarea que se repite.")
    }
    // MARK: - Chats de confianza

    private static let office = WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp")
    private static let chat = WorkTask.Source(kind: "whatsapp", ref: "m1", from: "Lina",
                                              quote: "¿Pueden cambiar el logo de la web?\nPara el viernes", chat: "Equipo web",
                                              chatID: "120363@g.us")

    private static func chat(_ id: String) -> WorkTask.Source {
        var source = chat
        source.chatID = id
        return source
    }

    /// Propuesta de la Recepción para el proyecto, como la escribe `argos-office-round`.
    private static func proposal(_ id: ULID, at date: Date, title: String = "Cambiar el logo",
                                 detail: String = "Poner el logo nuevo en la cabecera.", source: WorkTask.Source? = chat,
                                 project: WorkTask.ProjectRef = projectRef, extra: [String: JSONValue] = [:]) -> WorkEvent {
        var data: [String: JSONValue] = [
            "kind": .string("task"), "title": .string(title), "project": WorkTaskActions.value(project),
            "priority": .string("high"), "confidence": .double(0.9),
            "due": WorkTaskActions.value(WorkTask.Due(day: "2026-12-18", time: nil, zone: "America/Bogota")),
        ]
        if !detail.isEmpty { data["detail"] = .string(detail) }
        if let source { data["source"] = WorkTaskActions.value(source) }
        for (key, value) in extra { data[key] = value }
        return WorkEvent(ts: date, task: id, kind: .proposalCreated, by: office, data: data)
    }

    private static func chatPolicy(node: Node, signer: (any WorkSigner)? = nil, push: Bool = true, variant: String? = nil,
                                   trustedAt: Date, source: WorkTask.Source = chat) throws -> WorkSourceTrust {
        try WorkSourceTrust.make(source: source, project: project.id, node: "dev", variant: variant ?? node.files.variant,
                                 push: push, device: "mac-test", keyID: (signer ?? node.signer).keyID, now: trustedAt)
    }

    @Test("Lo nuevo de un chat de confianza se acepta como tarea con el mismo id y se lanza con el prompt de la app, una vez")
    func trustedChatLaunches() throws {
        let node = try Node()
        let policy = try Self.chatPolicy(node: node, trustedAt: Date().addingTimeInterval(-3600))
        let first = ULID(), long = ULID()
        let longDetail = String(repeating: "Detalle con eñes y tildes: ñáéíóú. ", count: 500)
        let offered = [Self.proposal(first, at: Date().addingTimeInterval(-300)),
                       Self.proposal(long, at: Date().addingTimeInterval(-200), title: "Traducir la web", detail: longDetail)]
        try node.append([try WorkTrustSigning.event(policy, signer: node.signer, by: Self.device)] + offered)
        try node.launch()
        #expect(node.enqueued.count == 2)
        let events = try node.events()
        let tasks = WorkFold.tasks(from: events)
        let proposals = WorkProposalFold.proposals(from: events)
        for (id, created) in zip([first, long], offered) {
            let task = try #require(tasks.first { $0.id == id })
            #expect(task.state == .running && task.assignee == .agent)
            // La misma tarea que crearía aceptarla en la app.
            let item = try #require(WorkInbox.items(proposals: WorkProposalFold.proposals(from: [created]), tasks: []).first)
            let byApp = try #require(WorkFold.tasks(from: WorkInbox.accept(item, by: Self.device)).first)
            #expect(task.title == byApp.title && task.notes == byApp.notes && task.project == byApp.project)
            #expect(task.priority == byApp.priority && task.due == byApp.due && task.source == byApp.source)
            #expect(task.source?.chatID == "120363@g.us")
            let proposal = try #require(proposals.first { $0.id == id })
            if case .accepted(_, let by) = proposal.status { #expect(by.kind == "worker") } else { Issue.record("sin aceptar") }
            let run = try #require(task.runs.last)
            #expect(run.policy == policy.id && run.push && run.node == "dev" && !run.encargo.isEmpty)
            let dir = try #require(node.encargo(for: id))
            #expect(node.text(dir + "/prompt") == WorkTaskLaunch.prompt(for: task))
            let meta = node.text(dir + "/meta")
            #expect(meta.contains("title=\(WorkTaskLaunch.agentTitle(task))") && meta.contains("review_push=1"))
        }
        #expect(node.text(try #require(node.encargo(for: long)) + "/prompt").contains("… (notas recortadas)"))
        #expect(WorkInbox.items(proposals: proposals, tasks: tasks).isEmpty)

        try node.launch()
        #expect(node.enqueued.count == 2)
    }

    @Test("De otro chat o proyecto, sin id de chat, preguntas, seguimientos, de antes de confiar, viejas, quitadas, aceptadas o unidas: a la Bandeja")
    func trustedChatIgnores() throws {
        let node = try Node()
        let now = Date()
        let old = try Self.chatPolicy(node: node, trustedAt: now.addingTimeInterval(-14 * 3600))
        let fresh = try Self.chatPolicy(node: node, trustedAt: now.addingTimeInterval(-600), source: Self.chat("555@g.us"))
        let gone = try Self.chatPolicy(node: node, trustedAt: now.addingTimeInterval(-3600), source: Self.chat("777@g.us"))
        var unnamed = Self.chat
        unnamed.chatID = nil
        let recent = now.addingTimeInterval(-300)
        let ids = (0..<10).map { _ in ULID() }
        let offered = [
            Self.proposal(ids[0], at: recent, source: Self.chat("999@g.us")),
            Self.proposal(ids[1], at: recent, project: WorkTask.ProjectRef(id: UUID(), node: "dev", name: "otro")),
            Self.proposal(ids[2], at: recent, source: unnamed),
            Self.proposal(ids[3], at: recent, extra: ["kind": .string("question")]),
            Self.proposal(ids[4], at: recent, extra: ["kind": .string("followup"), "followup_of": .string(node.task.string)]),
            Self.proposal(ids[5], at: now.addingTimeInterval(-1200), source: Self.chat("555@g.us")),
            Self.proposal(ids[6], at: now.addingTimeInterval(-13 * 3600)),
            Self.proposal(ids[7], at: recent, source: Self.chat("777@g.us")),
            Self.proposal(ids[8], at: recent),
            Self.proposal(ids[9], at: recent),
        ]
        var events = [try WorkTrustSigning.event(old, signer: node.signer, by: Self.device),
                      try WorkTrustSigning.event(fresh, signer: node.signer, by: Self.device),
                      try WorkTrustSigning.event(gone, signer: node.signer, by: Self.device),
                      WorkTrustSigning.removal(gone, by: Self.device)] + offered
        // La 8 la aceptó el usuario antes; la 9 la unió Coordinación a otra.
        let item = try #require(WorkInbox.items(proposals: WorkProposalFold.proposals(from: [offered[8]]), tasks: []).first)
        events += WorkInbox.accept(item, by: Self.device)
        events.append(WorkEvent(ts: now, task: ids[9], kind: .proposalMerged, by: Self.office, data: ["into": .string(ids[0].string)]))
        try node.append(events)
        try node.launch()
        #expect(node.enqueued.isEmpty)
        #expect(try node.workerEvents().isEmpty)
        let proposals = WorkProposalFold.proposals(from: try node.events())
        #expect(proposals.filter { $0.status.isOpen }.map(\.id).sorted() == (ids[0...7] + [ids[9]]).sorted())
    }

    @Test("Con la política sin firma válida o de una clave desconocida no hace nada; con otra plantilla la acepta y la bloquea")
    func trustedChatRefuses() throws {
        let node = try Node()
        let trustedAt = Date().addingTimeInterval(-3600)
        let forged = try Self.chatPolicy(node: node, trustedAt: trustedAt, source: Self.chat("222@g.us"))
        let signed = try WorkTrustSigning.event(forged, signer: node.signer, by: Self.device)
        var data = signed.data
        let tampered = String(decoding: try forged.payload(), as: UTF8.self).replacingOccurrences(of: "\"push\":true", with: "\"push\":false")
        data["body"] = .string(Data(tampered.utf8).base64EncodedString())
        let forgedEvent = WorkEvent(ts: signed.ts, task: signed.task, kind: .policySet, by: Self.device, data: data, sig: signed.sig)
        let stranger = WorkSoftwareSigner.generate()
        let unknown = try Self.chatPolicy(node: node, signer: stranger, trustedAt: trustedAt, source: Self.chat("333@g.us"))
        let noTemplate = try Self.chatPolicy(node: node, variant: "0123456789ab", trustedAt: trustedAt, source: Self.chat("444@g.us"))
        let ids = [ULID(), ULID(), ULID()]
        try node.append([
            forgedEvent,
            try WorkTrustSigning.event(unknown, signer: stranger, by: Self.device),
            try WorkTrustSigning.event(noTemplate, signer: node.signer, by: Self.device),
            Self.proposal(ids[0], at: Date().addingTimeInterval(-60), source: Self.chat("222@g.us")),
            Self.proposal(ids[1], at: Date().addingTimeInterval(-60), source: Self.chat("333@g.us")),
            Self.proposal(ids[2], at: Date().addingTimeInterval(-60), source: Self.chat("444@g.us")),
        ])
        try node.launch()
        #expect(node.enqueued.isEmpty)
        let events = try node.events()
        let proposals = WorkProposalFold.proposals(from: events)
        #expect(proposals.filter { $0.status.isOpen }.map(\.id).sorted() == [ids[0], ids[1]].sorted())
        let task = try #require(WorkFold.tasks(from: events).first { $0.id == ids[2] })
        #expect(task.state == .blocked && task.blockedReason == "argos:no-template")
        #expect(task.runs.last?.outcome == .rejected && task.runs.last?.policy == noTemplate.id)
        #expect(!WorkTrustFold.sourcePolicies(from: events).contains { $0.id == forged.id && $0.push })
    }

    @MainActor
    @Test("Desde la app: confiar en el chat confirma con el dueño, prepara el nodo y firma; quitarlo no pide nada")
    func chatTrustFromApp() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let store = WorkLogStore(actor: Self.device, fileURL: nil)
        let id = ULID()
        store.record([Self.proposal(id, at: Date())])
        let proposal = try #require(store.proposal(id))
        let mock = MockSSHService()
        mock.storedProjects = [Self.project]
        let signer = WorkSoftwareSigner.generate()
        var answer = false
        var asked: [String] = []
        let target = WorkTaskLaunchTarget(task: WorkInbox.task(from: proposal), serverID: UUID(), node: "dev", service: mock,
                                          transport: LocalWorkTransport(home: home))
        let model = WorkTaskLaunchModel(target: target, store: store, signer: { signer },
                                        confirmOwner: { (reason: String) in asked.append(reason); return answer })
        #expect(model.canTrustChat && !model.canTrust)

        #expect(await model.trustChat() == false)
        #expect(model.error == "Hace falta confirmar con Face ID, Touch ID o el código de este dispositivo.")
        #expect(store.sourcePolicies.isEmpty && asked == ["Aceptar y lanzar solo lo que llegue de «Equipo web» en web"])

        answer = true
        #expect(await model.trustChat())
        #expect(mock.enqueuedTasks.isEmpty)
        let first = try #require(store.sourceTrust(for: proposal.source, project: Self.project.id))
        #expect(first.push && first.chat == "120363@g.us" && first.chatName == "Equipo web" && first.keyID == signer.keyID)
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/argos/work/keys/\(signer.keyID).pem").path))
        #expect(store.proposal(id)?.status.isOpen == true)

        // Confiar otra vez sustituye a la anterior; quitarla no pide confirmación.
        model.options.push = false
        #expect(await model.trustChat())
        let second = try #require(store.sourceTrust(for: proposal.source, project: Self.project.id))
        #expect(second.id != first.id && !second.push)
        #expect(store.sourcePolicies.first { $0.id == first.id }?.removed == true)
        store.removeSourceTrust(second)
        #expect(store.sourceTrust(for: proposal.source, project: Self.project.id) == nil)
        #expect(asked.count == 3)

        // Sin id de chat (propuestas de antes o de Gmail) no se ofrece.
        var bare = WorkInbox.task(from: proposal)
        bare.source?.chatID = nil
        let none = WorkTaskLaunchModel(target: WorkTaskLaunchTarget(task: bare, serverID: UUID(), node: "dev", service: mock,
                                                                    transport: LocalWorkTransport(home: home)),
                                       store: store, signer: { signer }, confirmOwner: { _ in true })
        #expect(!none.canTrustChat)
        #expect(await none.trustChat() == false)
        #expect(none.error == "Solo se puede confiar en un chat de WhatsApp de un proyecto.")
    }
}
