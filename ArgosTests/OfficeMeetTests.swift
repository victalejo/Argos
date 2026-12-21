//
//  OfficeMeetTests.swift
//  ArgosTests
//
//  Reuniones de Google Meet en la oficina (Argos 3.0, fase 7a): las reglas de cada proyecto
//  (asistentes y palabras del título) en `sources.json` y su copia para la oficina, el lector
//  `argos-office-meet` con un `claude` simulado que responde distinto a cada paso (cuentas, lista
//  y notas), y la ronda de la Recepción con un lote de reuniones. Nada sale del Mac.
//

import Foundation
import Testing
@testable import Argos

@Suite("Oficina: reuniones de Google Meet", .serialized)
struct OfficeMeetTests {

    let pamela = WorkTask.ProjectRef(id: UUID(uuidString: "B79DF7D0-DF6C-41B6-8C74-B06ED45CA2F0")!,
                                     node: "dev-pro", name: "pamela")
    let other = WorkTask.ProjectRef(id: UUID(uuidString: "0C8E2A4B-1111-4222-8333-944455556666")!,
                                    node: "vic", name: "otro")

    // MARK: - Reglas y fuentes

    @Test("Las reuniones de un proyecto solo guardan asistentes, dominios y palabras limpias")
    func meetRules() throws {
        let attendees = OfficeMeetRules.attendees("Lina <Lina@Clinica.com>, cliente.co\nmal@ lina@clinica.com")
        #expect(attendees.valid == ["lina@clinica.com", "@cliente.co"])
        #expect(attendees.invalid == ["Lina", "mal@"])
        #expect(OfficeMeetRules.attendees((1...60).map { "p\($0)@c.com" }.joined(separator: ",")).valid.count
                == OfficeMeetRules.attendeesLimit)
        let titles = OfficeMeetRules.titles("Seguimiento Pamela, Mal\"a\nSprint")
        #expect(titles.valid == ["Seguimiento Pamela", "Sprint"])
        #expect(titles.invalid == ["Mal\"a"])
        #expect(OfficeMeetRules.titles((1...30).map { "t\($0)" }.joined(separator: ",")).valid.count == OfficeMeetRules.titlesLimit)

        // Lo leído pasa por las mismas reglas y se conserva lo desconocido de las reuniones.
        var sources = OfficeSources(json: """
        {"v": 1, "projects": {"\(other.id.uuidString)": {"name": "otro", "node": "vic", "about": "",
          "meet": {"attendees": ["A@B.com", "malo", 3], "titles": ["Kickoff", "Mal\\"a"], "keep": 1}}}}
        """)
        #expect(sources.projects[other.id]?.meet == OfficeSources.Meet(attendees: ["a@b.com"], titles: ["Kickoff"]))
        // Solo con reuniones el proyecto existe; sin nada, desaparece.
        sources.set(project: pamela, about: "", chats: [], meet: OfficeSources.Meet(titles: ["Seguimiento"]))
        #expect(sources.projects[pamela.id]?.meet.titles == ["Seguimiento"])
        sources.setMeet(OfficeSources.Meet(attendees: ["@cliente.co"], titles: ["Kickoff"]), for: other)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(try sources.encoded().utf8)) as? [String: Any])
        let projects = try #require(object["projects"] as? [String: Any])
        let meet = try #require((projects[other.id.uuidString] as? [String: Any])?["meet"] as? [String: Any])
        #expect(meet["keep"] as? Int == 1)
        #expect(meet["attendees"] as? [String] == ["@cliente.co"])
        #expect(OfficeSources(json: try sources.encoded()).projects[pamela.id]?.meet == OfficeSources.Meet(titles: ["Seguimiento"]))
        sources.setMeet(OfficeSources.Meet(), for: pamela)
        #expect(sources.projects[pamela.id] == nil)
        sources.setMeet(OfficeSources.Meet(), for: other)
        let emptied = try #require(try JSONSerialization.jsonObject(with: Data(try sources.encoded().utf8)) as? [String: Any])
        #expect((emptied["projects"] as? [String: Any])?.isEmpty == true)
    }

    @MainActor
    @Test("La hoja de fuentes edita las reuniones y la tabla añade y quita sus reglas")
    func sourcesModels() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let transport = LocalWorkTransport(home: home)
        let model = OfficeSourcesModel(project: pamela, transport: transport)
        await model.load()
        #expect(model.phase == .ready)
        model.titlesText = "Seguimiento Pamela"
        model.attendeesText = "@clinica.com, nada"
        #expect(model.hasChanges)
        #expect(model.invalidMeet == ["nada"])
        #expect(await model.save())
        #expect(!model.hasChanges)

        let reread = OfficeSourcesModel(project: pamela, transport: transport)
        await reread.load()
        #expect(reread.meet == OfficeSources.Meet(attendees: ["@clinica.com"], titles: ["Seguimiento Pamela"]))
        #expect(reread.attendeesText == "@clinica.com")

        let overview = OfficeSourcesOverviewModel(projects: [pamela, other], transport: transport)
        await overview.load()
        #expect(overview.meetRules.map(\.value) == ["Seguimiento Pamela", "@clinica.com"], "por proyecto, el título primero")
        #expect(await overview.addMeetRule(project: other.id, kind: .attendee, text: "@cliente.co, sin-punto") == ["sin-punto"])
        #expect(overview.meetRules.allSatisfy { $0.project != other.id }, "si algo no vale, no se guarda nada")
        #expect(await overview.addMeetRule(project: other.id, kind: .title, text: "Kickoff") == [])
        #expect(overview.meetRules.map(\.value) == ["Kickoff", "Seguimiento Pamela", "@clinica.com"])
        let rule = try #require(overview.meetRules.first { $0.value == "@clinica.com" })
        await overview.removeMeetRule(rule)
        let saved = try await OfficeSourcesClient(transport: transport).read().sources
        #expect(saved.projects[pamela.id]?.meet == OfficeSources.Meet(titles: ["Seguimiento Pamela"]))
        #expect(saved.projects[other.id]?.meet == OfficeSources.Meet(titles: ["Kickoff"]))
    }

    @Test("El lector de WhatsApp deja a la oficina las reuniones de cada proyecto",
          .enabled(if: OfficeTests.hasPython))
    func exportsMeetSources() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let script = home.appendingPathComponent(OfficeFetchScript.installedRelativePath)
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try OfficeFetchScript.source.write(to: script, atomically: true, encoding: .utf8)
        let inbox = home.appendingPathComponent("shared/inbox")
        let run = "ARGOS_OFFICE_INBOX=\(ShellQuoting.singleQuoted(inbox.path)) /usr/bin/python3 -I \(ShellQuoting.singleQuoted(script.path))"

        // Un proyecto solo con reuniones (sin chats ni correo) también va; las reglas se vuelven a validar.
        let sourcesJSON = """
        {"v": 1, "projects": {
          "\(pamela.id.uuidString)": {"name": "pamela", "node": "dev-pro", "about": "Clínica",
            "meet": {"attendees": ["Lina@Clinica.com", "malo"], "titles": ["Seguimiento", "Mal\\"a"]}},
          "\(other.id.uuidString)": {"name": "otro", "node": "vic", "about": "Nada que leer"}}}
        """
        let file = home.appendingPathComponent(OfficeSources.relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sourcesJSON.write(to: file, atomically: true, encoding: .utf8)
        let exported = try LocalShell.run("\(run) export-mail", home: home)
        #expect(exported.exitCode == 0, "\(exported.stderr)")

        let mailSources = home.appendingPathComponent("shared/mail-sources.json")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: mailSources)) as? [String: Any])
        let projects = try #require(object["projects"] as? [String: [String: Any]])
        #expect(Array(projects.keys) == [pamela.id.uuidString])
        let meet = try #require(projects[pamela.id.uuidString]?["meet"] as? [String: Any])
        #expect(meet["attendees"] as? [String] == ["lina@clinica.com"])
        #expect(meet["titles"] as? [String] == ["Seguimiento"])
        #expect((projects[pamela.id.uuidString]?["mail"] as? [String: Any])?["senders"] as? [String] == [])
    }

    // MARK: - Lector de reuniones

    private let calendar = "mcp__claude_ai_Google_Calendar"
    private let otherCalendar = "mcp__claude_ai_Google_Calendar_aa26bc68"
    private let drive = "mcp__claude_ai_Google_Drive"
    private let notes = "1AbCdEfGhIjKlMnOpQrStUvWxYz012345"

    /// Un evento como lo copia el modelo: horas de Colombia con su desfase.
    private func event(_ id: String, calendar: String? = nil, title: String, end: Date, meet: String = "https://meet.google.com/abc-defg-hij",
                       organizer: String = "Lina@Clinica.com", attendees: [String] = ["owner@example.com"],
                       notes: [String]? = nil) -> [String: Any] {
        let format = ISO8601DateFormatter()
        format.timeZone = TimeZone(identifier: "America/Bogota")
        return ["calendar": calendar ?? self.calendar, "event_id": id, "title": title,
                "start": format.string(from: end.addingTimeInterval(-1800)), "end": format.string(from: end), "meet": meet,
                "organizer": organizer, "attendees": attendees, "notes": notes ?? [self.notes]]
    }

    private func prepare(_ office: OfficeTests.Office) throws {
        let sources: [String: Any] = ["v": 1, "projects": [
            pamela.id.uuidString: ["name": "pamela", "node": "dev-pro", "about": "Clínica dental",
                                   "mail": ["senders": [], "labels": []],
                                   "meet": ["attendees": ["Lina@Clinica.com", "x) OR"], "titles": ["Seguimiento Pamela"]]],
            other.id.uuidString: ["name": "otro", "node": "vic", "about": "",
                                  "meet": ["attendees": ["@cliente.co"], "titles": ["Seguimiento"]]],
        ]]
        try JSONSerialization.data(withJSONObject: sources).write(to: office.home.appendingPathComponent("mail-sources.json"))
        let servers = ["claude.ai Google Calendar", "claude.ai Google Calendar aa26bc68", "claude.ai Google Drive",
                       "claude.ai Gmail", "claude.ai Google Docs"]
        try JSONSerialization.data(withJSONObject: ["claudeAiMcpEverConnected": servers])
            .write(to: office.home.appendingPathComponent(".claude.json"))
        try """
        Checking MCP server health...

        plugin:small-business:google-drive: https://drive.example/mcp (HTTP) - ✓ Connected

        """.write(to: office.home.appendingPathComponent("mcp-list.txt"), atomically: true, encoding: .utf8)
    }

    @Test("La lectura de reuniones solo lista y lee, decide el proyecto ella misma y no repite",
          .enabled(if: OfficeTests.hasJQ))
    func meetReads() throws {
        let office = try OfficeTests.Office()
        // Sin reuniones en las fuentes no llama a Claude.
        #expect(try office.meet().exitCode == 0)
        #expect(office.calls == 0)
        #expect(office.meetStatus?["state"] as? String == "idle")

        try prepare(office)
        // Dirección de cada calendario y Drive: solo prefijos que existen y direcciones válidas.
        try office.answer(step: "meet-accounts", structured: ["accounts": [
            ["prefix": calendar, "address": "Owner@Example.com"],
            ["prefix": otherCalendar, "address": "otra@example.com"],
            ["prefix": drive, "address": "owner@example.com"],
            ["prefix": "mcp__claude_ai_Gmail", "address": "owner@example.com"],
            ["prefix": "mcp__claude_ai_Google_Drive_deadbeef", "address": "y@example.com"],
            ["prefix": drive, "address": "no es correo"],
        ]])
        let accounts = try office.meet("accounts")
        #expect(accounts.exitCode == 0, "\(accounts.stderr)")
        let known = try #require(try JSONSerialization.jsonObject(with: Data(accounts.stdout.utf8)) as? [String: String])
        #expect(known == [calendar: "owner@example.com", otherCalendar: "otra@example.com", drive: "owner@example.com"])
        #expect(office.calls == 1)

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let review = now.addingTimeInterval(-3600)
        try office.answer(step: "meet-list", structured: ["note": "prueba", "events": [
            // De pamela por un asistente; y por el título, aunque «otro» tenga un dominio y una
            // palabra más corta del mismo título.
            event("evtA0001", title: "Revisión semanal", end: review, attendees: ["owner@example.com", "mailto:lina@clinica.com"]),
            event("evtB0001", title: "Seguimiento Pamela · sprint", end: now.addingTimeInterval(-3 * 3600),
                  meet: "https://meet.google.com/xyz-abcd-efg?authuser=0", attendees: ["j@cliente.co"]),
            // Sin proyecto; y de «otro», pero de un calendario sin su Drive.
            event("evtC0001", title: "Café", end: review, organizer: "z@nadie.com", attendees: ["z@nadie.com"]),
            event("evtD0001", calendar: otherCalendar, title: "Kickoff", end: review, organizer: "j@cliente.co", attendees: []),
            // Lo que no vale: otro servidor, sin Meet, sin notas, notas raras, aún sin asentarse,
            // fuera de la ventana, id corto, y uno repetido.
            event("evtE0001", calendar: "mcp__claude_ai_Gmail", title: "Seguimiento Pamela", end: review),
            event("evtF0001", title: "Seguimiento Pamela", end: review, meet: "https://zoom.us/j/123"),
            event("evtG0001", title: "Seguimiento Pamela", end: review, notes: []),
            event("evtH0001", title: "Seguimiento Pamela", end: review, notes: ["../../etc/passwd"]),
            event("evtI0001", title: "Seguimiento Pamela", end: now.addingTimeInterval(-120)),
            event("evtJ0001", title: "Seguimiento Pamela", end: now.addingTimeInterval(-2 * 86_400)),
            event("x", title: "Seguimiento Pamela", end: review),
            event("evtA0001", title: "Revisión semanal", end: review, attendees: ["owner@example.com", "mailto:lina@clinica.com"]),
        ]])
        // La prueba en seco solo lista y cuenta: ni notas, ni lote, ni vistos.
        let dry = try office.meet("dry-run")
        #expect(dry.exitCode == 0, "\(dry.stderr)")
        #expect(dry.stdout == "ARGOS_OFFICE_MEET_DRY 3 1\n\(other.id.uuidString) 1\n\(pamela.id.uuidString) 2\n")
        #expect(office.calls == 2)

        try office.answer(step: "meet-read", structured: ["note": "prueba", "meetings": [
            ["id": "mt:evtA0001", "read": true, "summary": "Se revisó el avance\u{7}", "details": "Lina pidió el menú en inglés",
             "steps": [
                ["text": "Traducir el menú al inglés", "owner": "Victor", "owner_email": "Owner@Example.com"],
                ["text": "Enviar fotos del consultorio", "owner": "Lina Pérez", "owner_email": "lina@clinica.com"],
                ["text": "  ", "owner": "", "owner_email": ""],
                ["text": "Revisar precios", "owner": "", "owner_email": ""],
             ]],
            ["id": "mt:evtB0001", "read": false, "summary": "", "details": "", "steps": []],
            ["id": "mt:evtD0001", "read": true, "summary": "No se pidió", "details": "", "steps": []],
        ]])
        let run = try office.meet()
        #expect(run.exitCode == 0, "\(run.stderr)")
        #expect(office.calls == 4)

        // Paso 1: solo listar eventos (y leer con Read solo una respuesta larga que Claude Code
        // guardó aparte); lo demás denegado, Drive incluido.
        let list = office.args(step: "meet-list")
        let listSession = try #require(list.firstIndex(of: "--session-id").map { list[$0 + 1] })
        #expect(UUID(uuidString: listSession) != nil && listSession == listSession.lowercased())
        let results = "Read(~/.claude/projects/*/\(listSession)/tool-results/**)"
        #expect(list.firstIndex(of: "--permission-mode").map { list[$0 + 1] } == "dontAsk")
        #expect(list.firstIndex(of: "--tools").map { list[$0 + 1] } == "Read")
        let listAllowed = try #require(list.firstIndex(of: "--allowedTools"))
        let listDenied = try #require(list.firstIndex(of: "--disallowedTools"))
        #expect(Array(list[(listAllowed + 1)..<listDenied]) == ["\(calendar)__list_events", "\(otherCalendar)__list_events", results])
        for tool in ["\(drive)__read_file_content", "\(calendar)__create_event", "\(otherCalendar)__update_event",
                     "\(drive)__search_files", "mcp__claude_ai_Gmail", "mcp__claude_ai_Google_Docs", "mcp__plugin_small-business_google-drive"] {
            #expect(list.contains(tool), "\(tool)")
        }
        let listPrompt = office.text("claude-prompt-meet-list.txt")
        #expect(listPrompt.contains(#""direccion": "otra@example.com""#))
        #expect(listPrompt.contains(#""desde": ""#) && listPrompt.contains(#""hasta": ""#))

        // Paso 2: solo leer archivos del Drive de la misma cuenta, y solo lo que es de un proyecto.
        let read = office.args(step: "meet-read")
        let readAllowed = try #require(read.firstIndex(of: "--allowedTools"))
        let readDenied = try #require(read.firstIndex(of: "--disallowedTools"))
        #expect(read.firstIndex(of: "--tools").map { read[$0 + 1] } == "Read")
        // Los dos pasos corren desde una carpeta vacía (fuera de $HOME, Read no abre nada sin permiso).
        for step in ["meet-list", "meet-read"] {
            let cwd = office.text("claude-cwd-\(step).txt").split(separator: "\n").map(String.init)
            #expect(cwd.count == 1 && cwd.first?.hasSuffix("/cwd") == true, "\(step): \(cwd)")
        }
        let readSession = try #require(read.firstIndex(of: "--session-id").map { read[$0 + 1] })
        #expect(readSession != listSession)
        #expect(Array(read[(readAllowed + 1)..<readDenied]) == ["\(drive)__read_file_content", "Read(~/.claude/projects/*/\(readSession)/tool-results/**)"])
        #expect(read.contains("\(calendar)__list_events"))
        #expect(read.contains("\(drive)__download_file_content"))
        let readPrompt = office.text("claude-prompt-meet-read.txt")
        #expect(readPrompt.contains("mt:evtA0001") && readPrompt.contains("mt:evtB0001") && readPrompt.contains(notes))
        #expect(!readPrompt.contains("evtC0001") && !readPrompt.contains("evtD0001"))

        let batches = try FileManager.default.contentsOfDirectory(atPath: office.mailbox.path).filter { $0.hasPrefix("mt-") }
        #expect(batches.count == 1)
        let batchURL = office.mailbox.appendingPathComponent(try #require(batches.first))
        let batch = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: batchURL)) as? [String: Any])
        #expect(batch["source"] as? String == "meet")
        let batchProjects = try #require(batch["projects"] as? [String: [String: Any]])
        #expect(Array(batchProjects.keys) == [pamela.id.uuidString])
        #expect(batchProjects[pamela.id.uuidString]?["meet"] == nil)
        let messages = try #require(batch["messages"] as? [[String: Any]])
        #expect(messages.compactMap { $0["id"] as? String }
                == ["mt:evtA0001:notas", "mt:evtA0001:paso-1", "mt:evtA0001:paso-2", "mt:evtA0001:paso-3"])
        for message in messages {
            #expect(message["chat"] as? String == "Revisión semanal")
            #expect(message["chat_id"] as? String == "mt:abc-defg-hij")
            #expect(message["project"] as? String == pamela.id.uuidString)
            #expect(message["account"] as? String == "owner@example.com")
            #expect(message["ts"] as? Int == Int(review.timeIntervalSince1970))
        }
        let summary = try #require(messages.first)
        #expect(summary["sender"] as? String == "lina@clinica.com")
        #expect(summary["from_me"] as? Bool == false)
        #expect(summary["text"] as? String == "Resumen:\nSe revisó el avance \n\nDetalles:\nLina pidió el menú en inglés")
        #expect(messages[1]["sender"] as? String == "Victor")
        #expect(messages[1]["from_me"] as? Bool == true)
        #expect(messages[1]["text"] as? String == "Traducir el menú al inglés")
        #expect(messages[2]["from_me"] as? Bool == false)
        #expect(messages[3]["sender"] as? String == "sin responsable")
        let status = try #require(office.meetStatus?["message"] as? String)
        #expect(status.hasPrefix("1 reuniones leidas, 4 mensajes (mt-"))
        #expect(status.hasSuffix("; 1 sin poder leer; 1 sin proyecto; 1 sin Drive conectado"))

        // Antes de tiempo no vuelve; cuando toca, lo leído no se repite y lo que no se pudo
        // leer se reintenta hasta la tercera vez.
        try office.meet()
        #expect(office.calls == 4)
        try office.setting("OFFICE_MEET_EVERY_MINUTES=0")
        #expect(try office.meet().exitCode == 0)
        #expect(office.calls == 6)
        #expect(!office.text("claude-prompt-meet-read.txt").contains("evtA0001"))
        #expect(try office.meet().exitCode == 0)
        #expect(office.calls == 8)
        #expect(try office.meet().exitCode == 0)
        #expect(office.calls == 9, "ya no queda nada que leer: solo lista")
        #expect(office.meetStatus?["message"] as? String == "sin reuniones nuevas; 1 sin proyecto; 1 sin Drive conectado")
        #expect(try FileManager.default.contentsOfDirectory(atPath: office.mailbox.path).filter { $0.hasPrefix("mt-") }.count == 1)

        // Una respuesta rota o una sesión caducada quedan dichas, sin lote; en pausa no se lee.
        try office.answer(step: "meet-list", raw: "no es json")
        #expect(try office.meet().exitCode == 1)
        #expect(office.meetStatus?["state"] as? String == "error")
        try office.answer(step: "meet-list", raw: "Invalid API key · Please run /login")
        #expect(try office.meet().exitCode == 1)
        #expect(office.meetStatus?["state"] as? String == "login")
        try Data().write(to: office.home.appendingPathComponent("paused"))
        let calls = office.calls
        #expect(try office.meet().exitCode == 0)
        #expect(office.calls == calls)
        #expect(office.meetStatus?["state"] as? String == "paused")
    }

    @Test("Sin conectores de Calendar o sin saber sus cuentas, la lectura lo dice y no lee",
          .enabled(if: OfficeTests.hasJQ))
    func meetWithoutCalendars() throws {
        let office = try OfficeTests.Office()
        try prepare(office)
        try JSONSerialization.data(withJSONObject: ["claudeAiMcpEverConnected": ["claude.ai Gmail"]])
            .write(to: office.home.appendingPathComponent(".claude.json"))
        #expect(try office.meet().exitCode == 1)
        #expect(office.calls == 0)
        #expect((office.meetStatus?["message"] as? String)?.contains("Google Calendar") == true)

        // Con el calendario pero sin su dirección: no lista nada.
        try JSONSerialization.data(withJSONObject: ["claudeAiMcpEverConnected": ["claude.ai Google Calendar"]])
            .write(to: office.home.appendingPathComponent(".claude.json"))
        try office.answer(step: "meet-accounts", structured: ["accounts": []])
        #expect(try office.meet().exitCode == 1)
        #expect(office.calls == 1)
        #expect((office.meetStatus?["message"] as? String)?.contains("argos-office-meet accounts") == true)

        // OFFICE_MEET_ACCOUNTS manda sobre Claude y no gasta una llamada.
        try office.setting("OFFICE_MEET_ACCOUNTS='\(calendar)=Owner@Example.com mcp__claude_ai_Gmail=x@example.com'")
        try office.answer(step: "meet-list", structured: ["events": [], "note": ""])
        #expect(try office.meet().exitCode == 0)
        #expect(office.calls == 2)
        #expect(office.meetStatus?["message"] as? String == "sin reuniones nuevas")
        let accounts = office.home.appendingPathComponent("\(OfficeReception.directory)/state/meet-accounts.json")
        let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: accounts)) as? [String: String])
        #expect(saved == [calendar: "owner@example.com"])
    }

    // MARK: - Ronda de la Recepción

    @Test("La ronda lee los lotes de reuniones, firma como Recepción de reuniones y no resuelve con ellos",
          .enabled(if: OfficeTests.hasJQ))
    func roundReadsMeetings() async throws {
        let office = try OfficeTests.Office()
        let reception = WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp")
        let open = WorkEvent(task: ULID(date: Date()), kind: .proposalCreated, by: reception,
                             data: ["title": .string("Cambiar el logo"), "kind": .string("task"),
                                    "project": WorkTaskActions.value(pamela)])
        try await office.append([open])
        let openID = try #require(open.task)
        func message(_ id: String, _ text: String, sender: String, fromMe: Bool) -> [String: Any] {
            ["id": id, "ts": 1_765_900_100, "time": "2025-12-16T15:48:20Z", "chat_id": "mt:abc-defg-hij", "chat": "Revisión semanal",
             "project": pamela.id.uuidString, "from_me": fromMe, "sender": sender, "text": text, "account": "owner@example.com"]
        }
        try FileManager.default.createDirectory(at: office.mailbox, withIntermediateDirectories: true)
        let batch: [String: Any] = ["source": "meet", "fetched_at": "2025-12-16T23:02:00Z",
                                    "projects": [pamela.id.uuidString: ["name": "pamela", "node": "dev-pro", "about": "Clínica"]],
                                    "messages": [
                                        message("mt:evtA0001:notas", "Resumen:\nEl logo ya quedó", sender: "lina@clinica.com", fromMe: false),
                                        message("mt:evtA0001:paso-1", "Traducir el menú al inglés", sender: "Victor", fromMe: true),
                                    ]]
        try JSONSerialization.data(withJSONObject: batch).write(to: office.mailbox.appendingPathComponent("mt-20261216T230200Z.json"))
        try office.answer([
            ["kind": "task", "title": "Traducir el menú", "detail": "Al inglés", "requested_by": "yo", "urgency": "normal",
             "confidence": 0.8, "message_ids": ["mt:evtA0001:paso-1"], "followup_of": NSNull(), "due": NSNull(),
             "suggested_reply": NSNull()],
        ], resolved: [["id": openID.string, "message_ids": ["mt:evtA0001:paso-1", "mt:evtA0001:notas"],
                       "reason": "Se dijo en la reunión", "confidence": 0.95]])
        let result = try office.round()
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(office.status?["message"] as? String == "2 mensajes, 1 propuestas, 0 resueltas")
        #expect(office.text("claude-prompt.txt").contains(#""source": "meet""#))

        let events = try await office.events()
        let proposals = WorkProposalFold.proposals(from: events)
        let menu = try #require(proposals.first { $0.title == "Traducir el menú" })
        #expect(menu.source == WorkTask.Source(kind: "meet", ref: "mt:evtA0001:paso-1", from: "Dueño",
                                                quote: "Traducir el menú al inglés", chat: "Revisión semanal",
                                                chatID: "mt:abc-defg-hij", account: "owner@example.com"))
        #expect(menu.createdBy == WorkEvent.Actor(kind: "office", id: "recepcion-meet"))
        #expect(!events.contains { $0.kind == .proposalResolved }, "lo dicho en una reunión no da nada por hecho")

        // El lote queda hecho: otra ronda no llama a Claude.
        try office.round()
        #expect(office.calls == 1)
    }
}

extension OfficeTests.Office {

    @discardableResult
    func meet(_ arguments: String = "") throws -> LocalShell.Result {
        try LocalShell.run("sh \"$HOME/\(OfficeMeetScript.installedRelativePath)\" \(arguments)", home: home)
    }

    var meetStatus: [String: Any]? {
        let url = home.appendingPathComponent("\(OfficeReception.directory)/state/meet-status.json")
        return (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// La respuesta de un paso (`meet-list`, `meet-read`…): el `claude` simulado la elige por sus instrucciones.
    func answer(step: String, structured: [String: Any]) throws {
        let out: [String: Any] = ["type": "result", "total_cost_usd": 0.04, "num_turns": 2, "structured_output": structured]
        try JSONSerialization.data(withJSONObject: out).write(to: home.appendingPathComponent("claude-out-\(step).json"))
    }

    func answer(step: String, raw: String) throws {
        try raw.write(to: home.appendingPathComponent("claude-out-\(step).json"), atomically: true, encoding: .utf8)
    }

    func args(step: String) -> [String] {
        text("claude-args-\(step).txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}
