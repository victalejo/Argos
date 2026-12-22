//
//  OfficeReplyTests.swift
//  ArgosTests
//
//  Comunicación (Argos 3.0, fase 4): el puesto que redacta respuestas, contra el `argos-work`
//  real con un `claude` simulado, y el envío del central (`argos-office-fetch reply`) contra
//  un WAHA y un `docker` simulados en 127.0.0.1. Nada sale del Mac.
//

import Foundation
import Testing
@testable import Argos

extension OfficeTests {

    private static let device = WorkEvent.Actor(kind: "device", id: "mac-test")
    private static let communication = WorkEvent.Actor(kind: "office", id: "comunicacion")

    /// Una tarea de WhatsApp de `project` y su cierre `minutesAgo` minutos atrás.
    private func whatsAppTask(_ title: String, project: WorkTask.ProjectRef, chat: String = "1@g.us", chatID: Bool = true,
                              doneMinutesAgo: Double? = 1) throws -> (ULID, [WorkEvent]) {
        let source = WorkTask.Source(kind: "whatsapp", ref: "false_\(chat)_3EB0ABC_57300@lid", from: "Lina Pérez",
                                     quote: "¿Pueden \(title.lowercased())?", chat: "Equipo \(project.name)",
                                     chatID: chatID ? chat : nil)
        let created = try #require(WorkTaskActions.create(WorkTaskDraft(title: title, notes: "Detalle de \(title)", project: project,
                                                                        source: source),
                                                          by: Self.device, now: Date().addingTimeInterval(-3600)))
        let id = try #require(created.task)
        guard let doneMinutesAgo else { return (id, [created]) }
        let done = WorkEvent(ts: Date().addingTimeInterval(-doneMinutesAgo * 60), task: id, kind: .taskUpdated, by: Self.device,
                             data: ["state": .string("done")])
        return (id, [created, done])
    }

    private func draft(_ task: ULID, _ text: String, at date: Date = Date()) -> WorkEvent {
        WorkEvent(ts: date, task: task, kind: .replyDrafted, by: Self.communication,
                  data: ["channel": .string("whatsapp"), "text": .string(text)])
    }

    private func replyRun(_ office: Office) throws -> LocalShell.Result {
        try LocalShell.run("sh \"$HOME/\(OfficeReplyScript.installedRelativePath)\"", home: office.home)
    }

    // MARK: - Comunicación

    @Test("Comunicación trabaja aunque el lector deje su cerrojo de envíos en la misma carpeta (un solo usuario)",
          .enabled(if: OfficeTests.hasJQ))
    func communicationBesideReaderLock() throws {
        let office = try Office()
        let state = office.home.appendingPathComponent("\(OfficeReception.directory)/state")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let readerLock = state.appendingPathComponent("reply.lock")
        let status = state.appendingPathComponent("reply-status.json")
        func written() throws -> String? {
            (try JSONSerialization.jsonObject(with: Data(contentsOf: status)) as? [String: Any])?["state"] as? String
        }
        // El archivo que deja argos-office-fetch: no lo toca y no la detiene.
        try Data().write(to: readerLock)
        #expect(try replyRun(office).exitCode == 0)
        #expect(try written() == "ok")
        #expect(FileManager.default.fileExists(atPath: readerLock.path))

        // La carpeta que dejaba la versión 3 se quita: el lector no podría abrir su cerrojo.
        try FileManager.default.removeItem(at: readerLock)
        try FileManager.default.removeItem(at: status)
        try FileManager.default.createDirectory(at: readerLock, withIntermediateDirectories: false)
        #expect(try replyRun(office).exitCode == 0)
        #expect(try written() == "ok")
        #expect(!FileManager.default.fileExists(atPath: readerLock.path))
    }

    @Test("Comunicación redacta la respuesta de lo que se hace desde que se instaló, una vez por ciclo",
          .enabled(if: OfficeTests.hasJQ))
    func communicationDrafts() async throws {
        let office = try Office()
        // Lo hecho antes de instalar el puesto no se responde.
        let (_, before) = try whatsAppTask("Cambiar el logo", project: pamela, doneMinutesAgo: 2)
        try await office.append(before)
        #expect(try replyRun(office).exitCode == 0)
        #expect(office.calls == 0)

        let (task, events) = try whatsAppTask("Subir la tarifa", project: pamela, doneMinutesAgo: -0.01)
        let (example, exampleEvents) = try whatsAppTask("Arreglar el menú", project: pamela, doneMinutesAgo: 60 * 24 * 8)
        let sentExample = WorkEvent(ts: Date().addingTimeInterval(-86400), task: example, kind: .replySent,
                                    by: WorkEvent.Actor(kind: "script", id: "argos-office-fetch"),
                                    data: ["channel": .string("whatsapp"), "text": .string("Listo parce, ya quedó el menú 🙌")])
        let run = WorkEvent(ts: Date(), task: task, kind: .runFinished, by: WorkEvent.Actor(kind: "worker", id: "argos-work"),
                            data: ["run": .string(ULID().string), "state": .string("done"), "verdict": .string("complete"),
                                   "summary": .string("Subí la tarifa a 120.000 en la web y en el formulario.")])
        let note = try #require(WorkTaskActions.comment("Ojo: solo en la web, no en la app.",
                                                        on: WorkFold.tasks(from: events)[0], by: Self.device))
        try await office.append(events + exampleEvents + [sentExample, run, note])
        let (otherTask, otherEvents) = try whatsAppTask("Otra cosa", project: other, chat: "2@g.us", doneMinutesAgo: -0.01)
        try await office.append(otherEvents)

        try office.answer(structured: ["respuestas": [
            ["tarea": task.string, "texto": "  ¡Listo, Lina! Ya subí la tarifa a 120.000 en la web.\u{01}  "],
            ["tarea": otherTask.string, "texto": String(repeating: "largo ", count: 400)],
            ["tarea": ULID().string, "texto": "De una tarea que no se pidió"],
        ]])
        let result = try replyRun(office)
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(office.calls == 1)
        let prompt = office.text("claude-prompt.txt")
        for fragment in ["Subir la tarifa", "120.000", "Ojo: solo en la web", "Listo parce, ya quedó el menú", "\"es_grupo\": true",
                         "\"dueno\": \"Dueño\"", "Lina Pérez", "¿Pueden subir la tarifa?", otherTask.string] {
            #expect(prompt.contains(fragment), "\(fragment)")
        }
        #expect(!prompt.contains("Cambiar el logo") && !prompt.contains("\"clave\""))
        #expect(office.args.contains("--json-schema") && office.args.contains("--tools"))
        #expect(office.args.contains("\(office.home.path)/\(OfficeReception.directory)/prompts/reply.md"))

        let tasks = WorkFold.tasks(from: try await office.events())
        let reply = try #require(tasks.first { $0.id == task }?.reply)
        #expect(reply.status == .drafted)
        #expect(reply.draft?.text == "¡Listo, Lina! Ya subí la tarifa a 120.000 en la web.")
        #expect(tasks.first { $0.id == otherTask }?.reply == nil)
        let drafted = try await office.events().filter { $0.kind == .replyDrafted }
        #expect(drafted.count == 1 && drafted.first?.by == Self.communication)

        // El borrador espera al usuario; el que quedó sin respuesta se reintenta hasta tres veces.
        try office.answer(structured: ["respuestas": [[String: Any]]()])
        for _ in 0..<3 { try replyRun(office) }
        #expect(office.calls == 3)
        #expect(!office.text("claude-prompt.txt").contains(task.string))
        try replyRun(office)
        #expect(office.calls == 3)

        // Pedir otro: con la indicación y el borrador anterior.
        let current = try #require(WorkFold.tasks(from: try await office.events()).first { $0.id == task })
        try await office.append([WorkReplies.request(for: current, hint: "Más corto", by: Self.device)])
        try Data().write(to: office.home.appendingPathComponent("locked"))
        try replyRun(office)
        #expect(office.calls == 3)
        try FileManager.default.removeItem(at: office.home.appendingPathComponent("locked"))
        try office.answer(structured: ["respuestas": [["tarea": task.string, "texto": "Listo, tarifa arriba 👍"]]])
        try replyRun(office)
        #expect(office.calls == 4)
        let second = office.text("claude-prompt.txt")
        #expect(second.contains("\"indicacion\": \"Más corto\"") && second.contains("\"borrador_anterior\": \"¡Listo, Lina!"))
        let latest = try await office.events().filter { $0.kind == .replyDrafted }.last
        #expect(latest?.data["text"]?.stringValue == "Listo, tarifa arriba 👍")
        #expect(latest?.data["hint"]?.stringValue == "Más corto")
        #expect(WorkFold.tasks(from: try await office.events()).first { $0.id == task }?.reply?.status == .drafted)

        let metrics = office.text("\(OfficeReception.directory)/metrics/coord.ndjson")
        #expect(metrics.contains("\"kind\":\"reply\""))
    }

    // MARK: - Lectura de WhatsApp

    @Test("Un chat de dos proyectos se lee una vez de WAHA y sus mensajes llevan los dos",
          .enabled(if: OfficeTests.hasPython))
    func fetchSharedChat() async throws {
        let shared = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(shared) }
        let inbox = shared.appendingPathComponent("inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let central = try Central(chats: ["1@g.us": pamela, "2@g.us": other], inbox: inbox)
        let file = central.home.appendingPathComponent(OfficeSources.relativePath)
        var sources = OfficeSources(json: try String(contentsOf: file, encoding: .utf8))
        sources.listen(chatID: "1@g.us", name: "Grupo", for: other)
        try sources.encoded().write(to: file, atomically: true, encoding: .utf8)
        let ts = Int(Date().timeIntervalSince1970) - 60
        let messages: [String: Any] = [
            "1@g.us": [["id": "false_1@g.us_AAA", "timestamp": ts, "fromMe": false, "body": "Logo y precios", "_data": ["notifyName": "Lina"]]],
            "2@g.us": [["id": "false_2@g.us_BBB", "timestamp": ts, "fromMe": false, "body": "Solo del otro", "_data": ["notifyName": "Ana"]]],
        ]
        try JSONSerialization.data(withJSONObject: messages).write(to: central.home.appendingPathComponent("waha-messages.json"))

        let output = try await central.transport.runWorkCommand("python3 \"$HOME/\(OfficeFetchScript.installedRelativePath)\" fetch")
        #expect(output.exitCode == 0, "\(output.stderr)")

        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: inbox.path).first { $0.hasPrefix("wa-") })
        let batch = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: inbox.appendingPathComponent(name))) as? [String: Any])
        let list = try #require(batch["messages"] as? [[String: Any]])
        #expect(list.count == 2)
        let both = try #require(list.first { $0["id"] as? String == "false_1@g.us_AAA" })
        #expect(both["project"] as? String == pamela.id.uuidString)
        #expect(both["projects"] as? [String] == [pamela.id.uuidString, other.id.uuidString])
        #expect(list.first { $0["id"] as? String == "false_2@g.us_BBB" }?["projects"] as? [String] == [other.id.uuidString])
        let keys = (batch["projects"] as? [String: Any]).map { Set($0.keys) } ?? []
        #expect(keys == [pamela.id.uuidString, other.id.uuidString])
        // Una lectura por chat, aunque lo escuchen dos proyectos.
        let gets = ((try? String(contentsOf: central.home.appendingPathComponent("waha-get.ndjson"), encoding: .utf8)) ?? "")
            .split(separator: "\n")
        #expect(gets.filter { $0.contains("/chats/1%40g.us/") }.count == 1)
        let status = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: shared.appendingPathComponent("whatsapp-status.json"))) as? [String: Any])
        #expect(status["chats"] as? Int == 2)
    }

    // MARK: - Envío desde el central

    /// Un central con `argos-work`, el lector instalado, las fuentes de `pamela` y un WAHA
    /// simulado (`docker` en el PATH que lo señala en 127.0.0.1).
    final class Central {
        let home: URL
        let server: Process
        let port: Int

        /// La bandeja de la oficina (`ARGOS_OFFICE_INBOX`): la cola de correo va a su lado.
        let inbox: URL?

        init(chats: [String: WorkTask.ProjectRef], mail: [(WorkTask.ProjectRef, OfficeSources.Mail)] = [],
             inbox: URL? = nil) throws {
            self.inbox = inbox
            home = try LocalShell.makeTemporaryDirectory()
            let work = try LocalShell.run(WorkScript.installCommand, home: home)
            #expect(work.exitCode == 0, "\(work.stderr)")
            let script = home.appendingPathComponent(OfficeFetchScript.installedRelativePath)
            try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
            try OfficeFetchScript.source.write(to: script, atomically: true, encoding: .utf8)
            var sources = OfficeSources()
            var projects: [UUID: (WorkTask.ProjectRef, [WhatsAppChat], OfficeSources.Mail)] = [:]
            for (chat, project) in chats {
                var entry = projects[project.id] ?? (project, [], OfficeSources.Mail())
                entry.1.append(WhatsAppChat(id: chat, name: "Grupo", isGroup: true))
                projects[project.id] = entry
            }
            for (project, settings) in mail {
                var entry = projects[project.id] ?? (project, [], OfficeSources.Mail())
                entry.2 = settings
                projects[project.id] = entry
            }
            for (project, selected, settings) in projects.values {
                sources.set(project: project, about: "", chats: selected, mail: settings)
            }
            try sources.encoded().write(to: home.appendingPathComponent(OfficeSources.relativePath), atomically: true, encoding: .utf8)

            let bin = home.appendingPathComponent("bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let docker = bin.appendingPathComponent("docker")
            try """
            #!/bin/sh
            case "$3" in
              *Config.Env*) echo '["PATH=/bin","WAHA_API_KEY=clave-de-prueba"]' ;;
              *Networks*) echo '{"red":{"IPAddress":"127.0.0.1"}}' ;;
              *) exit 1 ;;
            esac

            """.write(to: docker, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: docker.path)

            let waha = home.appendingPathComponent("waha.py")
            try Self.waha.write(to: waha, atomically: true, encoding: .utf8)
            let portFile = home.appendingPathComponent("waha-port")
            server = Process()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.arguments = ["-I", waha.path, portFile.path, home.appendingPathComponent("waha.ndjson").path, home.path]
            try server.run()
            var found: Int?
            for _ in 0..<100 where found == nil {
                found = (try? String(contentsOf: portFile, encoding: .utf8)).flatMap { Int($0) }
                if found == nil { Thread.sleep(forTimeInterval: 0.05) }
            }
            port = try #require(found)
        }

        deinit {
            server.terminate()
            LocalShell.remove(home)
        }

        /// WAHA simulado: guarda cada envío y responde como GOWS (o 500 si existe `waha-fail`). Al
        /// leer, la sesión está en marcha y cada chat devuelve sus mensajes de `waha-messages.json`
        /// (cada lectura queda en `waha-get.ndjson`).
        static let waha = #"""
        import http.server, json, os, sys, urllib.parse
        port_file, log_file, home = sys.argv[1], sys.argv[2], sys.argv[3]
        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass
            def do_GET(self):
                path = urllib.parse.urlsplit(self.path).path
                if path.startswith("/api/sessions/"):
                    out = {"status": "WORKING"}
                else:
                    with open(os.path.join(home, "waha-get.ndjson"), "a") as f:
                        f.write(json.dumps({"path": path}) + "\n")
                    try:
                        with open(os.path.join(home, "waha-messages.json")) as f:
                            by_chat = json.load(f)
                    except OSError:
                        by_chat = {}
                    chat = urllib.parse.unquote(path.split("/chats/")[1].split("/")[0]) if "/chats/" in path else ""
                    out = by_chat.get(chat, [])
                data = json.dumps(out).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
                with open(log_file, "a") as f:
                    f.write(json.dumps({"path": self.path, "key": self.headers.get("X-Api-Key"), "body": body}) + "\n")
                if os.path.exists(os.path.join(home, "waha-fail")):
                    self.send_response(500)
                    self.end_headers()
                    return
                out = json.dumps({"id": {"_serialized": "true_" + body["chatId"] + "_3EB0SENT"}}).encode()
                self.send_response(201)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(out)))
                self.end_headers()
                self.wfile.write(out)
        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        with open(port_file + ".tmp", "w") as f:
            f.write(str(server.server_port))
        os.rename(port_file + ".tmp", port_file)
        server.serve_forever()
        """#

        var transport: any WorkTransport {
            let office = inbox.map { " ARGOS_OFFICE_INBOX=\(ShellQuoting.singleQuoted($0.path))" } ?? ""
            return PrefixedTransport(base: LocalWorkTransport(home: home),
                                     prefix: "export PATH=\(ShellQuoting.singleQuoted(home.path + "/bin")):\"$PATH\" ARGOS_OFFICE_WAHA_PORT=\(port)\(office) no_proxy='*';")
        }

        func append(_ events: [WorkEvent]) async throws {
            try await WorkLogClient(transport: LocalWorkTransport(home: home)).append(events)
        }

        func events() async throws -> [WorkEvent] {
            try await WorkLogClient(transport: LocalWorkTransport(home: home)).page(after: 0).events
        }

        /// Lo que recibió WAHA.
        var requests: [[String: Any]] {
            ((try? String(contentsOf: home.appendingPathComponent("waha.ndjson"), encoding: .utf8)) ?? "")
                .split(separator: "\n")
                .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }

        func send(_ task: ULID, draft: ULID, text: String) async throws -> WorkEvent {
            try await OfficeReplyClient(transport: transport).send(task: task, draft: draft, text: text, device: "mac-test")
        }
    }

    @Test("El central envía al chat de origen citando el mensaje, una sola vez y solo el borrador vigente",
          .enabled(if: OfficeTests.hasPython))
    func centralSends() async throws {
        let central = try Central(chats: ["1@g.us": pamela, "2@g.us": other])
        let (task, events) = try whatsAppTask("Subir la tarifa", project: pamela)
        let first = draft(task, "¡Listo, Lina!", at: Date().addingTimeInterval(-30))
        let second = draft(task, "¡Listo, Lina! Ya subí la tarifa.")
        try await central.append(events + [first, second])

        await #expect(throws: OfficeReplyError.staleDraft) { try await central.send(task, draft: first.id, text: "Hola") }
        await #expect(throws: OfficeReplyError.staleDraft) { try await central.send(task, draft: ULID(), text: "Hola") }
        await #expect(throws: OfficeReplyError.badText) { try await central.send(task, draft: second.id, text: "  ") }
        #expect(central.requests.isEmpty)

        // Falla WAHA: no queda como enviada y se puede reintentar.
        try Data().write(to: central.home.appendingPathComponent("waha-fail"))
        await #expect(throws: OfficeReplyError.failed("HTTP 500")) {
            try await central.send(task, draft: second.id, text: "¡Listo, Lina! Ya subí la tarifa a 120.000.")
        }
        try FileManager.default.removeItem(at: central.home.appendingPathComponent("waha-fail"))

        let sent = try await central.send(task, draft: second.id, text: "¡Listo, Lina! Ya subí la tarifa a 120.000.")
        #expect(sent.kind == .replySent && sent.task == task && sent.by == WorkEvent.Actor(kind: "script", id: "argos-office-fetch"))
        #expect(sent.data["text"]?.stringValue == "¡Listo, Lina! Ya subí la tarifa a 120.000.")
        #expect(sent.data["draft"]?.stringValue == second.id.string && sent.data["edited"] == .bool(true))
        #expect(sent.data["message"]?.stringValue == "true_1@g.us_3EB0SENT" && sent.data["device"]?.stringValue == "mac-test")
        let requests = central.requests
        #expect(requests.count == 2)
        let request = try #require(requests.last)
        #expect(request["path"] as? String == "/api/sendText" && request["key"] as? String == "clave-de-prueba")
        let body = try #require(request["body"] as? [String: String])
        #expect(body == ["session": "default", "chatId": "1@g.us", "text": "¡Listo, Lina! Ya subí la tarifa a 120.000.",
                         "reply_to": "false_1@g.us_3EB0ABC_57300@lid"])

        // Queda en el log y no se repite.
        let logged = try await central.events()
        #expect(logged.contains(sent))
        #expect(WorkFold.tasks(from: logged).first { $0.id == task }?.reply?.status == .sent(at: sent.ts, text: body["text"] ?? ""))
        await #expect(throws: OfficeReplyError.alreadySent) { try await central.send(task, draft: second.id, text: "Otra vez") }
        #expect(central.requests.count == 2)
    }

    @Test("El central no envía lo que no está hecho, lo descartado ni a un chat que el proyecto no escucha",
          .enabled(if: OfficeTests.hasPython))
    func centralRefuses() async throws {
        let central = try Central(chats: ["1@g.us": pamela, "2@g.us": other])
        let (open, openEvents) = try whatsAppTask("Abierta", project: pamela, doneMinutesAgo: nil)
        let openDraft = draft(open, "Hola")
        let (foreign, foreignEvents) = try whatsAppTask("De otro chat", project: pamela, chat: "2@g.us")
        let foreignDraft = draft(foreign, "Hola")
        let (unknown, unknownEvents) = try whatsAppTask("De un chat suelto", project: pamela, chat: "9@g.us")
        let unknownDraft = draft(unknown, "Hola")
        let (dismissed, dismissedEvents) = try whatsAppTask("Sin respuesta", project: pamela)
        let dismissedDraft = draft(dismissed, "Hola", at: Date().addingTimeInterval(-10))
        let dismissal = WorkEvent(task: dismissed, kind: .replyDismissed, by: Self.device)
        try await central.append(openEvents + foreignEvents + unknownEvents + dismissedEvents
                                 + [openDraft, foreignDraft, unknownDraft, dismissedDraft, dismissal])

        await #expect(throws: OfficeReplyError.notDone) { try await central.send(open, draft: openDraft.id, text: "Hola") }
        await #expect(throws: OfficeReplyError.notDone) { try await central.send(ULID(), draft: openDraft.id, text: "Hola") }
        await #expect(throws: OfficeReplyError.chatNotListened) { try await central.send(foreign, draft: foreignDraft.id, text: "Hola") }
        await #expect(throws: OfficeReplyError.chatNotListened) { try await central.send(unknown, draft: unknownDraft.id, text: "Hola") }
        await #expect(throws: OfficeReplyError.dismissed) { try await central.send(dismissed, draft: dismissedDraft.id, text: "Hola") }
        #expect(central.requests.isEmpty)

        // Una tarea de antes de chat_id: el chat sale del id del mensaje si el proyecto lo escucha.
        let (old, oldEvents) = try whatsAppTask("Antigua", project: pamela, chatID: false)
        let oldDraft = draft(old, "Listo")
        try await central.append(oldEvents + [oldDraft])
        let sent = try await central.send(old, draft: oldDraft.id, text: "Listo")
        #expect(sent.data["edited"] == .bool(false))
        #expect((central.requests.last?["body"] as? [String: String])?["chatId"] == "1@g.us")
    }
}

extension OfficeTests {

    private func signed(_ policy: WorkReplyTrust, _ signer: any WorkSigner, at date: Date) throws -> WorkEvent {
        try WorkTrustSigning.event(policy, signer: signer, by: Self.device, now: date)
    }

    private func autoRun(_ central: Central) async throws -> String {
        let output = try await central.transport.runWorkCommand(
            "python3 \"$HOME/\(OfficeFetchScript.installedRelativePath)\" auto")
        #expect(output.exitCode == 0, "\(output.stderr)")
        return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test("Con una política firmada por un dispositivo registrado, el central acusa recibo y envía solo, una vez",
          .enabled(if: OfficeTests.hasPython))
    func centralSendsAlone() async throws {
        let central = try Central(chats: ["1@g.us": pamela, "2@g.us": other])
        let signer = WorkSoftwareSigner.generate()
        let script = WorkReplyTrustKey.registerScript(signer: signer, device: "mac-test", deviceName: "Mac")
        let ready = try await central.transport.runWorkCommand("sh -s", input: Data(script.utf8))
        try WorkReplyTrustKey.check(ready, keyID: signer.keyID)
        let stranger = WorkSoftwareSigner.generate()
        let before = Date().addingTimeInterval(-2 * 3600)

        func source(_ chat: String, _ project: WorkTask.ProjectRef) -> WorkTask.Source {
            WorkTask.Source(kind: "whatsapp", ref: "false_\(chat)_3EB0ABC_57300@lid", chat: "Equipo", chatID: chat)
        }
        let trusted = try WorkReplyTrust.make(source: source("1@g.us", pamela), project: pamela.id, auto: true,
                                              ack: "Recibido, ya lo reviso.", device: "mac-test", keyID: signer.keyID, now: before)
        // Firmada por un dispositivo que no está registrado aquí: no vale.
        let foreign = try WorkReplyTrust.make(source: source("2@g.us", other), project: other.id, auto: true,
                                              ack: "Recibido", device: "otro", keyID: stranger.keyID, now: before)
        // Firmada bien, pero con otro texto en el cuerpo: no vale.
        let honest = try WorkReplyTrust.make(source: source("2@g.us", other), project: other.id, auto: false,
                                             ack: "Recibido", device: "mac-test", keyID: signer.keyID, now: before)
        let honestEvent = try signed(honest, signer, at: before)
        var tamperedData = honestEvent.data
        let forged = try WorkReplyTrust.make(source: source("2@g.us", other), project: other.id, auto: true,
                                             ack: "Recibido", device: "mac-test", keyID: signer.keyID, now: before)
        let forgedBody = String(decoding: try forged.payload(), as: UTF8.self)
            .replacingOccurrences(of: forged.id.string, with: honest.id.string)
        tamperedData["body"] = .string(Data(forgedBody.utf8).base64EncodedString())
        let tampered = WorkEvent(ts: before, task: honest.id, kind: .policySet, by: Self.device, data: tamperedData, sig: honestEvent.sig)

        let (open, openEvents) = try whatsAppTask("Cambiar el logo", project: pamela, doneMinutesAgo: nil)
        let (done, doneEvents) = try whatsAppTask("Subir la tarifa", project: pamela)
        let fresh = draft(done, "¡Listo, Lina! Ya subí la tarifa.")
        let (stale, staleEvents) = try whatsAppTask("Arreglar el menú", project: pamela)
        let old = draft(stale, "Listo", at: before.addingTimeInterval(-60))
        let (otherOpen, otherOpenEvents) = try whatsAppTask("Otra cosa", project: other, chat: "2@g.us", doneMinutesAgo: nil)
        let (otherDone, otherDoneEvents) = try whatsAppTask("Otra hecha", project: other, chat: "2@g.us")
        let otherDraft = draft(otherDone, "Hecho")
        let policies: [WorkEvent] = [try signed(trusted, signer, at: before), try signed(foreign, stranger, at: before), tampered]
        var all: [WorkEvent] = policies
        all += openEvents
        all += doneEvents
        all += staleEvents
        all += otherOpenEvents
        all += otherDoneEvents
        all += [fresh, old, otherDraft]
        try await central.append(all)

        #expect(try await autoRun(central) == "ARGOS_OFFICE_AUTO 1 1 1 0")
        let requests = central.requests.compactMap { $0["body"] as? [String: String] }
        #expect(requests.count == 2)
        #expect(requests.contains(["session": "default", "chatId": "1@g.us", "text": "Recibido, ya lo reviso.",
                                   "reply_to": "false_1@g.us_3EB0ABC_57300@lid"]))
        #expect(requests.contains(["session": "default", "chatId": "1@g.us", "text": "¡Listo, Lina! Ya subí la tarifa.",
                                   "reply_to": "false_1@g.us_3EB0ABC_57300@lid"]))

        let logged = try await central.events()
        let ack = try #require(logged.first { $0.kind == .replyAcked })
        #expect(ack.task == open && ack.data["policy"]?.stringValue == trusted.id.string)
        #expect(ack.by == WorkEvent.Actor(kind: "script", id: "argos-office-fetch"))
        let auto = try #require(logged.first { $0.kind == .replySent })
        #expect(auto.task == done && auto.data["auto"]?.stringValue == trusted.id.string && auto.data["draft"]?.stringValue == fresh.id.string)
        let tasks = WorkFold.tasks(from: logged)
        #expect(tasks.first { $0.id == open }?.ack?.text == "Recibido, ya lo reviso.")
        #expect(tasks.first { $0.id == done }?.reply?.automatic == true)
        #expect(tasks.first { $0.id == stale }?.reply?.status == .drafted)

        // Nada se repite; y lo enviado solo tampoco sale a mano.
        #expect(try await autoRun(central) == "ARGOS_OFFICE_AUTO 1 0 0 0")
        #expect(central.requests.count == 2)
        await #expect(throws: OfficeReplyError.alreadySent) { try await central.send(done, draft: fresh.id, text: "Otra vez") }

        // Si WAHA falla, se reintenta hasta 3 veces y luego se deja.
        let (later, laterEvents) = try whatsAppTask("Cambiar la foto", project: pamela, doneMinutesAgo: nil)
        try await central.append(laterEvents)
        try Data().write(to: central.home.appendingPathComponent("waha-fail"))
        for _ in 0..<3 { #expect(try await autoRun(central) == "ARGOS_OFFICE_AUTO 1 0 0 1") }
        #expect(try await autoRun(central) == "ARGOS_OFFICE_AUTO 1 0 0 0")
        try FileManager.default.removeItem(at: central.home.appendingPathComponent("waha-fail"))
        #expect(try await autoRun(central) == "ARGOS_OFFICE_AUTO 1 0 0 0")
        #expect(WorkFold.tasks(from: try await central.events()).first { $0.id == later }?.ack == nil)

        // Quitada la política, nada sale solo.
        try await central.append([WorkTrustSigning.removal(trusted, by: Self.device)])
        let (last, lastEvents) = try whatsAppTask("Cambiar el horario", project: pamela, doneMinutesAgo: nil)
        try await central.append(lastEvents)
        #expect(try await autoRun(central) == "ARGOS_OFFICE_AUTO 0 0 0 0")
        #expect(WorkFold.tasks(from: try await central.events()).first { $0.id == last }?.ack == nil)
        #expect(central.requests.count == 5)
    }
}

/// Antepone `prefix` (variables de entorno) a cada comando.
private struct PrefixedTransport: WorkTransport {
    let base: LocalWorkTransport
    let prefix: String

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        try await base.runWorkCommand("\(prefix) \(command)")
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        try await base.runWorkCommand("\(prefix) \(command)", input: input)
    }
}
