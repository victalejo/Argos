//
//  OfficeTests.swift
//  ArgosTests
//
//  La oficina de Argos 3.0 (fase 2): fuentes por proyecto (`sources.json`), su instalación
//  en el central, el lector de WAHA sin red y una ronda de la Recepción contra el
//  `argos-work` real con un `claude` y un `argos-secret` simulados (nada sale del Mac).
//

import Foundation
import Testing
@testable import Argos

@Suite("Oficina: fuentes y recepción de WhatsApp", .serialized)
struct OfficeTests {

    private static let hasJQ = FileManager.default.isExecutableFile(atPath: "/usr/bin/jq")
    private static let hasPython = FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")

    private let pamela = WorkTask.ProjectRef(id: UUID(uuidString: "B79DF7D0-DF6C-41B6-8C74-B06ED45CA2F0")!,
                                             node: "dev-pro", name: "pamela")
    private let other = WorkTask.ProjectRef(id: UUID(uuidString: "0C8E2A4B-1111-4222-8333-944455556666")!,
                                            node: "vic", name: "otro")

    // MARK: - Fuentes

    @Test("Las fuentes conservan lo desconocido y un chat escucha para un solo proyecto")
    func sourcesRoundTrip() throws {
        let json = """
        {"v": 1, "extra": {"keep": true},
         "whatsapp": {"session": "mi-sesion", "poll": 5, "chats": [
           {"id": "1@g.us", "name": "Grupo", "project": "\(other.id.uuidString)", "mute": true},
           {"id": "roto"},
           {"id": "2@c.us", "name": "Lina", "project": "\(other.id.uuidString)"}]},
         "projects": {"\(other.id.uuidString)": {"name": "otro", "node": "vic", "about": "Web del otro", "color": "red"},
                      "no-es-uuid": {"name": "x"}}}
        """
        var sources = OfficeSources(json: json)
        #expect(sources.session == "mi-sesion")
        #expect(sources.chats(for: other.id).map(\.id) == ["1@g.us", "2@c.us"])
        #expect(sources.projects[other.id]?.about == "Web del otro")

        // Elegir el grupo para pamela lo quita del otro proyecto; Lina sigue en el otro.
        sources.set(project: pamela, about: "  Clínica dental: web y citas  \n",
                    chats: [WhatsAppChat(id: "1@g.us", name: "Grupo", isGroup: true)])
        #expect(sources.chats(for: pamela.id).map(\.id) == ["1@g.us"])
        #expect(sources.chats(for: other.id).map(\.id) == ["2@c.us"])
        #expect(sources.project(listening: "1@g.us") == pamela.id)

        let reread = OfficeSources(json: try sources.encoded())
        #expect(reread.session == "mi-sesion")
        #expect(reread.projects[pamela.id] == OfficeSources.Project(name: "pamela", node: "dev-pro", about: "Clínica dental: web y citas"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(try sources.encoded().utf8)) as? [String: Any])
        #expect((object["extra"] as? [String: Any])?["keep"] as? Bool == true)
        let whatsapp = try #require(object["whatsapp"] as? [String: Any])
        #expect(whatsapp["poll"] as? Int == 5)
        let chats = try #require(whatsapp["chats"] as? [[String: Any]])
        #expect(chats.first { $0["id"] as? String == "1@g.us" }?["mute"] as? Bool == true)
        let projects = try #require(object["projects"] as? [String: Any])
        #expect((projects[other.id.uuidString] as? [String: Any])?["color"] as? String == "red")

        // Sin chats ni descripción, el proyecto desaparece.
        sources.set(project: pamela, about: " ", chats: [])
        #expect(sources.projects[pamela.id] == nil)
        #expect(sources.chats(for: pamela.id).isEmpty)
    }

    @Test("La lista de chats de WAHA se limpia: sin repetidos, sin controles y con nombre")
    func chatList() throws {
        let output = #"""
        {"session": "s", "chats": [
          {"id": "1@g.us", "kind": "group", "name": "Equipo"},
          {"id": "1@g.us", "kind": "group", "name": "Repetido"},
          {"id": "573001112233@c.us", "kind": "contact", "name": ""},
          {"id": "3@c.us", "name": "Mal\u0007nombre"},
          {"id": "", "name": "Sin id"},
          {"name": "Tampoco"}]}
        """#
        let chats = try #require(WhatsAppChat.list(output))
        #expect(chats == [
            WhatsAppChat(id: "1@g.us", name: "Equipo", isGroup: true),
            WhatsAppChat(id: "573001112233@c.us", name: "573001112233", isGroup: false),
            WhatsAppChat(id: "3@c.us", name: "3", isGroup: false),
        ])
        #expect(WhatsAppChat.list("no es json") == nil)
    }

    @Test("Guardar no pisa lo que otro dispositivo cambió entretanto")
    func sourcesClient() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let client = OfficeSourcesClient(transport: LocalWorkTransport(home: home))

        let empty = try await client.read()
        #expect(empty.fingerprint == nil)
        #expect(empty.sources.chats(for: pamela.id).isEmpty)

        var mine = empty.sources
        mine.set(project: pamela, about: "Clínica", chats: [WhatsAppChat(id: "1@g.us", name: "Grupo", isGroup: true)])
        let saved = try await client.write(mine, expected: nil)
        let reread = try await client.read()
        #expect(reread.fingerprint == saved)
        #expect(reread.sources.chats(for: pamela.id).map(\.id) == ["1@g.us"])
        let path = home.appendingPathComponent(OfficeSources.relativePath).path
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        // Otro dispositivo guardó después de leer: este no puede reemplazarlo.
        var theirs = reread.sources
        theirs.set(project: other, about: "Otro", chats: [])
        _ = try await client.write(theirs, expected: reread.fingerprint)
        await #expect(throws: OfficeSourcesError.conflict) { try await client.write(mine, expected: reread.fingerprint) }
        await #expect(throws: OfficeSourcesError.conflict) { try await client.write(mine, expected: nil) }
        #expect(try await client.read().sources.projects[other.id]?.about == "Otro")
    }

    @Test("El sondeo dice en qué servidor vive la oficina")
    func officeInPoll() {
        let lines = ["ARGOS_WORK_STATUS 3 0 1 1765900000 abc123", "ARGOS_OFFICE_HERE"]
        #expect(WorkLogReading.status(lines)?.hasOffice == true)
        #expect(WorkLogReading.status(Array(lines.prefix(1)))?.hasOffice == false)
        #expect(WorkScript.pollCommand.contains(OfficeFetchScript.installedRelativePath))
    }

    // MARK: - Instalación

    @Test("La instalación deja scripts, instrucciones y una sola línea de cron por pieza")
    func install() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let crontab = try Self.fakeCrontab(in: home)
        for _ in 0..<2 {
            for command in [OfficeReception.fetchInstallCommand, OfficeReception.roundInstallCommand, OfficeCoordination.installCommand] {
                let result = try LocalShell.run("ARGOS_OFFICE_CRONTAB=\(ShellQuoting.singleQuoted(crontab.path)) \(command)", home: home)
                #expect(result.exitCode == 0, "\(result.stderr)")
                #expect(result.stdout.contains("ARGOS_OFFICE_INSTALLED"))
            }
        }
        let table = try String(contentsOf: home.appendingPathComponent("crontab"), encoding: .utf8)
        #expect(table.components(separatedBy: "# argos-office-fetch").count == 2)
        #expect(table.components(separatedBy: "# argos-office-round").count == 2)
        #expect(table.components(separatedBy: "# argos-office-coord").count == 2)
        #expect(table.contains("other job"))
        for (path, mode) in [(OfficeFetchScript.installedRelativePath, 0o700), (OfficeRoundScript.installedRelativePath, 0o700),
                             ("\(OfficeReception.directory)/prompts/reception.md", 0o600),
                             ("\(OfficeReception.directory)/schemas/reception.json", 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: home.appendingPathComponent(path).path)
            #expect(attributes[.posixPermissions] as? Int == mode, "\(path)")
        }
        let prompt = try String(contentsOf: home.appendingPathComponent("\(OfficeReception.directory)/prompts/reception.md"), encoding: .utf8)
        #expect(prompt == OfficeReception.prompt)
        #expect((try? JSONSerialization.jsonObject(with: Data(OfficeReception.schema.utf8))) != nil)
    }

    // MARK: - Lector de WAHA

    @Test("El lector sin chats no llama a WAHA y sin acceso al contenedor lo deja dicho",
          .enabled(if: OfficeTests.hasPython))
    func fetchWithoutWAHA() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let script = home.appendingPathComponent(OfficeFetchScript.installedRelativePath)
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try OfficeFetchScript.source.write(to: script, atomically: true, encoding: .utf8)
        let inbox = home.appendingPathComponent("shared/inbox")
        let run = "ARGOS_OFFICE_INBOX=\(ShellQuoting.singleQuoted(inbox.path)) /usr/bin/python3 -I \(ShellQuoting.singleQuoted(script.path))"

        #expect(try LocalShell.run("\(run) version", home: home).stdout == "\(OfficeFetchScript.version)\n")

        let idle = try LocalShell.run("\(run) fetch", home: home)
        #expect(idle.exitCode == 0, "\(idle.stderr)")
        let status = home.appendingPathComponent("shared/whatsapp-status.json")
        let idleStatus = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: status)) as? [String: Any])
        #expect(idleStatus["ok"] as? Bool == true)
        #expect(idleStatus["chats"] as? Int == 0)

        var sources = OfficeSources()
        sources.set(project: pamela, about: "Clínica", chats: [WhatsAppChat(id: "1@g.us", name: "Grupo", isGroup: true)])
        let file = home.appendingPathComponent(OfficeSources.relativePath)
        try sources.encoded().write(to: file, atomically: true, encoding: .utf8)
        // Sin docker en el PATH de los tests: falla, lo dice y no escribe ningún lote.
        let failed = try LocalShell.run("\(run) fetch", home: home)
        #expect(failed.exitCode == 1)
        let failedStatus = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: status)) as? [String: Any])
        #expect(failedStatus["ok"] as? Bool == false)
        #expect(failedStatus["chats"] as? Int == 1)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: inbox.path))?.contains { $0.hasPrefix("wa-") } != true)
        #expect(try LocalShell.run("\(run) nada", home: home).exitCode == 64)
    }

    // MARK: - Ronda de la Recepción

    /// Un `$HOME` de la oficina con `argos-work`, la ronda instalada, una bandeja y los
    /// simulados de `claude` (responde `claude-out.json` y guarda lo que recibió) y
    /// `argos-secret` (con `locked` presente responde como una bóveda bloqueada).
    private final class Office {
        let home: URL
        let inbox: URL

        init() throws {
            home = try LocalShell.makeTemporaryDirectory()
            inbox = home.appendingPathComponent("inbox")
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let work = try LocalShell.run(WorkScript.installCommand, home: home)
            #expect(work.exitCode == 0, "\(work.stderr)")
            let crontab = try OfficeTests.fakeCrontab(in: home)
            for command in [OfficeReception.roundInstallCommand, OfficeCoordination.installCommand] {
                let installed = try LocalShell.run("ARGOS_OFFICE_CRONTAB=\(ShellQuoting.singleQuoted(crontab.path)) \(command)", home: home)
                #expect(installed.exitCode == 0, "\(installed.stderr)")
            }
            let claude = home.appendingPathComponent("fake-claude")
            try """
            #!/bin/sh
            printf '%s\\n' "$@" > "$HOME/claude-args.txt"
            cat > "$HOME/claude-prompt.txt"
            echo x >> "$HOME/claude-calls"
            cat "$HOME/claude-out.json"

            """.write(to: claude, atomically: true, encoding: .utf8)
            let secret = home.appendingPathComponent("fake-secret")
            try """
            #!/bin/sh
            [ -f "$HOME/locked" ] && { echo 'ARGOS_VAULT_LOCKED' >&2; exit 75; }
            while [ $# -gt 0 ] && [ "$1" != "--" ]; do shift; done
            shift
            exec "$@"

            """.write(to: secret, atomically: true, encoding: .utf8)
            for file in [claude, secret] {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            }
            try """
            ARGOS_OFFICE_INBOX=\(ShellQuoting.singleQuoted(inbox.path))
            ARGOS_OFFICE_CLAUDE=\(ShellQuoting.singleQuoted(claude.path))
            ARGOS_OFFICE_SECRET=\(ShellQuoting.singleQuoted(secret.path))
            OFFICE_OWNER='Dueño'

            """.write(to: home.appendingPathComponent("\(OfficeReception.directory)/office.env"), atomically: true, encoding: .utf8)
        }

        deinit { LocalShell.remove(home) }

        func batch(_ name: String, projects: [String: Any], messages: [[String: Any]]) throws {
            let data = try JSONSerialization.data(withJSONObject: ["source": "whatsapp", "projects": projects, "messages": messages])
            try data.write(to: inbox.appendingPathComponent(name))
        }

        func answer(_ proposals: [[String: Any]], resolved: [[String: Any]] = [], note: String = "ronda de prueba") throws {
            let out: [String: Any] = ["type": "result", "total_cost_usd": 0.01, "num_turns": 1,
                                      "structured_output": ["proposals": proposals, "resolved": resolved, "note": note]]
            try JSONSerialization.data(withJSONObject: out).write(to: home.appendingPathComponent("claude-out.json"))
        }

        @discardableResult
        func coord(_ arguments: String) throws -> LocalShell.Result {
            try LocalShell.run("sh \"$HOME/\(OfficeCoordScript.installedRelativePath)\" \(arguments)", home: home)
        }

        /// Respuesta de texto (el resumen no lleva esquema).
        func answer(text: String) throws {
            let out: [String: Any] = ["type": "result", "total_cost_usd": 0.02, "num_turns": 1, "result": text]
            try JSONSerialization.data(withJSONObject: out).write(to: home.appendingPathComponent("claude-out.json"))
        }

        func answer(merges: [[String: Any]]) throws {
            let out: [String: Any] = ["type": "result", "total_cost_usd": 0.01, "num_turns": 1,
                                      "structured_output": ["merges": merges, "note": "prueba"]]
            try JSONSerialization.data(withJSONObject: out).write(to: home.appendingPathComponent("claude-out.json"))
        }

        func append(_ events: [WorkEvent]) async throws {
            try await WorkLogClient(transport: LocalWorkTransport(home: home)).append(events)
        }

        func setting(_ line: String) throws {
            let url = home.appendingPathComponent("\(OfficeReception.directory)/office.env")
            let text = try String(contentsOf: url, encoding: .utf8)
            try (text + line + "\n").write(to: url, atomically: true, encoding: .utf8)
        }

        @discardableResult
        func round() throws -> LocalShell.Result {
            try LocalShell.run("sh \"$HOME/\(OfficeRoundScript.installedRelativePath)\"", home: home)
        }

        var calls: Int {
            ((try? String(contentsOf: home.appendingPathComponent("claude-calls"), encoding: .utf8)) ?? "")
                .split(separator: "\n").count
        }

        func text(_ name: String) -> String {
            (try? String(contentsOf: home.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }

        var status: [String: Any]? {
            let url = home.appendingPathComponent("\(OfficeReception.directory)/state/round-status.json")
            return (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }

        func events() async throws -> [WorkEvent] {
            try await WorkLogClient(transport: LocalWorkTransport(home: home)).page(after: 0).events
        }
    }

    static func fakeCrontab(in home: URL) throws -> URL {
        let url = home.appendingPathComponent("fake-crontab")
        try "0 3 * * * echo other job\n".write(to: home.appendingPathComponent("crontab"), atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        case "$1" in
          -l) cat "$HOME/crontab" ;;
          -) cat > "$HOME/crontab" ;;
          *) exit 2 ;;
        esac

        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private var projects: [String: Any] {
        [pamela.id.uuidString: ["name": "pamela", "node": "dev-pro", "about": "Clínica dental: web y citas"]]
    }

    private func message(_ id: String, _ text: String, sender: String = "Lina", fromMe: Bool = false, ts: Int = 1_765_900_000) -> [String: Any] {
        ["id": id, "ts": ts, "chat_id": "1@g.us", "chat": "Equipo pamela", "project": pamela.id.uuidString,
         "from_me": fromMe, "sender": sender, "text": text]
    }

    private func proposal(_ title: String, ids: [String], kind: String = "task", followupOf: String? = nil,
                          requestedBy: String = "Lina", urgency: String = "normal", due: String? = nil) -> [String: Any] {
        ["kind": kind, "title": title, "detail": "Detalle de \(title)", "requested_by": requestedBy, "urgency": urgency,
         "confidence": 0.8, "message_ids": ids, "followup_of": followupOf ?? NSNull(), "due": due ?? NSNull(),
         "suggested_reply": "Recibido, lo reviso."]
    }

    @Test("Una ronda deja propuestas en el log con el proyecto y la cita del lote, no del modelo",
          .enabled(if: OfficeTests.hasJQ))
    func roundWritesProposals() async throws {
        let office = try Office()
        try office.batch("wa-20261216T200000Z.json", projects: projects, messages: [
            message("m1", "Hola, ¿pueden cambiar el logo de la web?\nEs urgente para el viernes"),
            message("m2", "Gracias!"),
        ])
        try office.answer([
            proposal("Cambiar el logo de la web", ids: ["m1"], urgency: "high", due: "2026-12-18"),
            proposal("Seguimiento de algo que no existe", ids: ["m1"], kind: "followup", followupOf: "01JFAKEFAKEFAKEFAKEFAKEFAK"),
            proposal("Inventada", ids: ["no-existe"]),
            proposal("   ", ids: ["m2"]),
        ])
        let result = try office.round()
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(office.status?["state"] as? String == "ok")

        let events = try await office.events()
        let proposals = WorkProposalFold.proposals(from: events).sorted { $0.title < $1.title }
        #expect(proposals.count == 2)
        let logo = try #require(proposals.first)
        #expect(logo.title == "Cambiar el logo de la web")
        #expect(logo.kind == .task)
        #expect(logo.project == pamela)
        #expect(logo.priority == .high)
        #expect(logo.due == WorkTask.Due(day: "2026-12-18", time: nil, zone: "America/Bogota"))
        #expect(logo.source == WorkTask.Source(kind: "whatsapp", ref: "m1", from: "Lina",
                                                quote: "Hola, ¿pueden cambiar el logo de la web?\nEs urgente para el viernes",
                                                chat: "Equipo pamela"))
        #expect(logo.suggestedReply == "Recibido, lo reviso.")
        #expect(logo.confidence == 0.8)
        #expect(logo.createdBy == WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp"))
        // Un seguimiento de algo que no está abierto queda como propuesta normal.
        #expect(proposals.last?.kind == .task)
        #expect(proposals.last?.followupOf == nil)

        // Lo que vio el modelo: proyectos y mensajes del lote, sin herramientas ni MCP.
        let prompt = office.text("claude-prompt.txt")
        #expect(prompt.contains("Clínica dental: web y citas"))
        #expect(prompt.contains("cambiar el logo"))
        #expect(prompt.contains("Dueño"))
        let args = office.text("claude-args.txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(args.contains("--strict-mcp-config"))
        #expect(args.contains("--no-session-persistence"))
        #expect(args.firstIndex(of: "--tools").map { args[$0 + 1] } == "")
        #expect(args.contains("--max-budget-usd"))

        // El lote ya está hecho: otra ronda no vuelve a llamar a Claude ni duplica nada.
        try office.round()
        #expect(office.calls == 1)
        #expect(WorkProposalFold.proposals(from: try await office.events()).count == 2)
    }

    @Test("Un seguimiento se une a lo abierto y los mensajes del dueño llevan su nombre",
          .enabled(if: OfficeTests.hasJQ))
    func roundFollowsUp() async throws {
        let office = try Office()
        let open = WorkEvent(task: ULID(date: Date()), kind: .proposalCreated, by: WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp"),
                             data: ["title": .string("Cambiar el logo"), "kind": .string("task"),
                                    "project": WorkTaskActions.value(pamela)])
        try await WorkLogClient(transport: LocalWorkTransport(home: office.home)).append([open])
        let openID = try #require(open.task)
        try office.batch("wa-20261216T202000Z.json", projects: projects, messages: [
            message("m3", "¿Cómo va lo del logo?"),
            message("m4", "Mañana te mando la propuesta de precios", sender: "yo", fromMe: true),
        ])
        try office.answer([
            proposal("Responder cómo va el logo", ids: ["m3"], kind: "followup", followupOf: openID.string),
            proposal("Enviar la propuesta de precios", ids: ["m4"], requestedBy: "yo"),
        ])
        let result = try office.round()
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(office.text("claude-prompt.txt").contains(openID.string))

        let proposals = WorkProposalFold.proposals(from: try await office.events())
        let followup = try #require(proposals.first { $0.title == "Responder cómo va el logo" })
        #expect(followup.kind == .followup)
        #expect(followup.followupOf == openID)
        let mine = try #require(proposals.first { $0.title == "Enviar la propuesta de precios" })
        #expect(mine.source?.from == "Dueño")
    }

    @Test("La recepción resuelve lo que el dueño dice que ya está, solo con sus mensajes",
          .enabled(if: OfficeTests.hasJQ))
    func roundResolves() async throws {
        let office = try Office()
        let reception = WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp")
        func open(_ title: String, project: WorkTask.ProjectRef, extra: [String: JSONValue] = [:]) -> WorkEvent {
            var data: [String: JSONValue] = ["title": .string(title), "kind": .string("task"), "project": WorkTaskActions.value(project)]
            data.merge(extra) { _, new in new }
            return WorkEvent(task: ULID(date: Date()), kind: .proposalCreated, by: reception, data: data)
        }
        let logo = open("Cambiar el logo", project: pamela)
        let howIsIt = open("¿Cómo va el logo?", project: pamela,
                           extra: ["kind": .string("followup"), "followup_of": .string(logo.task?.string ?? "")])
        let form = open("Arreglar el formulario", project: pamela)
        let invoice = open("Enviar la factura", project: pamela)
        let elsewhere = open("Logo del otro cliente", project: other)
        let mac = WorkEvent.Actor(kind: "device", id: "mac-test")
        let accepted = WorkEvent(task: invoice.task, kind: .proposalAccepted, by: mac, data: [:])
        try await office.append([logo, howIsIt, form, invoice, elsewhere, accepted])
        let id = { (event: WorkEvent) -> String in event.task?.string ?? "" }
        try office.batch("wa-20261216T220000Z.json", projects: projects, messages: [
            message("m1", "Ya está en producción el logo nuevo", sender: "yo", fromMe: true),
            message("m2", "Ya quedó lo del formulario"),
            message("m3", "Listo lo de la factura", sender: "yo", fromMe: true),
        ])
        func resolve(_ event: WorkEvent, _ ids: [String], confidence: Double = 0.95) -> [String: Any] {
            ["id": id(event), "message_ids": ids, "reason": "Dijo que ya está", "confidence": confidence]
        }
        try office.answer([], resolved: [
            resolve(logo, ["m1"]),
            resolve(form, ["m2"]),                   // no lo dice el dueño
            resolve(form, ["m1"], confidence: 0.5),  // poca confianza
            resolve(invoice, ["m3"]),                // ya aceptada
            resolve(elsewhere, ["m1"]),              // otro proyecto: no la vio
            ["id": "01JFAKEFAKEFAKEFAKEFAKEFAK", "message_ids": ["m1"], "reason": "x", "confidence": 1],
        ])
        let result = try office.round()
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(office.status?["message"] as? String == "3 mensajes, 0 propuestas, 2 resueltas")
        // El modelo ve de qué es seguimiento cada propuesta, pero no la lista interna.
        let prompt = office.text("claude-prompt.txt")
        #expect(prompt.contains(#""seguimiento_de": "\#(id(logo))""#))
        // Lo aceptado (un evento sin datos) ya no está abierto.
        #expect(!prompt.contains("Enviar la factura"))
        #expect(!prompt.contains("familia"))
        #expect(!prompt.contains("Logo del otro cliente"))

        let events = try await office.events()
        let resolved = events.filter { $0.kind == .proposalResolved }
        #expect(Set(resolved.compactMap(\.task)) == Set([logo.task, howIsIt.task].compactMap { $0 }))
        let proposals = WorkProposalFold.proposals(from: events)
        let status = proposals.first { $0.id == logo.task }?.status
        #expect(status == .resolved(at: resolved[0].ts, by: reception, reason: "Dijo que ya está",
                                    quote: "Ya está en producción el logo nuevo"))
        let inbox = WorkInbox.items(proposals: proposals, tasks: WorkFold.tasks(from: events))
        #expect(Set(inbox.map(\.id)) == Set([form.task, elsewhere.task].compactMap { $0 }))
        #expect(WorkInbox.resolved(proposals: proposals).map(\.id) == [logo.task].compactMap { $0 })

        // Devuelta a la Bandeja, la ronda siguiente la vuelve a ver abierta.
        try await office.append(WorkInbox.reopen(try #require(proposals.first { $0.id == logo.task }), in: proposals, by: mac))
        try office.batch("wa-20261216T222000Z.json", projects: projects, messages: [message("m4", "Gracias")])
        try office.answer([])
        try office.round()
        #expect(office.text("claude-prompt.txt").contains(id(logo)))
    }

    @Test("Con la bóveda bloqueada la ronda espera y no pierde el lote",
          .enabled(if: OfficeTests.hasJQ))
    func roundWaitsForVault() async throws {
        let office = try Office()
        try office.batch("wa-20261216T204000Z.json", projects: projects, messages: [message("m5", "¿Me envías la factura?")])
        try office.answer([proposal("Enviar la factura", ids: ["m5"])])
        try Data().write(to: office.home.appendingPathComponent("locked"))
        #expect(try office.round().exitCode == 0)
        #expect(office.status?["state"] as? String == "locked")
        #expect(WorkProposalFold.proposals(from: try await office.events()).isEmpty)

        try FileManager.default.removeItem(at: office.home.appendingPathComponent("locked"))
        #expect(try office.round().exitCode == 0)
        #expect(WorkProposalFold.proposals(from: try await office.events()).map(\.title) == ["Enviar la factura"])
    }

    @Test("Una respuesta rota se reintenta y a la tercera se descarta el lote",
          .enabled(if: OfficeTests.hasJQ))
    func roundGivesUp() async throws {
        let office = try Office()
        try office.batch("wa-20261216T210000Z.json", projects: projects, messages: [message("m6", "Hola")])
        try "esto no es json".write(to: office.home.appendingPathComponent("claude-out.json"), atomically: true, encoding: .utf8)
        for attempt in 1...3 {
            #expect(try office.round().exitCode == 1)
            #expect(office.calls == attempt)
        }
        #expect((office.status?["message"] as? String)?.contains("descartado") == true)
        try office.round()
        #expect(office.calls == 3)
        #expect(try await office.events().isEmpty)
    }

    // MARK: - Coordinación

    private let reception = WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp")

    private func proposed(_ title: String, project: WorkTask.ProjectRef, minutesAgo: Double, extra: [String: JSONValue] = [:]) -> WorkEvent {
        var data: [String: JSONValue] = ["title": .string(title), "kind": .string("task"),
                                         "project": WorkTaskActions.value(project), "priority": .string("normal")]
        data.merge(extra) { _, new in new }
        let when = Date().addingTimeInterval(-minutesAgo * 60)
        return WorkEvent(ts: when, task: ULID(date: when), kind: .proposalCreated, by: reception, data: data)
    }

    @Test("Coordinación une solo duplicados válidos del mismo proyecto y no repite sin novedades",
          .enabled(if: OfficeTests.hasJQ))
    func coordinationMerges() async throws {
        let office = try Office()
        let logo = proposed("Cambiar el logo", project: pamela, minutesAgo: 60)
        let again = proposed("Poner el logo nuevo", project: pamela, minutesAgo: 30)
        let elsewhere = proposed("Logo del otro cliente", project: other, minutesAgo: 20)
        let alone = proposed("Revisar la factura", project: pamela, minutesAgo: 10)
        let mac = WorkEvent.Actor(kind: "device", id: "mac-test")
        let task = try #require(WorkTaskActions.create(WorkTaskDraft(title: "Arreglar el formulario", project: pamela), by: mac))
        try await office.append([logo, again, elsewhere, alone, task])
        let ids = [logo, again, elsewhere, alone, task].map { $0.task?.string ?? "" }
        try office.answer(merges: [
            ["id": ids[1], "into": ids[0], "reason": "Los dos piden el logo nuevo"],
            ["id": ids[2], "into": ids[0], "reason": "Otro proyecto"],
            ["id": ids[3], "into": ids[3], "reason": "Ella misma"],
            ["id": ids[3], "into": "01JFAKEFAKEFAKEFAKEFAKEFAK", "reason": "No existe"],
            ["id": ids[4], "into": ids[0], "reason": "Una tarea no se une"],
        ])
        let result = try office.coord("dedupe")
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(office.calls == 1)
        let prompt = office.text("claude-prompt.txt")
        #expect(prompt.contains("Cambiar el logo") && prompt.contains("Arreglar el formulario"))

        let events = try await office.events()
        #expect(events.filter { $0.kind == .proposalMerged }.count == 1)
        let inbox = WorkInbox.items(proposals: WorkProposalFold.proposals(from: events), tasks: WorkFold.tasks(from: events))
        let item = try #require(inbox.first { $0.id == logo.task })
        #expect(item.followups.map(\.id) == [again.task].compactMap { $0 })
        #expect(item.followups.first?.mergedReason == "Los dos piden el logo nuevo")
        #expect(inbox.count == 3)

        // Sin propuestas nuevas no vuelve a preguntar.
        try office.coord("dedupe")
        #expect(office.calls == 1)
        try await office.append([proposed("Cambiar el color", project: pamela, minutesAgo: 1)])
        try office.answer(merges: [])
        try office.coord("dedupe")
        #expect(office.calls == 2)
    }

    @Test("El resumen del día llega al log una vez, y con la bóveda bloqueada lo dice",
          .enabled(if: OfficeTests.hasJQ))
    func coordinationDaily() async throws {
        let office = try Office()
        let logo = proposed("Cambiar el logo", project: pamela, minutesAgo: 5, extra: ["priority": .string("high")])
        try await office.append([logo])

        // Antes de la hora no hace nada.
        try office.setting("OFFICE_SUMMARY_HOUR=24")
        #expect(try office.coord("daily").exitCode == 0)
        #expect(office.calls == 0)

        try office.setting("OFFICE_SUMMARY_HOUR=0")
        try Data().write(to: office.home.appendingPathComponent("locked"))
        try office.coord("daily")
        var summary = try #require(WorkSummaryFold.summaries(from: try await office.events()).first)
        #expect(summary.ok == false)
        #expect(summary.text.contains("bóveda de la oficina está bloqueada"))
        #expect(summary.text.contains("Propuestas nuevas: 1 (1 urgentes)"))
        #expect(summary.day == WorkCalendar.day(of: Date(), in: WorkCalendar.zone))

        try FileManager.default.removeItem(at: office.home.appendingPathComponent("locked"))
        try await office.append([proposed("¿Cómo va el logo?", project: pamela, minutesAgo: 2,
                                          extra: ["kind": .string("followup"), "followup_of": .string(logo.task?.string ?? "")])])
        try office.answer(text: "## pamela\n- **Urgente**: cambiar el logo (Lina)")
        let result = try office.coord("daily")
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(office.calls == 1)
        // El seguimiento llega con el título de lo que sigue, para ir en su misma línea.
        #expect(office.text("claude-prompt.txt").contains(#""seguimiento_de":"Cambiar el logo""#))
        let args = office.text("claude-args.txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(args.firstIndex(of: "--tools").map { args[$0 + 1] } == "")
        #expect(!args.contains("--json-schema"))
        summary = try #require(WorkSummaryFold.summaries(from: try await office.events()).first)
        #expect(summary.ok)
        #expect(summary.text == "## pamela\n- **Urgente**: cambiar el logo (Lina)")

        // En seco: lo escribe en pantalla y no toca el log.
        try office.answer(text: "Prueba en seco")
        let dry = try office.coord("daily --dry-run")
        #expect(dry.stdout == "Prueba en seco\n")
        #expect(WorkSummaryFold.summaries(from: try await office.events()).first?.text == "## pamela\n- **Urgente**: cambiar el logo (Lina)")
        let calls = office.calls

        // Ya hecho hoy: no se repite (salvo a la fuerza).
        try office.coord("daily")
        #expect(office.calls == calls)
        try office.coord("daily --force")
        #expect(office.calls == calls + 1)

        // Lo que la oficina dio hoy por resuelto sale en el resumen, sin sus seguimientos.
        try await office.append([WorkEvent(task: logo.task, kind: .proposalResolved, by: reception,
                                           data: ["reason": .string("Dijo que ya está")])])
        try office.coord("daily --dry-run")
        let input = office.text("claude-prompt.txt")
        #expect(input.contains(#""resueltas_hoy":[{"titulo":"Cambiar el logo","proyecto":"pamela","motivo":"Dijo que ya está"}]"#))
    }
}
