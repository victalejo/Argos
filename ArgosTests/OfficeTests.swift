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

    static let hasJQ = FileManager.default.isExecutableFile(atPath: "/usr/bin/jq")
    static let hasPython = FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")

    let pamela = WorkTask.ProjectRef(id: UUID(uuidString: "B79DF7D0-DF6C-41B6-8C74-B06ED45CA2F0")!,
                                             node: "dev-pro", name: "pamela")
    let other = WorkTask.ProjectRef(id: UUID(uuidString: "0C8E2A4B-1111-4222-8333-944455556666")!,
                                            node: "vic", name: "otro")

    // MARK: - Fuentes

    @Test("Las fuentes conservan lo desconocido y un chat puede escuchar para varios proyectos")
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

        // Elegir el grupo para pamela no lo quita del otro proyecto: escucha para los dos, el
        // primero sigue siendo el principal.
        sources.set(project: pamela, about: "  Clínica dental: web y citas  \n",
                    chats: [WhatsAppChat(id: "1@g.us", name: "Grupo", isGroup: true)])
        #expect(sources.chats(for: pamela.id).map(\.id) == ["1@g.us"])
        #expect(sources.chats(for: other.id).map(\.id) == ["1@g.us", "2@c.us"])
        #expect(sources.projects(listening: "1@g.us") == [other.id, pamela.id])

        let reread = OfficeSources(json: try sources.encoded())
        #expect(reread.session == "mi-sesion")
        #expect(reread.projects[pamela.id] == OfficeSources.Project(name: "pamela", node: "dev-pro", about: "Clínica dental: web y citas"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(try sources.encoded().utf8)) as? [String: Any])
        #expect((object["extra"] as? [String: Any])?["keep"] as? Bool == true)
        let whatsapp = try #require(object["whatsapp"] as? [String: Any])
        #expect(whatsapp["poll"] as? Int == 5)
        let chats = try #require(whatsapp["chats"] as? [[String: Any]])
        let group = try #require(chats.first { $0["id"] as? String == "1@g.us" })
        #expect(group["mute"] as? Bool == true)
        // Las versiones anteriores leen `project` (el principal); la lista entera va aparte.
        #expect(group["project"] as? String == other.id.uuidString)
        #expect(group["projects"] as? [String] == [other.id.uuidString, pamela.id.uuidString])
        #expect(chats.first { $0["id"] as? String == "2@c.us" }?["projects"] == nil)
        #expect(OfficeSources(json: try sources.encoded()).projects(listening: "1@g.us") == [other.id, pamela.id])
        let projects = try #require(object["projects"] as? [String: Any])
        #expect((projects[other.id.uuidString] as? [String: Any])?["color"] as? String == "red")

        // Sin chats ni descripción, el proyecto desaparece; el grupo sigue en el otro.
        sources.set(project: pamela, about: " ", chats: [])
        #expect(sources.projects[pamela.id] == nil)
        #expect(sources.chats(for: pamela.id).isEmpty)
        #expect(sources.projects(listening: "1@g.us") == [other.id])
        let single = try #require(try JSONSerialization.jsonObject(with: Data(try sources.encoded().utf8)) as? [String: Any])
        let singleChats = try #require((single["whatsapp"] as? [String: Any])?["chats"] as? [[String: Any]])
        #expect(singleChats.first { $0["id"] as? String == "1@g.us" }?["projects"] == nil)
    }

    @Test("«project» manda: si una versión anterior movió el chat, la lista vieja no vale")
    func sourcesFromOlderWriter() {
        let json = """
        {"whatsapp": {"chats": [
           {"id": "1@g.us", "name": "Grupo", "project": "\(pamela.id.uuidString)",
            "projects": ["\(other.id.uuidString)", "no-es-uuid", "\(pamela.id.uuidString)"]},
           {"id": "2@g.us", "name": "Movido", "project": "\(pamela.id.uuidString)", "projects": ["\(other.id.uuidString)"]},
           {"id": "1@g.us", "name": "Repetido", "project": "\(other.id.uuidString)"},
           {"id": "3@g.us", "name": "Lista rota", "project": "\(other.id.uuidString)", "projects": "no-es-lista"}]}}
        """
        let sources = OfficeSources(json: json)
        // El principal va primero y los demás siguen en su orden; un chat repetido suma.
        #expect(sources.projects(listening: "1@g.us") == [pamela.id, other.id])
        #expect(sources.chats.filter { $0.id == "1@g.us" }.count == 1)
        // La lista ya no tiene el principal: lo movió quien solo entiende `project`.
        #expect(sources.projects(listening: "2@g.us") == [pamela.id])
        #expect(sources.projects(listening: "3@g.us") == [other.id])
    }

    @Test("El correo de un proyecto solo guarda direcciones, dominios y etiquetas limpias")
    func mailRules() throws {
        let senders = OfficeMailRules.senders("Lina <Lina@Clinica.com>, @clinica.com\nproveedor.co; mal@  a@b \"x\"@y.com lina@clinica.com")
        #expect(senders.valid == ["lina@clinica.com", "@clinica.com", "@proveedor.co"])
        #expect(senders.invalid == ["Lina", "mal@", "a@b", "\"x\"@y.com"])
        let many = (1...60).map { "p\($0)@cliente.com" }.joined(separator: ",")
        #expect(OfficeMailRules.senders(many).valid.count == OfficeMailRules.sendersLimit)

        let long = String(repeating: "x", count: 101)
        let labels = OfficeMailRules.labels("Clientes/Pamela, Facturas 2026\n  ,Mal\"a, Facturas 2026,\(long)")
        #expect(labels.valid == ["Clientes/Pamela", "Facturas 2026"])
        #expect(labels.invalid == ["Mal\"a", String(long.prefix(80))])

        // Lo leído pasa por las mismas reglas y se conserva lo desconocido del correo.
        var sources = OfficeSources(json: """
        {"v": 1, "projects": {"\(other.id.uuidString)": {"name": "otro", "node": "vic", "about": "",
          "mail": {"senders": ["A@B.com", "malo", 3], "labels": ["X", "Mal\\"a"], "keep": 1}}}}
        """)
        #expect(sources.projects[other.id]?.mail == OfficeSources.Mail(senders: ["a@b.com"], labels: ["X"]))
        // Solo con correo, el proyecto existe; sin nada, desaparece.
        sources.set(project: pamela, about: "", chats: [], mail: OfficeSources.Mail(senders: ["@clinica.com"]))
        #expect(sources.projects[pamela.id]?.mail.senders == ["@clinica.com"])
        sources.set(project: other, about: "", chats: [], mail: OfficeSources.Mail(senders: ["a@b.com"], labels: ["Y"]))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(try sources.encoded().utf8)) as? [String: Any])
        let projects = try #require(object["projects"] as? [String: Any])
        let mail = try #require((projects[other.id.uuidString] as? [String: Any])?["mail"] as? [String: Any])
        #expect(mail["keep"] as? Int == 1)
        #expect(mail["labels"] as? [String] == ["Y"])
        #expect(OfficeSources(json: try sources.encoded()).projects[pamela.id]?.mail == OfficeSources.Mail(senders: ["@clinica.com"]))
        sources.set(project: pamela, about: "", chats: [], mail: OfficeSources.Mail())
        #expect(sources.projects[pamela.id] == nil)
    }

    @MainActor
    @Test("La hoja de fuentes edita el correo y avisa de lo que no guardará")
    func sourcesModelMail() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let transport = LocalWorkTransport(home: home)
        let model = OfficeSourcesModel(project: pamela, transport: transport)
        await model.load()
        #expect(model.phase == .ready)
        #expect(!model.hasChanges)

        model.sendersText = "@clinica.com, Lina@Clinica.com, nada"
        model.labelsText = "Clientes/Pamela"
        #expect(model.hasChanges)
        #expect(model.invalidMail == ["nada"])
        #expect(await model.save())
        #expect(!model.hasChanges)

        let reread = OfficeSourcesModel(project: pamela, transport: transport)
        await reread.load()
        #expect(reread.sendersText == "@clinica.com, lina@clinica.com")
        #expect(reread.labelsText == "Clientes/Pamela")
        #expect(reread.about.isEmpty)
        #expect(reread.mail == OfficeSources.Mail(senders: ["@clinica.com", "lina@clinica.com"], labels: ["Clientes/Pamela"]))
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
            for command in [OfficeReception.fetchInstallCommand, OfficeReception.roundInstallCommand, OfficeCoordination.installCommand,
                            OfficeMail.installCommand, OfficeMeet.installCommand, OfficeCommunication.installCommand] {
                let result = try LocalShell.run("ARGOS_OFFICE_CRONTAB=\(ShellQuoting.singleQuoted(crontab.path)) \(command)", home: home)
                #expect(result.exitCode == 0, "\(result.stderr)")
                #expect(result.stdout.contains("ARGOS_OFFICE_INSTALLED"))
            }
        }
        let table = try String(contentsOf: home.appendingPathComponent("crontab"), encoding: .utf8)
        #expect(table.components(separatedBy: "# argos-office-fetch").count == 2)
        #expect(table.components(separatedBy: "# argos-office-round").count == 2)
        #expect(table.components(separatedBy: "# argos-office-coord").count == 2)
        #expect(table.components(separatedBy: "# argos-office-gmail").count == 2)
        #expect(table.components(separatedBy: "# argos-office-meet").count == 2)
        #expect(table.contains("3,23,43 * * * * sh \"$HOME/\(OfficeMeetScript.installedRelativePath)\" > /dev/null 2>&1 # argos-office-meet"))
        #expect(table.components(separatedBy: "# argos-office-reply").count == 2)
        #expect(table.components(separatedBy: "# argos-office-auto").count == 2)
        #expect(table.components(separatedBy: "# argos-office-notify").count == 2)
        #expect(table.contains("1,6,11,16,21,26,31,36,41,46,51,56 * * * * python3 \"$HOME/\(OfficeFetchScript.installedRelativePath)\" notify > /dev/null 2>&1 # argos-office-notify"))
        #expect(table.contains("4,9,14,19,24,29,34,39,44,49,54,59 * * * * python3 \"$HOME/\(OfficeFetchScript.installedRelativePath)\" auto > /dev/null 2>&1 # argos-office-auto"))
        #expect(table.contains("other job"))
        for (path, mode) in [(OfficeFetchScript.installedRelativePath, 0o700), (OfficeRoundScript.installedRelativePath, 0o700),
                             ("\(OfficeReception.directory)/prompts/reception.md", 0o600),
                             ("\(OfficeReception.directory)/schemas/reception.json", 0o600),
                             (OfficeMailScript.installedRelativePath, 0o700),
                             ("\(OfficeReception.directory)/prompts/gmail.md", 0o600),
                             (OfficeMeetScript.installedRelativePath, 0o700),
                             ("\(OfficeReception.directory)/prompts/meet-list.md", 0o600),
                             ("\(OfficeReception.directory)/prompts/meet-read.md", 0o600),
                             ("\(OfficeReception.directory)/schemas/meet-read.json", 0o600),
                             (OfficeReplyScript.installedRelativePath, 0o700),
                             ("\(OfficeReception.directory)/prompts/reply.md", 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: home.appendingPathComponent(path).path)
            #expect(attributes[.posixPermissions] as? Int == mode, "\(path)")
        }
        let prompt = try String(contentsOf: home.appendingPathComponent("\(OfficeReception.directory)/prompts/reception.md"), encoding: .utf8)
        #expect(prompt == OfficeReception.prompt)
        #expect((try? JSONSerialization.jsonObject(with: Data(OfficeReception.schema.utf8))) != nil)
        for schema in [OfficeMail.schema, OfficeMail.accountsSchema, OfficeCoordination.dedupeSchema, OfficeCoordination.followupsSchema,
                       OfficeCommunication.schema, OfficeMeet.listSchema, OfficeMeet.readSchema, OfficeMeet.accountsSchema] {
            #expect((try? JSONSerialization.jsonObject(with: Data(schema.utf8))) != nil)
        }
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
        sources.set(project: pamela, about: "Clínica", chats: [WhatsAppChat(id: "1@g.us", name: "Grupo", isGroup: true)],
                    mail: OfficeSources.Mail(senders: ["@clinica.com"], labels: ["Clientes/Pamela"]))
        sources.set(project: other, about: "Solo WhatsApp", chats: [WhatsAppChat(id: "2@g.us", name: "Otro", isGroup: true)])
        let file = home.appendingPathComponent(OfficeSources.relativePath)
        try sources.encoded().write(to: file, atomically: true, encoding: .utf8)
        // Sin docker en el PATH de los tests: falla, lo dice y no escribe ningún lote.
        let failed = try LocalShell.run("\(run) fetch", home: home)
        #expect(failed.exitCode == 1)
        let failedStatus = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: status)) as? [String: Any])
        #expect(failedStatus["ok"] as? Bool == false)
        #expect(failedStatus["chats"] as? Int == 2)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: inbox.path))?.contains { $0.hasPrefix("wa-") } != true)
        #expect(try LocalShell.run("\(run) nada", home: home).exitCode == 64)

        // El correo de cada proyecto queda para la oficina aunque WAHA falle (sin los chats).
        let mailSources = home.appendingPathComponent("shared/mail-sources.json")
        let exported = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: mailSources)) as? [String: Any])
        let exportedProjects = try #require(exported["projects"] as? [String: [String: Any]])
        #expect(Array(exportedProjects.keys) == [pamela.id.uuidString])
        let entry = try #require(exportedProjects[pamela.id.uuidString])
        #expect(entry["about"] as? String == "Clínica")
        #expect((entry["mail"] as? [String: Any])?["senders"] as? [String] == ["@clinica.com"])
        #expect((entry["mail"] as? [String: Any])?["labels"] as? [String] == ["Clientes/Pamela"])
        #expect(try FileManager.default.attributesOfItem(atPath: mailSources.path)[.posixPermissions] as? Int == 0o640)

        sources.set(project: pamela, about: "Clínica", chats: [WhatsAppChat(id: "1@g.us", name: "Grupo", isGroup: true)])
        try sources.encoded().write(to: file, atomically: true, encoding: .utf8)
        #expect(try LocalShell.run("\(run) export-mail", home: home).exitCode == 0)
        let emptied = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: mailSources)) as? [String: Any])
        #expect((emptied["projects"] as? [String: Any])?.isEmpty == true)
    }

    // MARK: - Ronda de la Recepción

    /// Un `$HOME` de la oficina con `argos-work`, la ronda instalada, una bandeja y los
    /// simulados de `claude` (responde `claude-out.json` y guarda lo que recibió) y
    /// `argos-secret` (con `locked` presente responde como una bóveda bloqueada).
    final class Office {
        let home: URL
        let inbox: URL

        init() throws {
            home = try LocalShell.makeTemporaryDirectory()
            inbox = home.appendingPathComponent("inbox")
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let work = try LocalShell.run(WorkScript.installCommand, home: home)
            #expect(work.exitCode == 0, "\(work.stderr)")
            let crontab = try OfficeTests.fakeCrontab(in: home)
            for command in [OfficeReception.roundInstallCommand, OfficeCoordination.installCommand, OfficeMail.installCommand,
                            OfficeMeet.installCommand, OfficeCommunication.installCommand] {
                let installed = try LocalShell.run("ARGOS_OFFICE_CRONTAB=\(ShellQuoting.singleQuoted(crontab.path)) \(command)", home: home)
                #expect(installed.exitCode == 0, "\(installed.stderr)")
            }
            let claude = home.appendingPathComponent("fake-claude")
            try """
            #!/bin/sh
            [ "$1" = mcp ] && { cat "$HOME/mcp-list.txt" 2>/dev/null; exit 0; }
            [ -f "$HOME/fake-send.sh" ] && exec sh "$HOME/fake-send.sh" "$@"
            # Cada paso (sus instrucciones) puede tener su respuesta: claude-out-<instrucciones>.json.
            step=
            prev=
            for a in "$@"; do [ "$prev" = --system-prompt-file ] && step=$(basename "$a" .md); prev=$a; done
            printf '%s\\n' "$@" > "$HOME/claude-args.txt"
            cat > "$HOME/claude-prompt.txt"
            echo x >> "$HOME/claude-calls"
            if [ -n "$step" ]; then
              cp "$HOME/claude-args.txt" "$HOME/claude-args-$step.txt"
              cp "$HOME/claude-prompt.txt" "$HOME/claude-prompt-$step.txt"
              { pwd; ls -A; } > "$HOME/claude-cwd-$step.txt"
              [ -f "$HOME/claude-out-$step.json" ] && exec cat "$HOME/claude-out-$step.json"
            fi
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

        /// La bandeja propia de la oficina (lotes de Gmail).
        var mailbox: URL { home.appendingPathComponent("\(OfficeReception.directory)/inbox") }

        func mailBatch(_ name: String, projects: [String: Any], messages: [[String: Any]]) throws {
            try FileManager.default.createDirectory(at: mailbox, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: ["source": "gmail", "projects": projects, "messages": messages])
            try data.write(to: mailbox.appendingPathComponent(name))
        }

        func answer(structured: [String: Any]) throws {
            let out: [String: Any] = ["type": "result", "total_cost_usd": 0.05, "num_turns": 3, "structured_output": structured]
            try JSONSerialization.data(withJSONObject: out).write(to: home.appendingPathComponent("claude-out.json"))
        }

        @discardableResult
        func gmail(_ arguments: String = "") throws -> LocalShell.Result {
            try LocalShell.run("sh \"$HOME/\(OfficeMailScript.installedRelativePath)\" \(arguments)", home: home)
        }

        var gmailStatus: [String: Any]? {
            let url = home.appendingPathComponent("\(OfficeReception.directory)/state/gmail-status.json")
            return (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }

        var args: [String] {
            text("claude-args.txt").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        }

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

    /// Sin `project`, como respondía la Recepción antes de elegir proyecto: vale el del mensaje.
    private func proposal(_ title: String, ids: [String], kind: String = "task", followupOf: String? = nil,
                          requestedBy: String = "Lina", urgency: String = "normal", due: String? = nil,
                          project: String? = nil, unsure: Bool = false) -> [String: Any] {
        var out: [String: Any] = [
            "kind": kind, "title": title, "detail": "Detalle de \(title)", "requested_by": requestedBy, "urgency": urgency,
            "confidence": 0.8, "message_ids": ids, "followup_of": followupOf ?? NSNull(), "due": due ?? NSNull(),
            "suggested_reply": "Recibido, lo reviso."]
        if let project {
            out["project"] = project
            out["project_unsure"] = unsure
        }
        return out
    }

    @Test("Con un chat de varios proyectos la recepción elige el de cada propuesta; si duda, queda por confirmar",
          .enabled(if: OfficeTests.hasJQ))
    func roundPicksProject() async throws {
        let office = try Office()
        // Algo abierto del otro proyecto: el dueño dice en el grupo compartido que ya está.
        let open = WorkEvent(task: ULID(date: Date()), kind: .proposalCreated, by: WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp"),
                             data: ["title": .string("Subir el catálogo"), "kind": .string("task"), "project": WorkTaskActions.value(other)])
        try await office.append([open])
        let openID = try #require(open.task)
        let both: [String: Any] = [
            pamela.id.uuidString: ["name": "pamela", "node": "dev-pro", "about": "Clínica dental: web y citas"],
            other.id.uuidString: ["name": "otro", "node": "vic", "about": "Tienda del otro"],
        ]
        var shared = message("m1", "Cambien el logo de la clínica y suban los precios de la tienda")
        shared["projects"] = [pamela.id.uuidString, other.id.uuidString]
        var done = message("m3", "Ya subí el catálogo de la tienda", sender: "yo", fromMe: true)
        done["projects"] = [pamela.id.uuidString, other.id.uuidString]
        try office.batch("wa-20261216T210000Z.json", projects: both, messages: [shared, message("m2", "¿Y lo de las citas?"), done])
        // El mismo correo en dos lotes con proyectos distintos va una vez, con los dos.
        var mail = message("gm:abc123", "Revisen la factura de la tienda", sender: "Ana")
        mail["chat_id"] = "gm:hilo1"
        try office.mailBatch("gm-20261216T210500Z.json", projects: both, messages: [mail])
        mail["project"] = other.id.uuidString
        try office.mailBatch("gm-20261216T210600Z.json", projects: both, messages: [mail])
        try office.answer([
            proposal("Cambiar el logo de la clínica", ids: ["m1"], project: pamela.id.uuidString.lowercased()),
            proposal("Subir los precios de la tienda", ids: ["m1"], project: other.id.uuidString),
            proposal("Algo que no se sabe de quién es", ids: ["m1"], project: other.id.uuidString, unsure: true),
            proposal("Proyecto inventado", ids: ["m1"], project: UUID().uuidString),
            proposal("Revisar lo de las citas", ids: ["m2"], project: other.id.uuidString, unsure: true),
            proposal("Revisar la factura", ids: ["gm:abc123"], project: other.id.uuidString),
        ], resolved: [["id": openID.string, "message_ids": ["m3"], "reason": "Dijo que ya está", "confidence": 0.95]])
        let result = try office.round()
        #expect(result.exitCode == 0, "\(result.stderr)")

        let proposals = WorkProposalFold.proposals(from: try await office.events())
        func find(_ title: String) throws -> WorkProposal { try #require(proposals.first { $0.title == title }) }
        #expect(try find("Cambiar el logo de la clínica").project == pamela)
        #expect(try find("Cambiar el logo de la clínica").projectUnsure == false)
        #expect(try find("Subir los precios de la tienda").project == other)
        #expect(try find("Subir los precios de la tienda").projectUnsure == false)
        #expect(try find("Algo que no se sabe de quién es").project == other)
        #expect(try find("Algo que no se sabe de quién es").projectUnsure == true)
        // Un proyecto que no es de sus mensajes no vale: el principal, por confirmar.
        #expect(try find("Proyecto inventado").project == pamela)
        #expect(try find("Proyecto inventado").projectUnsure == true)
        // Con un solo proyecto posible no hay nada que confirmar.
        #expect(try find("Revisar lo de las citas").project == pamela)
        #expect(try find("Revisar lo de las citas").projectUnsure == false)
        #expect(try find("Revisar la factura").project == other)

        // El modelo ve los proyectos posibles de cada mensaje y la descripción de todos.
        let prompt = office.text("claude-prompt.txt")
        #expect(prompt.contains("Tienda del otro"))
        #expect(prompt.contains(other.id.uuidString))
        #expect(prompt.components(separatedBy: "gm:abc123").count == 2, "el correo repetido va una vez")
        #expect(prompt.contains(#""proyecto": "\#(other.id.uuidString)""#), "lo abierto dice de qué proyecto es")
        // Se resuelve con un mensaje del grupo compartido, aunque el principal sea otro proyecto.
        let events = try await office.events()
        #expect(events.contains { $0.kind == .proposalResolved && $0.task == openID })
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
        let logo = try #require(proposals.first)
        #expect(logo.title == "Cambiar el logo de la web")
        #expect(logo.kind == .task)
        #expect(logo.project == pamela)
        #expect(logo.priority == .high)
        #expect(logo.due == WorkTask.Due(day: "2026-12-18", time: nil, zone: "America/Bogota"))
        #expect(logo.source == WorkTask.Source(kind: "whatsapp", ref: "m1", from: "Lina",
                                                quote: "Hola, ¿pueden cambiar el logo de la web?\nEs urgente para el viernes",
                                                chat: "Equipo pamela", chatID: "1@g.us"))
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

    @Test("Un seguimiento se une a lo abierto y los mensajes del dueño nunca crean propuestas",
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
            message("m5", "App 1.0.1 subida a las tiendas. Falta pasarla a producción", sender: "yo", fromMe: true),
            message("m6", "Porfa, ¿puedes cambiar también el color del botón?"),
        ])
        // El modelo se equivoca a propósito: propuestas que solo citan al dueño (un compromiso, un
        // aviso suyo o un seguimiento) y una que cita primero al dueño y luego a quien lo pide.
        try office.answer([
            proposal("Responder cómo va el logo", ids: ["m3"], kind: "followup", followupOf: openID.string),
            proposal("Enviar la propuesta de precios", ids: ["m4"], requestedBy: "yo"),
            proposal("Pasar la app a producción", ids: ["m5"], requestedBy: "yo"),
            proposal("Seguir con la app", ids: ["m5"], kind: "followup", followupOf: openID.string, requestedBy: "yo"),
            proposal("Cambiar el color del botón", ids: ["m4", "m6"], requestedBy: "yo"),
        ])
        let result = try office.round()
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(office.text("claude-prompt.txt").contains(openID.string))

        let proposals = WorkProposalFold.proposals(from: try await office.events())
        let followup = try #require(proposals.first { $0.title == "Responder cómo va el logo" })
        #expect(followup.kind == .followup)
        #expect(followup.followupOf == openID)
        // Lo que solo se apoya en mensajes del dueño no llega a la Bandeja: muchos los escribe
        // Argos en su nombre, y la oficina se alimentaría de sí misma.
        #expect(!proposals.contains { ["Enviar la propuesta de precios", "Pasar la app a producción", "Seguir con la app"].contains($0.title) })
        // Con un mensaje de otra persona sí, y el chat, la cita y quien lo pide salen de ese.
        let asked = try #require(proposals.first { $0.title == "Cambiar el color del botón" })
        #expect(asked.source?.ref == "m6")
        #expect(asked.source?.quote == "Porfa, ¿puedes cambiar también el color del botón?")
        #expect(asked.source?.from == "Lina")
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

    // MARK: - Lectura de Gmail

    @Test("La lectura de Gmail solo lee, valida lo que copia el modelo y no repite correos",
          .enabled(if: OfficeTests.hasJQ))
    func gmailReads() async throws {
        let office = try Office()
        // Sin correo en las fuentes no llama a Claude.
        #expect(try office.gmail().exitCode == 0)
        #expect(office.calls == 0)
        #expect(office.gmailStatus?["state"] as? String == "idle")

        let sources: [String: Any] = ["v": 1, "projects": [
            pamela.id.uuidString: ["name": "pamela", "node": "dev-pro", "about": "Clínica dental",
                                   "mail": ["senders": ["@clinica.com", "Lina@Clinica.com", "x) OR in:anywhere"],
                                            "labels": ["Clientes/Pamela"]]],
            other.id.uuidString: ["name": "otro", "node": "vic", "about": "", "mail": ["senders": [], "labels": []]],
        ]]
        try JSONSerialization.data(withJSONObject: sources).write(to: office.home.appendingPathComponent("mail-sources.json"))
        let servers = ["claude.ai Gmail", "claude.ai Gmail a1b2c3d4", "claude.ai WhatsApp", "claude.ai Google Drive e5f6a7b8"]
        try JSONSerialization.data(withJSONObject: ["claudeAiMcpEverConnected": servers])
            .write(to: office.home.appendingPathComponent(".claude.json"))
        try """
        Checking MCP server health...

        claude.ai Gmail: https://gmail.example/mcp (HTTP) - ✓ Connected
        plugin:small-business:shopify: https://shop.example/mcp (HTTP) - ✓ Connected
        claude.ai Slack: https://slack.example/mcp (HTTP) - ! Needs authentication

        """.write(to: office.home.appendingPathComponent("mcp-list.txt"), atomically: true, encoding: .utf8)

        // Dirección de cada buzón: solo prefijos de Gmail que existen y direcciones válidas.
        try office.answer(structured: ["accounts": [
            ["prefix": "mcp__claude_ai_Gmail", "address": "Owner@Example.com"],
            ["prefix": "mcp__claude_ai_Gmail_a1b2c3d4", "address": "otra@example.com"],
            ["prefix": "mcp__claude_ai_WhatsApp", "address": "x@example.com"],
            ["prefix": "mcp__claude_ai_Gmail_deadbeef", "address": "y@example.com"],
            ["prefix": "mcp__claude_ai_Gmail", "address": "no es correo"],
        ]])
        let accounts = try office.gmail("accounts")
        #expect(accounts.exitCode == 0, "\(accounts.stderr)")
        let known = try #require(try JSONSerialization.jsonObject(with: Data(accounts.stdout.utf8)) as? [String: String])
        #expect(known == ["mcp__claude_ai_Gmail": "owner@example.com", "mcp__claude_ai_Gmail_a1b2c3d4": "otra@example.com"])
        #expect(office.calls == 1)

        let now = Date()
        func date(_ offset: TimeInterval) -> String {
            ISO8601DateFormatter().string(from: now.addingTimeInterval(offset))
        }
        func mail(_ id: String, account: String = "mcp__claude_ai_Gmail", project: String? = nil, from: String,
                  text: String = "¿Pueden cambiar el logo?", at offset: TimeInterval = -120) -> [String: Any] {
            ["account": account, "project": project ?? pamela.id.uuidString.lowercased(), "message_id": id, "thread_id": "thr000001",
             "date": date(offset), "from": from, "subject": "Cambio de logo", "text": text]
        }
        try office.answer(structured: ["note": "prueba", "messages": [
            mail("msg000001", from: "Lina Pérez <lina@clinica.com>"),
            mail("msg000002", account: "mcp__claude_ai_Gmail_a1b2c3d4", from: "\"Dueño\" <OWNER@example.com>", text: "Ya quedó el logo"),
            mail("msg000003", from: "Falso <owner@example.com.evil.com>"),
            mail("msg000004", account: "mcp__claude_ai_WhatsApp", from: "a@b.com"),
            mail("msg000005", project: other.id.uuidString.replacingOccurrences(of: "0", with: "1"), from: "a@b.com"),
            mail("x", from: "a@b.com"),
            mail("msg000006", from: "a@b.com", at: -3 * 86_400),
            mail("msg000007", from: "a@b.com", text: " \n "),
            mail("msg000001", from: "Lina Pérez <lina@clinica.com>"),
        ]])
        // La prueba en seco solo cuenta: ni lote, ni vistos, ni cursor.
        let dry = try office.gmail("dry-run")
        #expect(dry.exitCode == 0, "\(dry.stderr)")
        #expect(dry.stdout == "ARGOS_OFFICE_GMAIL_DRY 3 6\n\(pamela.id.uuidString) 3\n")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: office.mailbox.path))?.contains { $0.hasPrefix("gm-") } != true)
        #expect(office.calls == 2)

        let run = try office.gmail()
        #expect(run.exitCode == 0, "\(run.stderr)")
        #expect(office.calls == 3)

        // Solo lectura: lista permitida de búsqueda y lectura, el resto denegado, con la suscripción.
        let args = office.args
        #expect(!args.contains("--bare"))
        #expect(args.firstIndex(of: "--permission-mode").map { args[$0 + 1] } == "dontAsk")
        #expect(args.firstIndex(of: "--tools").map { args[$0 + 1] } == "")
        #expect(args.firstIndex(of: "--model").map { args[$0 + 1] } == "claude-sonnet-5-5")
        for tool in ["mcp__claude_ai_Gmail__search_threads", "mcp__claude_ai_Gmail__get_thread",
                     "mcp__claude_ai_Gmail_a1b2c3d4__search_threads", "mcp__claude_ai_Gmail_a1b2c3d4__get_thread",
                     "mcp__claude_ai_WhatsApp", "mcp__claude_ai_Google_Drive_e5f6a7b8", "mcp__plugin_small-business_shopify",
                     "mcp__claude_ai_Slack", "mcp__claude_ai_Gmail__send_message", "mcp__claude_ai_Gmail_a1b2c3d4__trash_thread"] {
            #expect(args.contains(tool), "\(tool)")
        }
        #expect(!args.contains("mcp__claude_ai_Gmail"))
        #expect(!args.contains("mcp__claude_ai_Gmail__get_message"))
        let allowed = try #require(args.firstIndex(of: "--allowedTools"))
        let denied = try #require(args.firstIndex(of: "--disallowedTools"))
        #expect(args[(allowed + 1)..<denied].allSatisfy { $0.hasSuffix("__search_threads") || $0.hasSuffix("__get_thread") })

        // La búsqueda la arma el script con lo validado; lo raro de las fuentes no entra.
        let prompt = office.text("claude-prompt.txt")
        #expect(prompt.contains("from:(@clinica.com OR lina@clinica.com) OR to:(@clinica.com OR lina@clinica.com)"))
        #expect(prompt.contains("label:clientes-pamela"))
        #expect(!prompt.contains("anywhere"))
        #expect(!prompt.contains("otro"))

        let batches = try FileManager.default.contentsOfDirectory(atPath: office.mailbox.path).filter { $0.hasPrefix("gm-") }
        #expect(batches.count == 1)
        let batchURL = office.mailbox.appendingPathComponent(try #require(batches.first))
        let batch = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: batchURL)) as? [String: Any])
        #expect(batch["source"] as? String == "gmail")
        let batchProjects = try #require(batch["projects"] as? [String: [String: Any]])
        #expect(batchProjects[pamela.id.uuidString]?["about"] as? String == "Clínica dental")
        #expect(batchProjects[pamela.id.uuidString]?["mail"] == nil)
        let messages = try #require(batch["messages"] as? [[String: Any]])
        #expect(messages.compactMap { $0["id"] as? String }.sorted() == ["gm:msg000001", "gm:msg000002", "gm:msg000003"])
        let lina = try #require(messages.first { $0["id"] as? String == "gm:msg000001" })
        #expect(lina["from_me"] as? Bool == false)
        #expect(lina["sender"] as? String == "Lina Pérez")
        #expect(lina["chat"] as? String == "Cambio de logo")
        #expect(lina["chat_id"] as? String == "gm:thr000001")
        #expect(lina["project"] as? String == pamela.id.uuidString)
        #expect(lina["account"] as? String == "owner@example.com")
        let mine = try #require(messages.first { $0["id"] as? String == "gm:msg000002" })
        #expect(mine["from_me"] as? Bool == true)
        #expect(mine["sender"] as? String == "yo")
        #expect(messages.first { $0["id"] as? String == "gm:msg000003" }?["from_me"] as? Bool == false)
        let status = try #require(office.gmailStatus?["message"] as? String)
        #expect(status.hasPrefix("3 correos nuevos de 2 buzones"))
        #expect(status.hasSuffix("6 descartados"))

        // Antes de tiempo no vuelve a leer; cuando toca, lo ya visto no forma otro lote.
        try office.gmail()
        #expect(office.calls == 3)
        try office.setting("OFFICE_GMAIL_EVERY_MINUTES=0")
        #expect(try office.gmail().exitCode == 0)
        #expect(office.calls == 4)
        #expect(try FileManager.default.contentsOfDirectory(atPath: office.mailbox.path).filter { $0.hasPrefix("gm-") }.count == 1)
        #expect(office.text("claude-prompt.txt").contains("after:"))

        // Una respuesta rota o una sesión caducada quedan dichas, sin lote.
        try "no es json".write(to: office.home.appendingPathComponent("claude-out.json"), atomically: true, encoding: .utf8)
        #expect(try office.gmail().exitCode == 1)
        #expect(office.gmailStatus?["state"] as? String == "error")
        try "Invalid API key · Please run /login".write(to: office.home.appendingPathComponent("claude-out.json"),
                                                         atomically: true, encoding: .utf8)
        #expect(try office.gmail().exitCode == 1)
        #expect(office.gmailStatus?["state"] as? String == "login")
        #expect(try FileManager.default.contentsOfDirectory(atPath: office.mailbox.path).filter { $0.hasPrefix("gm-") }.count == 1)
    }

    @Test("Un correo que encaja en dos proyectos forma un solo mensaje con los dos",
          .enabled(if: OfficeTests.hasJQ))
    func gmailSharedSender() async throws {
        let office = try Office()
        let shared: [String: Any] = ["senders": ["@grupo.example.com"], "labels": []]
        let sources: [String: Any] = ["v": 1, "projects": [
            pamela.id.uuidString: ["name": "pamela", "node": "dev-pro", "about": "Clínica", "mail": shared],
            other.id.uuidString: ["name": "otro", "node": "vic", "about": "Tienda", "mail": shared],
        ]]
        try JSONSerialization.data(withJSONObject: sources).write(to: office.home.appendingPathComponent("mail-sources.json"))
        try JSONSerialization.data(withJSONObject: ["claudeAiMcpEverConnected": ["claude.ai Gmail"]])
            .write(to: office.home.appendingPathComponent(".claude.json"))
        try "claude.ai Gmail: https://gmail.example/mcp (HTTP) - ✓ Connected\n"
            .write(to: office.home.appendingPathComponent("mcp-list.txt"), atomically: true, encoding: .utf8)
        try office.answer(structured: ["accounts": [["prefix": "mcp__claude_ai_Gmail", "address": "owner@example.com"]]])
        #expect(try office.gmail("accounts").exitCode == 0)

        let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-120))
        func mail(_ project: WorkTask.ProjectRef) -> [String: Any] {
            ["account": "mcp__claude_ai_Gmail", "project": project.id.uuidString.lowercased(), "message_id": "msg000001",
             "thread_id": "thr000001", "date": date, "from": "Ana <ana@grupo.example.com>", "subject": "Dos cosas",
             "text": "Cambien el logo de la clínica y los precios de la tienda"]
        }
        try office.answer(structured: ["note": "prueba", "messages": [mail(pamela), mail(other)]])
        let run = try office.gmail()
        #expect(run.exitCode == 0, "\(run.stderr)")

        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: office.mailbox.path).first { $0.hasPrefix("gm-") })
        let batch = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: office.mailbox.appendingPathComponent(name))) as? [String: Any])
        let messages = try #require(batch["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages.first?["project"] as? String == pamela.id.uuidString)
        #expect(messages.first?["projects"] as? [String] == [pamela.id.uuidString, other.id.uuidString])
        let projects = try #require(batch["projects"] as? [String: Any])
        #expect(Set(projects.keys) == [pamela.id.uuidString, other.id.uuidString])
    }

    @Test("La ronda lee también los lotes de Gmail y firma cada propuesta con su canal",
          .enabled(if: OfficeTests.hasJQ))
    func roundReadsMail() async throws {
        let office = try Office()
        let reception = WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp")
        let open = WorkEvent(task: ULID(date: Date()), kind: .proposalCreated, by: reception,
                             data: ["title": .string("Cambiar el logo"), "kind": .string("task"),
                                    "project": WorkTaskActions.value(pamela)])
        try await office.append([open])
        let openID = try #require(open.task)
        try office.batch("wa-20261216T230000Z.json", projects: projects, messages: [message("m1", "¿Y la factura?")])
        func mail(_ id: String, _ text: String, fromMe: Bool) -> [String: Any] {
            ["id": id, "ts": 1_765_900_100, "chat_id": "gm:thr000001", "chat": "Cambio de logo", "project": pamela.id.uuidString,
             "from_me": fromMe, "sender": fromMe ? "yo" : "Lina Pérez", "text": text, "account": "owner@example.com"]
        }
        try office.mailBatch("gm-20261216T230100Z.json", projects: projects, messages: [
            mail("gm:msg000001", "Necesitamos el menú en inglés", fromMe: false),
            mail("gm:msg000002", "El logo ya está publicado", fromMe: true),
        ])
        try office.answer([
            proposal("Traducir el menú", ids: ["gm:msg000001"], requestedBy: "Lina Pérez"),
            proposal("Enviar la factura", ids: ["m1"]),
        ], resolved: [["id": openID.string, "message_ids": ["gm:msg000002"], "reason": "Lo dijo por correo", "confidence": 0.9]])
        let result = try office.round()
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(office.status?["message"] as? String == "3 mensajes, 2 propuestas, 1 resueltas")
        let prompt = office.text("claude-prompt.txt")
        #expect(prompt.contains(#""source": "gmail""#))
        #expect(prompt.contains(#""source": "whatsapp""#))

        let events = try await office.events()
        let proposals = WorkProposalFold.proposals(from: events)
        let menu = try #require(proposals.first { $0.title == "Traducir el menú" })
        #expect(menu.source == WorkTask.Source(kind: "gmail", ref: "gm:msg000001", from: "Lina Pérez",
                                                quote: "Necesitamos el menú en inglés", chat: "Cambio de logo",
                                                chatID: "gm:thr000001", account: "owner@example.com"))
        #expect(menu.createdBy == WorkEvent.Actor(kind: "office", id: "recepcion-gmail"))
        let invoice = try #require(proposals.first { $0.title == "Enviar la factura" })
        #expect(invoice.source?.kind == "whatsapp")
        #expect(invoice.createdBy == reception)
        let resolved = try #require(events.first { $0.kind == .proposalResolved })
        #expect(resolved.task == openID)
        #expect(resolved.by == WorkEvent.Actor(kind: "office", id: "recepcion-gmail"))

        // Los dos lotes quedan hechos: otra ronda no llama a Claude.
        try office.round()
        #expect(office.calls == 1)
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

    /// `run.finished` que escribe el nodo del proyecto al acabar el encargo de una tarea.
    private func finished(_ task: ULID, summary: String, minutesAgo: Double = 5) -> (WorkEvent, ULID) {
        let when = Date().addingTimeInterval(-minutesAgo * 60)
        let run = ULID(date: when.addingTimeInterval(-600))
        let event = WorkEvent(ts: when, task: task, kind: .runFinished, by: WorkEvent.Actor(kind: "worker", id: "argos-work"),
                              data: ["run": .string(run.string), "encargo": .string("a1b2c3d4e5f6"), "state": .string("done"),
                                     "verdict": .string("doubts"), "summary": .string(summary), "pushed": .bool(false)])
        return (event, run)
    }

    @Test("Coordinación propone lo que un agente dejó pendiente, una vez por ejecución",
          .enabled(if: OfficeTests.hasJQ))
    func coordinationFollowups() async throws {
        let office = try Office()
        let mac = WorkEvent.Actor(kind: "device", id: "mac-test")
        let task = try #require(WorkTaskActions.create(WorkTaskDraft(title: "Arreglar el login", project: pamela), by: mac))
        let taskID = try #require(task.task)
        let open = proposed("Cambiar el logo", project: pamela, minutesAgo: 30)
        let summary = "El login ya acepta mayúsculas.\nQueda pendiente configurar el correo de recuperación en producción."
        let (run, runID) = finished(taskID, summary: summary)
        let (old, _) = finished(taskID, summary: "Algo de hace mucho. Falta todo.", minutesAgo: 8 * 24 * 60)
        try await office.append([task, open, run, old])
        try office.answer(structured: ["pendientes": [
            ["run": runID.string, "titulo": "Configurar el correo de recuperación en producción",
             "detalle": "Hay que poner el servidor de correo real en producción.",
             "cita": "Queda pendiente configurar el correo de recuperación en producción.", "prioridad": "high"],
            ["run": runID.string, "titulo": "Revisar los textos", "detalle": "", "cita": "Esto no está en el resumen", "prioridad": "rara"],
            ["run": runID.string, "titulo": "   ", "detalle": "x", "cita": "", "prioridad": "normal"],
            ["run": "01JFAKEFAKEFAKEFAKEFAKEFAK", "titulo": "De otra ejecución", "detalle": "", "cita": "", "prioridad": "normal"],
        ]])
        let result = try office.coord("followups")
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(office.calls == 1)
        let prompt = office.text("claude-prompt.txt")
        #expect(prompt.contains("correo de recuperación") && prompt.contains("Cambiar el logo"))
        #expect(!prompt.contains("Algo de hace mucho"))
        #expect(office.args.contains("--json-schema"))

        let events = try await office.events()
        let proposals = WorkProposalFold.proposals(from: events).filter { $0.createdBy.id == "coordinacion" }
        let first = try #require(proposals.first { $0.title.hasPrefix("Configurar") })
        #expect(first.project == pamela)
        #expect(first.kind == .task && first.priority == .high)
        #expect(first.detail == "Hay que poner el servidor de correo real en producción.")
        #expect(first.source?.kind == "agent" && first.source?.from == "Claude" && first.source?.chat == "Arreglar el login")
        #expect(first.source?.ref == "\(taskID.string)/\(runID.string)")
        #expect(first.source?.quote == "Queda pendiente configurar el correo de recuperación en producción.")
        let second = try #require(proposals.first { $0.title == "Revisar los textos" })
        #expect(second.source?.quote == nil && second.priority == .normal && second.detail.isEmpty)

        // Esa ejecución ya está vista: no vuelve a preguntar.
        try office.coord("followups")
        #expect(office.calls == 1)

        // Con la bóveda bloqueada no se pierde: la ejecución nueva se procesa al desbloquear.
        let (next, nextID) = finished(taskID, summary: "Todo listo. No queda nada pendiente.", minutesAgo: 1)
        try await office.append([next])
        try Data().write(to: office.home.appendingPathComponent("locked"))
        try office.coord("followups")
        #expect(office.calls == 1)
        try FileManager.default.removeItem(at: office.home.appendingPathComponent("locked"))
        try office.answer(structured: ["pendientes": [[String: Any]]()])
        try office.coord("followups")
        #expect(office.calls == 2)
        #expect(office.text("claude-prompt.txt").contains(nextID.string))
        #expect(WorkProposalFold.proposals(from: try await office.events()).filter { $0.createdBy.id == "coordinacion" }.count == 2)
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
