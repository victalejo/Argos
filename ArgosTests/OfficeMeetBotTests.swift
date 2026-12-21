//
//  OfficeMeetBotTests.swift
//  ArgosTests
//
//  El bot de reuniones de la oficina (Argos 3.0, fase 7b): el interruptor por proyecto en
//  `sources.json` y su copia para la oficina, la puerta `argos-vexa-gate` (con un `curl` que hace
//  de Vexa), el bot `argos-office-meetbot` (con un `ssh` que llama a esa puerta en otra carpeta,
//  como si fuera el otro servidor) y el lector de reuniones con las que van a empezar y las
//  transcripciones del bot. Nada sale del Mac.
//

import Foundation
import Testing
@testable import Argos

@Suite("Oficina: bot de reuniones", .serialized)
struct OfficeMeetBotTests {

    let pamela = WorkTask.ProjectRef(id: UUID(uuidString: "B79DF7D0-DF6C-41B6-8C74-B06ED45CA2F0")!,
                                     node: "dev-pro", name: "pamela")
    let other = WorkTask.ProjectRef(id: UUID(uuidString: "0C8E2A4B-1111-4222-8333-944455556666")!,
                                    node: "vic", name: "otro")

    // MARK: - El interruptor

    @Test("El interruptor del bot se guarda con las reglas de reuniones y solo cuenta si las hay")
    func botSwitch() throws {
        var sources = OfficeSources(json: """
        {"v": 1, "projects": {
          "\(pamela.id.uuidString)": {"name": "pamela", "node": "dev-pro", "about": "",
            "meet": {"titles": ["Seguimiento"], "bot": true, "keep": 1}},
          "\(other.id.uuidString)": {"name": "otro", "node": "vic", "about": "",
            "meet": {"titles": ["Kickoff"], "bot": "si"}}}}
        """)
        #expect(sources.projects[pamela.id]?.meet == OfficeSources.Meet(titles: ["Seguimiento"], bot: true))
        #expect(sources.projects[other.id]?.meet.bot == false, "solo vale true")

        func meetObject(_ sources: OfficeSources, _ id: UUID) throws -> [String: Any] {
            let object = try #require(try JSONSerialization.jsonObject(with: Data(try sources.encoded().utf8)) as? [String: Any])
            let projects = try #require(object["projects"] as? [String: Any])
            return try #require((projects[id.uuidString] as? [String: Any])?["meet"] as? [String: Any])
        }
        var meet = try meetObject(sources, pamela.id)
        #expect(meet["bot"] as? Bool == true)
        #expect(meet["keep"] as? Int == 1)
        sources.setMeet(OfficeSources.Meet(titles: ["Seguimiento"]), for: pamela)
        meet = try meetObject(sources, pamela.id)
        #expect(meet["bot"] == nil, "apagado no se escribe")
        #expect(meet["keep"] as? Int == 1)
    }

    @MainActor
    @Test("La hoja de fuentes enciende el bot solo con reglas de reuniones")
    func botSwitchModel() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let transport = LocalWorkTransport(home: home)
        let model = OfficeSourcesModel(project: pamela, transport: transport)
        await model.load()
        model.meetBot = true
        #expect(model.meet.bot == false)
        #expect(!model.hasChanges, "sin reglas no hay reuniones a las que entrar")
        model.titlesText = "Seguimiento Pamela"
        #expect(model.meet == OfficeSources.Meet(titles: ["Seguimiento Pamela"], bot: true))
        #expect(await model.save())

        let reread = OfficeSourcesModel(project: pamela, transport: transport)
        await reread.load()
        #expect(reread.meetBot)
        reread.meetBot = false
        #expect(reread.hasChanges)
    }

    @Test("La copia de la oficina conserva el interruptor del bot", .enabled(if: OfficeTests.hasPython))
    func exportsBot() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let script = home.appendingPathComponent(OfficeFetchScript.installedRelativePath)
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try OfficeFetchScript.source.write(to: script, atomically: true, encoding: .utf8)
        let file = home.appendingPathComponent(OfficeSources.relativePath)
        try """
        {"v": 1, "projects": {
          "\(pamela.id.uuidString)": {"name": "pamela", "node": "dev-pro", "about": "", "meet": {"titles": ["Seguimiento"], "bot": true}},
          "\(other.id.uuidString)": {"name": "otro", "node": "vic", "about": "", "meet": {"titles": ["Kickoff"], "bot": 1}}}}
        """.write(to: file, atomically: true, encoding: .utf8)
        let inbox = home.appendingPathComponent("shared/inbox")
        let run = "ARGOS_OFFICE_INBOX=\(ShellQuoting.singleQuoted(inbox.path)) /usr/bin/python3 -I \(ShellQuoting.singleQuoted(script.path))"
        let exported = try LocalShell.run("\(run) export-mail", home: home)
        #expect(exported.exitCode == 0, "\(exported.stderr)")
        let object = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: home.appendingPathComponent("shared/mail-sources.json"))) as? [String: Any])
        let projects = try #require(object["projects"] as? [String: [String: Any]])
        #expect((projects[pamela.id.uuidString]?["meet"] as? [String: Any])?["bot"] as? Bool == true)
        #expect((projects[other.id.uuidString]?["meet"] as? [String: Any])?["bot"] as? Bool == false)
    }

    @Test("Un fallo del bot se ve en la Recepción de reuniones; si va bien, manda lo del lector")
    func status() {
        let now = Date()
        func reading(_ passes: [String: OfficeStatusReading.Pass]) -> OfficeStatusReading {
            OfficeStatusReading(version: "argos-office-fetch 9", isPaused: false, pausedAt: nil, hasStatusFolder: true,
                                whatsapp: nil, passes: passes)
        }
        let meet = OfficeStatusReading.Pass(at: now.addingTimeInterval(-300), state: "ok", message: "sin reuniones nuevas")
        let broken = OfficeStatusReading.Pass(at: now.addingTimeInterval(-60), state: "error", message: "no llega a Vexa (000)")
        let fine = OfficeStatusReading.Pass(at: now.addingTimeInterval(-60), state: "idle", message: "listo")
        let failing = OfficeOverview.evaluate(reading(["meet": meet, "meetbot": broken]), now: now).0
            .first { $0.post == .receptionMeet }
        #expect(failing?.health == .error)
        #expect(failing?.detail == "no llega a Vexa (000)")
        let quiet = OfficeOverview.evaluate(reading(["meet": meet, "meetbot": fine]), now: now).0
            .first { $0.post == .receptionMeet }
        #expect(quiet?.health == .ok)
        #expect(quiet?.detail == "sin reuniones nuevas")
        #expect(quiet?.lastPass == now.addingTimeInterval(-60))
    }

    // MARK: - La puerta

    @Test("La puerta solo deja pedir lo suyo y la clave de Vexa no sale de su servidor", .enabled(if: OfficeTests.hasJQ))
    func gate() throws {
        let vexa = try VexaServer()
        for command in ["", "rm -rf /", "join", "join ABC-defg-hij", "join abc-defg-hij; id", "join abc-defg-hij extra",
                        "meeting 0", "meeting 12a", "leave ../x", "health now", "speak abc-defg-hij", "join $(id)"] {
            let refused = try vexa.gate(command)
            #expect(refused.exitCode == 64, "\(command)")
            #expect(refused.stderr.contains("ARGOS_VEXA_REFUSED"), "\(command)")
        }
        #expect(vexa.calls.isEmpty)

        // Mandar el bot: el nombre y el idioma los pone el servidor, y no graba.
        try vexa.respond("join", code: 201, ["id": 42, "status": "requested", "native_meeting_id": "abc-defg-hij",
                                             "data": ["bot_token": "no debe salir"]])
        let join = try vexa.gate("join abc-defg-hij")
        #expect(join.exitCode == 0, "\(join.stderr)")
        let joinLines = join.stdout.split(separator: "\n").map(String.init)
        #expect(joinLines.first == "ARGOS_VEXA 201")
        let joined = try #require(try JSONSerialization.jsonObject(with: Data(joinLines[1].utf8)) as? [String: Any])
        #expect(joined["id"] as? Int == 42)
        #expect(joined["status"] as? String == "requested")
        #expect(!join.stdout.contains("bot_token"))
        let request = try #require(try JSONSerialization.jsonObject(with: Data(vexa.text("curl-data.json").utf8)) as? [String: Any])
        #expect(request["platform"] as? String == "google_meet")
        #expect(request["native_meeting_id"] as? String == "abc-defg-hij")
        #expect(request["bot_name"] as? String == "Argos de prueba")
        #expect(request["language"] as? String == "es")
        #expect(request["recording_enabled"] as? Bool == false)
        // La clave va en una cabecera leída de un archivo: ni en los argumentos de curl ni en la salida.
        #expect(vexa.text("curl-headers.txt").contains("X-API-Key: sk-secreto-123"))
        #expect(!vexa.text("curl-args.txt").contains("sk-secreto"))
        #expect(!join.stdout.contains("sk-secreto") && !join.stderr.contains("sk-secreto"))

        // Una reunión: estado, por qué acabó y lo dicho, sin palabras sueltas ni segmentos a medias.
        try vexa.respond("meeting", code: 200, [
            "id": 42, "status": "completed", "completion_reason": "left_alone", "data": ["bot_token": "no"],
            "segments": [
                ["speaker": "Lina", "text": "Hola", "start": 1.5, "absolute_start_time": "2026-12-21T15:00:01.500Z",
                 "completed": true, "words": [["word": "Hola"]]],
                ["speaker": "Victor", "text": "a medias", "completed": false],
                ["speaker": NSNull(), "text": "Sin nombre"],
                ["speaker": "Raro", "text": 3],
            ],
        ])
        let meeting = try vexa.gate("meeting 42")
        #expect(meeting.exitCode == 0, "\(meeting.stderr)")
        let meetingLines = meeting.stdout.split(separator: "\n").map(String.init)
        #expect(meetingLines.first == "ARGOS_VEXA 200")
        let seen = try #require(try JSONSerialization.jsonObject(with: Data(meetingLines[1].utf8)) as? [String: Any])
        #expect(seen["status"] as? String == "completed")
        #expect(seen["reason"] as? String == "left_alone")
        #expect(seen["data"] == nil)
        let segments = try #require(seen["segments"] as? [[String: Any]])
        #expect(segments.count == 2)
        #expect(segments[0]["speaker"] as? String == "Lina")
        #expect(segments[0]["at"] as? String == "2026-12-21T15:00:01.500Z")
        #expect(segments[0]["text"] as? String == "Hola")
        #expect(segments[0]["words"] == nil)
        #expect(segments[1]["speaker"] as? String == "")

        try vexa.respond("leave", code: 200, ["status": "stopping"])
        #expect(try vexa.gate("leave abc-defg-hij").stdout.hasPrefix("ARGOS_VEXA 200\n"))
        #expect(vexa.calls == ["POST /bots", "GET /transcripts/by-id/42", "DELETE /bots/google_meet/abc-defg-hij"])

        // Vexa que no responde, y sin clave no se llama.
        let down = try vexa.gate("health")
        #expect(down.exitCode == 1)
        #expect(down.stdout.hasPrefix("ARGOS_VEXA 000"))
        try FileManager.default.removeItem(at: vexa.conf.appendingPathComponent("api-key"))
        #expect(try vexa.gate("health").exitCode == 78)
        #expect(vexa.calls.count == 4)
        #expect(OfficeMeetBotGate.authorizedKeysLine(publicKey: "ssh-ed25519 AAAA argos-office@vic\n")
                == "restrict,command=\"sh $HOME/.config/argos/vexa/argos-vexa-gate\" ssh-ed25519 AAAA argos-office@vic")
    }

    // MARK: - El bot

    private func upcoming(_ name: String, meet: String, start: TimeInterval, minutes: Double = 30,
                          title: String) -> [String: Any] {
        ["name": name, "key": "mt:\(name)", "meet": meet, "title": title, "start": Int(start), "end": Int(start + minutes * 60),
         "project": pamela.id.uuidString, "account": "owner@example.com", "organizer": "lina@clinica.com",
         "attendees": ["lina@clinica.com"]]
    }

    @Test("El bot entra a la reunión que empieza, una a la vez, y al terminar deja su transcripción",
          .enabled(if: OfficeTests.hasJQ))
    func meetbot() throws {
        let office = try OfficeTests.Office()
        let vexa = try VexaServer()
        let crontab = try OfficeTests.fakeCrontab(in: office.home)
        for _ in 0..<2 {
            let installed = try LocalShell.run("ARGOS_OFFICE_CRONTAB=\(ShellQuoting.singleQuoted(crontab.path)) \(OfficeMeetBotScript.installCommand)",
                                               home: office.home)
            #expect(installed.exitCode == 0, "\(installed.stderr)")
        }
        let table = try String(contentsOf: office.home.appendingPathComponent("crontab"), encoding: .utf8)
        #expect(table.components(separatedBy: "# argos-office-bot").count == 2)
        #expect(table.contains("* * * * * sh \"$HOME/\(OfficeMeetBotScript.installedRelativePath)\" > /dev/null 2>&1 # argos-office-bot"))
        let attributes = try FileManager.default.attributesOfItem(
            atPath: office.home.appendingPathComponent(OfficeMeetBotScript.installedRelativePath).path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)

        // Sin servidor del bot no hace nada.
        #expect(try office.meetbot().exitCode == 0)
        #expect(office.meetbotStatus == nil)

        // El «ssh» llama a la puerta en la carpeta del otro servidor.
        let ssh = office.home.appendingPathComponent("fake-ssh")
        try """
        #!/bin/sh
        printf '%s\\n' "$@" > "$HOME/ssh-args.txt"
        while [ $# -gt 0 ]; do case $1 in -i|-o) shift 2 ;; *) break ;; esac; done
        shift
        export SSH_ORIGINAL_COMMAND="$*"
        export HOME=\(ShellQuoting.singleQuoted(vexa.home.path))
        exec sh \(ShellQuoting.singleQuoted(vexa.gatePath))

        """.write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        try office.setting("OFFICE_MEETBOT_HOST=vexa@servidor")
        try office.setting("OFFICE_MEETBOT_SSH=\(ShellQuoting.singleQuoted(ssh.path))")
        try vexa.respond("health", code: 200, ["status": "ok"])
        let check = try office.meetbot("check")
        #expect(check.exitCode == 0, "\(check.stderr)")
        #expect(check.stdout.contains("Vexa responde"))
        let sshArgs = office.text("ssh-args.txt")
        for option in ["BatchMode=yes", "StrictHostKeyChecking=yes", "IdentitiesOnly=yes", "vexa@servidor"] {
            #expect(sshArgs.contains(option), "\(option)")
        }

        let now = floor(Date().timeIntervalSince1970)
        let state = office.home.appendingPathComponent("\(OfficeReception.directory)/state")
        let bot = state.appendingPathComponent("meetbot")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try "mt:evtSeen001\n".write(to: state.appendingPathComponent("meet-seen"), atomically: true, encoding: .utf8)
        var list = [
            upcoming("evtLater01", meet: "bbb-bbbb-bbb", start: now + 20 * 60, title: "Más tarde"),
            upcoming("evtNow0001", meet: "abc-defg-hij", start: now - 120, title: "Seguimiento Pamela"),
            upcoming("evtSeen001", meet: "ccc-cccc-ccc", start: now - 60, title: "Ya leída"),
            upcoming("evtBad0001", meet: "https://meet.google.com/abc-defg-hij", start: now - 60, title: "Mal"),
            upcoming("../evil", meet: "abc-defg-hij", start: now - 60, title: "Mal"),
            upcoming("evtGone001", meet: "fff-ffff-fff", start: now - 3600, minutes: 50, title: "Terminó"),
        ]
        func writeUpcoming() throws {
            try JSONSerialization.data(withJSONObject: list).write(to: state.appendingPathComponent("meet-upcoming.json"))
        }
        try writeUpcoming()
        func sent(_ name: String, in folder: String = "sent") -> [String: Any]? {
            let url = bot.appendingPathComponent("\(folder)/\(name).json")
            return (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }

        // Entra a la que empieza: solo esa.
        try vexa.respond("join", code: 201, ["id": 7, "status": "requested"])
        try vexa.respond("meeting", code: 200, ["id": 7, "status": "active", "segments": []])
        vexa.resetCalls()
        #expect(try office.meetbot().exitCode == 0)
        #expect(vexa.calls == ["POST /bots"])
        #expect(vexa.text("curl-data.json").contains("\"abc-defg-hij\""))
        #expect(sent("evtNow0001")?["meeting_id"] as? Int == 7)
        #expect(office.meetbotStatus?["state"] as? String == "ok")
        #expect(office.meetbotStatus?["message"] as? String == "bot en «Seguimiento Pamela»")

        // Una a la vez: sigue la suya aunque empiece otra.
        list.append(upcoming("evtOther01", meet: "ddd-dddd-ddd", start: now - 60, title: "Otra"))
        try writeUpcoming()
        vexa.resetCalls()
        #expect(try office.meetbot().exitCode == 0)
        #expect(vexa.calls == ["GET /transcripts/by-id/7"])

        // Al terminar deja la transcripción para el lector y entra a la otra.
        try vexa.respond("meeting", code: 200, ["id": 7, "status": "completed", "completion_reason": "left_alone",
                                                "segments": [["speaker": "Lina", "text": "Enviar el menú",
                                                              "absolute_start_time": "2026-12-21T15:00:00Z"]]])
        try vexa.respond("join", code: 201, ["id": 8, "status": "requested"])
        vexa.resetCalls()
        #expect(try office.meetbot().exitCode == 0)
        #expect(vexa.calls == ["GET /transcripts/by-id/7", "POST /bots"])
        #expect(sent("evtNow0001") == nil)
        let done = try #require(sent("evtNow0001", in: "done"))
        #expect((done["meta"] as? [String: Any])?["key"] as? String == "mt:evtNow0001")
        #expect((done["meta"] as? [String: Any])?["project"] as? String == pamela.id.uuidString)
        #expect(((done["segments"] as? [[String: Any]])?.first)?["text"] as? String == "Enviar el menú")
        #expect(sent("evtOther01")?["meeting_id"] as? Int == 8)

        // Si no lo dejan entrar, queda como fallida (y su lectura vuelve a las notas de Gemini).
        try vexa.respond("meeting", code: 200, ["id": 8, "status": "failed", "completion_reason": "awaiting_admission_timeout"])
        #expect(try office.meetbot().exitCode == 0)
        #expect(sent("evtOther01") == nil)
        #expect(sent("evtOther01", in: "failed")?["reason"] as? String == "awaiting_admission_timeout")

        // Pasada la hora y el margen, se le pide salir una sola vez; sin transcripción, fallida.
        try JSONSerialization.data(withJSONObject: ["name": "evtLong0001", "key": "mt:evtLong0001", "meet": "eee-eeee-eee",
                                                    "title": "Larga", "start": Int(now - 3 * 3600), "end": Int(now - 3600),
                                                    "meeting_id": 9])
            .write(to: bot.appendingPathComponent("sent/evtLong0001.json"))
        try vexa.respond("meeting", code: 200, ["id": 9, "status": "active"])
        try vexa.respond("leave", code: 200, ["status": "stopping"])
        vexa.resetCalls()
        #expect(try office.meetbot().exitCode == 0)
        #expect(vexa.calls == ["GET /transcripts/by-id/9", "DELETE /bots/google_meet/eee-eeee-eee"])
        #expect(sent("evtLong0001")?["left"] as? Bool == true)
        vexa.resetCalls()
        #expect(try office.meetbot().exitCode == 0)
        #expect(vexa.calls == ["GET /transcripts/by-id/9"])
        try vexa.respond("meeting", code: 200, ["id": 9, "status": "completed", "segments": []])
        #expect(try office.meetbot().exitCode == 0)
        #expect(sent("evtLong0001", in: "failed")?["reason"] as? String == "sin transcripcion")

        // Si Vexa no lo acepta, a la tercera se da por fallida y se dice.
        list.append(upcoming("evtRetry01", meet: "ggg-gggg-ggg", start: now - 60, title: "Reintento"))
        try writeUpcoming()
        try vexa.respond("join", code: 500, ["detail": "boom"])
        for _ in 0..<3 { #expect(try office.meetbot().exitCode == 0) }
        #expect(office.meetbotStatus?["state"] as? String == "error")
        #expect((office.meetbotStatus?["message"] as? String)?.contains("no se pudo mandar el bot a «Reintento» (500)") == true)
        #expect(sent("evtRetry01", in: "failed") != nil)

        // En pausa no entra a ninguna nueva.
        list.append(upcoming("evtPause01", meet: "hhh-hhhh-hhh", start: now - 60, title: "En pausa"))
        try writeUpcoming()
        try Data().write(to: office.home.appendingPathComponent("paused"))
        vexa.resetCalls()
        #expect(try office.meetbot().exitCode == 0)
        #expect(vexa.calls.isEmpty)
        #expect(office.meetbotStatus?["state"] as? String == "paused")
    }

    // MARK: - El lector con el bot

    private let calendar = "mcp__claude_ai_Google_Calendar"
    private let drive = "mcp__claude_ai_Google_Drive"
    private let notes = "1AbCdEfGhIjKlMnOpQrStUvWxYz012345"

    private func event(_ id: String, title: String, start: Date, minutes: Double = 30, meet: String = "https://meet.google.com/aaa-bbbb-ccc",
                       attendees: [String] = ["owner@example.com"], notes: [String] = []) -> [String: Any] {
        let format = ISO8601DateFormatter()
        format.timeZone = TimeZone(identifier: "America/Bogota")
        return ["calendar": calendar, "event_id": id, "title": title, "start": format.string(from: start),
                "end": format.string(from: start.addingTimeInterval(minutes * 60)), "meet": meet,
                "organizer": "lina@clinica.com", "attendees": attendees, "notes": notes]
    }

    @Test("Con el bot, la lista deja las reuniones que van a empezar y la transcripción da los pasos sin conectores",
          .enabled(if: OfficeTests.hasJQ))
    func meetWithBot() throws {
        let office = try OfficeTests.Office()
        let sources: [String: Any] = ["v": 1, "projects": [
            pamela.id.uuidString: ["name": "pamela", "node": "dev-pro", "about": "Clínica dental",
                                   "meet": ["attendees": [], "titles": ["Seguimiento Pamela"], "bot": true]],
            other.id.uuidString: ["name": "otro", "node": "vic", "about": "",
                                  "meet": ["attendees": ["@cliente.co"], "titles": ["Seguimiento"]]],
        ]]
        try JSONSerialization.data(withJSONObject: sources).write(to: office.home.appendingPathComponent("mail-sources.json"))
        try JSONSerialization.data(withJSONObject: ["claudeAiMcpEverConnected": ["claude.ai Google Calendar", "claude.ai Google Drive"]])
            .write(to: office.home.appendingPathComponent(".claude.json"))
        try office.setting("OFFICE_MEET_ACCOUNTS='\(calendar)=owner@example.com \(drive)=owner@example.com'")
        try office.setting("OFFICE_MEETBOT_HOST=vexa@servidor")

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let state = office.home.appendingPathComponent("\(OfficeReception.directory)/state")
        let bot = state.appendingPathComponent("meetbot")
        for folder in ["sent", "done", "failed"] {
            try FileManager.default.createDirectory(at: bot.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        // Una reunión que sigue con el bot, una transcripción por leer, y dos que no valen.
        try JSONSerialization.data(withJSONObject: ["name": "evtDone001", "meeting_id": 3])
            .write(to: bot.appendingPathComponent("sent/evtDone001.json"))
        let meta: [String: Any] = ["name": "evtBot0001", "key": "mt:evtBot0001", "meet": "abc-defg-hij", "title": "Seguimiento Pamela",
                                   "start": Int(now.timeIntervalSince1970 - 5400), "end": Int(now.timeIntervalSince1970 - 3600),
                                   "project": pamela.id.uuidString, "account": "owner@example.com", "organizer": "lina@clinica.com",
                                   "attendees": ["lina@clinica.com", "owner@example.com"], "meeting_id": 5]
        try JSONSerialization.data(withJSONObject: [
            "meta": meta, "reason": "left_alone",
            "segments": [["speaker": "Lina Pérez", "at": "2026-12-21T15:00:00Z", "text": "Victor, ¿me mandas el menú en inglés?"],
                         ["speaker": "Victor", "at": NSNull(), "text": "Sí, lo envío el viernes"]],
        ]).write(to: bot.appendingPathComponent("done/evtBot0001.json"))
        try "{".write(to: bot.appendingPathComponent("done/evtBroken1.json"), atomically: true, encoding: .utf8)
        var gone = meta
        gone["key"] = "mt:evtGone001"
        gone["project"] = UUID().uuidString
        try JSONSerialization.data(withJSONObject: ["meta": gone, "segments": []]).write(to: bot.appendingPathComponent("done/evtGone001.json"))

        try office.answer(step: "meet-transcript", structured: ["note": "prueba", "meetings": [
            ["id": "mt:evtBot0001", "read": true, "summary": "Se habló del menú", "details": "",
             "steps": [["text": "Enviar el menú en inglés el viernes", "owner": "Victor", "owner_email": "owner@example.com"]]],
        ]])
        try office.answer(step: "meet-list", structured: ["note": "prueba", "events": [
            event("evtUp00001", title: "Seguimiento Pamela", start: now.addingTimeInterval(10 * 60)),
            event("evtUp00002", title: "Seguimiento semanal", start: now.addingTimeInterval(10 * 60), attendees: ["j@cliente.co"]),
            event("evtDone001", title: "Seguimiento Pamela", start: now.addingTimeInterval(-7200), notes: [notes]),
            event("evtDone002", title: "Seguimiento Pamela", start: now.addingTimeInterval(-9000), notes: [notes]),
        ]])
        try office.answer(step: "meet-read", structured: ["note": "prueba", "meetings": [
            ["id": "mt:evtDone002", "read": true, "summary": "Notas", "details": "", "steps": []],
        ]])
        let run = try office.meet()
        #expect(run.exitCode == 0, "\(run.stderr)")

        // La transcripción: sin herramientas ni conectores, desde una carpeta vacía.
        let transcript = office.args(step: "meet-transcript")
        #expect(transcript.firstIndex(of: "--tools").map { transcript[$0 + 1] } == "")
        #expect(transcript.contains("--strict-mcp-config"))
        #expect(!transcript.contains("--allowedTools"))
        let cwd = office.text("claude-cwd-meet-transcript.txt").split(separator: "\n").map(String.init)
        #expect(cwd.count == 1 && cwd.first?.hasSuffix("/cwd") == true, "\(cwd)")
        let prompt = office.text("claude-prompt-meet-transcript.txt")
        #expect(prompt.contains("[10:00] Lina Pérez: Victor, ¿me mandas el menú en inglés?"))
        #expect(prompt.contains("[--:--] Victor: Sí, lo envío el viernes"))
        #expect(prompt.contains("mt:evtBot0001") && !prompt.contains("evtGone001"))
        let left = try FileManager.default.contentsOfDirectory(atPath: bot.appendingPathComponent("done").path)
        #expect(left.isEmpty, "lo leído y lo que no vale se quita: \(left)")
        let seen = office.text("\(OfficeReception.directory)/state/meet-seen")
        #expect(seen.contains("mt:evtBot0001") && seen.contains("mt:evtDone002"))

        // La lista pide también las que van a empezar y deja solo las de un proyecto con el bot.
        #expect(office.text("claude-prompt-meet-list.txt").contains("\"proximas\""))
        let upcoming = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: state.appendingPathComponent("meet-upcoming.json"))) as? [[String: Any]])
        #expect(upcoming.compactMap { $0["name"] as? String } == ["evtUp00001"])
        #expect(upcoming.first?["meet"] as? String == "aaa-bbbb-ccc")
        #expect(upcoming.first?["key"] as? String == "mt:evtUp00001")
        #expect(upcoming.first?["project"] as? String == pamela.id.uuidString)
        // Las notas de la que sigue con el bot no se leen.
        let read = office.text("claude-prompt-meet-read.txt")
        #expect(read.contains("evtDone002") && !read.contains("evtDone001"))

        // Dos lotes: el de la transcripción y el de las notas.
        let batches = try FileManager.default.contentsOfDirectory(atPath: office.mailbox.path).filter { $0.hasPrefix("mt-") }.sorted()
        #expect(batches.count == 2)
        let messages = try batches.flatMap { name -> [[String: Any]] in
            let batch = try #require(try JSONSerialization.jsonObject(
                with: Data(contentsOf: office.mailbox.appendingPathComponent(name))) as? [String: Any])
            return batch["messages"] as? [[String: Any]] ?? []
        }
        let fromBot = messages.filter { ($0["id"] as? String)?.hasPrefix("mt:evtBot0001") == true }
        #expect(fromBot.compactMap { $0["id"] as? String } == ["mt:evtBot0001:notas", "mt:evtBot0001:paso-1"])
        #expect(fromBot.allSatisfy { $0["chat_id"] as? String == "mt:abc-defg-hij" && $0["project"] as? String == pamela.id.uuidString })
        #expect(fromBot.last?["from_me"] as? Bool == true)
        #expect(fromBot.last?["text"] as? String == "Enviar el menú en inglés el viernes")
        let status = try #require(office.meetStatus?["message"] as? String)
        #expect(status.contains("; 1 del bot, 2 mensajes (mt-"), "\(status)")

        // Una transcripción que no se puede leer se reintenta; a la tercera vuelve a las notas.
        try JSONSerialization.data(withJSONObject: ["meta": meta.merging(["key": "mt:evtBot0002"]) { $1 }, "segments": []])
            .write(to: bot.appendingPathComponent("done/evtBot0002.json"))
        try office.answer(step: "meet-transcript", raw: "no es json")
        try office.setting("OFFICE_MEET_EVERY_MINUTES=0")
        for pass in 1...3 {
            #expect(try office.meet().exitCode == 0)
            let waiting = FileManager.default.fileExists(atPath: bot.appendingPathComponent("done/evtBot0002.json").path)
            #expect(waiting == (pass < 3), "pasada \(pass)")
        }
        #expect(FileManager.default.fileExists(atPath: bot.appendingPathComponent("failed/evtBot0002.json").path))
        #expect((office.meetStatus?["message"] as? String)?.contains("las transcripciones del bot fallaron") == true)

        // Sin el bot ya no se piden las próximas ni queda la lista para él.
        try office.setting("OFFICE_MEETBOT_HOST=")
        #expect(try office.meet().exitCode == 0)
        #expect(!office.text("claude-prompt-meet-list.txt").contains("proximas"))
        #expect(!FileManager.default.fileExists(atPath: state.appendingPathComponent("meet-upcoming.json").path))
    }
}

/// El servidor de Vexa simulado: la puerta instalada en su propia carpeta y un `curl` que
/// responde por lo que se pide (`vexa/<join|meeting|leave|health>.json` y `.code`) y apunta cada
/// llamada, sus argumentos, sus cabeceras y lo que envía.
final class VexaServer {
    let home: URL

    init() throws {
        home = try LocalShell.makeTemporaryDirectory()
        let installed = try LocalShell.run(OfficeMeetBotGate.installCommand, home: home)
        #expect(installed.exitCode == 0, "\(installed.stderr)")
        #expect(installed.stdout.contains("ARGOS_VEXA_GATE_INSTALLED"))
        #expect(try LocalShell.run(OfficeMeetBotGate.installCommand, home: home).exitCode == 0)
        let curl = home.appendingPathComponent("fake-curl")
        try """
        #!/bin/sh
        printf '%s\\n' "$@" >> "$HOME/curl-args.txt"
        out=; method=GET; url=
        while [ $# -gt 0 ]; do
          case $1 in
            -o) out=$2; shift ;;
            -w|-m) shift ;;
            -H) case $2 in @*) cat "${2#@}" >> "$HOME/curl-headers.txt" ;; *) printf '%s\\n' "$2" >> "$HOME/curl-headers.txt" ;; esac; shift ;;
            -X) method=$2; shift ;;
            --data-binary) cat "${2#@}" > "$HOME/curl-data.json"; shift ;;
            -*) ;;
            *) url=$1 ;;
          esac
          shift
        done
        case "$method $url" in
          "POST "*/bots) k=join ;;
          "GET "*/transcripts/by-id/*) k=meeting ;;
          "DELETE "*/bots/google_meet/*) k=leave ;;
          *) k=health ;;
        esac
        printf '%s %s\\n' "$method" "${url#http://127.0.0.1:18056}" >> "$HOME/curl-calls.txt"
        cat "$HOME/vexa/$k.json" > "$out" 2>/dev/null || : > "$out"
        cat "$HOME/vexa/$k.code" 2>/dev/null || { printf 000; exit 7; }

        """.write(to: curl, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("vexa"), withIntermediateDirectories: true)
        try "VEXA_CURL=\(ShellQuoting.singleQuoted(curl.path))\nVEXA_BOT_NAME='Argos de prueba'\n"
            .write(to: conf.appendingPathComponent("gate.env"), atomically: true, encoding: .utf8)
        try "sk-secreto-123\n".write(to: conf.appendingPathComponent("api-key"), atomically: true, encoding: .utf8)
    }

    deinit { LocalShell.remove(home) }

    var conf: URL { home.appendingPathComponent(".config/argos/vexa") }
    var gatePath: String { home.appendingPathComponent(OfficeMeetBotGate.installedRelativePath).path }

    func respond(_ kind: String, code: Int, _ body: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: body).write(to: home.appendingPathComponent("vexa/\(kind).json"))
        try "\(code)".write(to: home.appendingPathComponent("vexa/\(kind).code"), atomically: true, encoding: .utf8)
    }

    func gate(_ command: String) throws -> LocalShell.Result {
        try LocalShell.run("SSH_ORIGINAL_COMMAND=\(ShellQuoting.singleQuoted(command)) sh \(ShellQuoting.singleQuoted(gatePath))",
                           home: home)
    }

    var calls: [String] { text("curl-calls.txt").split(separator: "\n").map(String.init) }

    func resetCalls() { try? FileManager.default.removeItem(at: home.appendingPathComponent("curl-calls.txt")) }

    func text(_ name: String) -> String {
        (try? String(contentsOf: home.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }
}

extension OfficeTests.Office {

    @discardableResult
    func meetbot(_ arguments: String = "") throws -> LocalShell.Result {
        try LocalShell.run("sh \"$HOME/\(OfficeMeetBotScript.installedRelativePath)\" \(arguments)", home: home)
    }

    var meetbotStatus: [String: Any]? {
        let url = home.appendingPathComponent("\(OfficeReception.directory)/state/meetbot-status.json")
        return (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}
