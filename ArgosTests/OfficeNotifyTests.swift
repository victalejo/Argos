//
//  OfficeNotifyTests.swift
//  ArgosTests
//
//  Avisos del central (`argos-office-fetch notify` y `notify-test`, fase 6e) contra el
//  `argos-work` real y un WAHA y un `docker` simulados en 127.0.0.1: solo al chat de una
//  política firmada por un dispositivo registrado, cada cosa una vez y agrupada, el resumen a
//  su hora. Nada sale del Mac; los números son de mentira.
//

import Foundation
import Testing
@testable import Argos

extension OfficeTests {

    private static let owner = WorkEvent.Actor(kind: "device", id: "mac-test")
    private static let writer = WorkEvent.Actor(kind: "office", id: "comunicacion")

    private func task(_ title: String, project: WorkTask.ProjectRef, chat: String, state: String? = nil,
                      at date: Date) throws -> (ULID, [WorkEvent]) {
        let source = WorkTask.Source(kind: "whatsapp", ref: "false_\(chat)_3EB0ABC_57300@lid", from: "Lina Pérez",
                                     quote: "¿Pueden \(title.lowercased())?", chat: "Equipo", chatID: chat)
        let created = try #require(WorkTaskActions.create(WorkTaskDraft(title: title, project: project, source: source),
                                                          by: Self.owner, now: date))
        let id = try #require(created.task)
        guard let state else { return (id, [created]) }
        return (id, [created, WorkEvent(ts: date.addingTimeInterval(60), task: id, kind: .taskUpdated, by: Self.owner,
                                        data: ["state": .string(state)])])
    }

    private func notify(_ central: Central, at now: Date) async throws -> String {
        let output = try await central.transport.runWorkCommand(
            "ARGOS_OFFICE_NOTIFY_NOW=\(Int(now.timeIntervalSince1970)) python3 \"$HOME/\(OfficeFetchScript.installedRelativePath)\" notify")
        #expect(output.exitCode == 0, "\(output.stderr)")
        return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Una hora cercana a `date` fuera de las ventanas del resumen (8:00 a 11:00 y 19:00 a 22:00 en Colombia).
    private func outsideSummary(_ date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -5 * 3600)!
        var candidate = date
        while [8, 9, 10, 19, 20, 21].contains(calendar.component(.hour, from: candidate)) {
            candidate = candidate.addingTimeInterval(3600)
        }
        return candidate
    }

    private var texts: (Central) -> [(chat: String, text: String)] {
        { central in
            central.requests.compactMap { $0["body"] as? [String: String] }
                .compactMap { body in body["text"].map { (body["chatId"] ?? "", $0) } }
        }
    }

    @Test("El central avisa al chat firmado de lo que te necesita, agrupado y una vez; con el resumen a su hora",
          .enabled(if: OfficeTests.hasPython))
    func centralNotifies() async throws {
        let base = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(base) }
        let central = try Central(chats: ["1@g.us": pamela, "2@g.us": other], inbox: base.appendingPathComponent("inbox"))
        let now = Date()
        let before = now.addingTimeInterval(-2 * 3600)
        #expect(try await notify(central, at: outsideSummary(now)) == "ARGOS_OFFICE_NOTIFY 0 0 0 0")

        let signer = WorkSoftwareSigner.generate()
        let script = WorkReplyTrustKey.registerScript(signer: signer, device: "mac-test", deviceName: "Mac", capability: "cmd_notify")
        let ready = try await central.transport.runWorkCommand("sh -s", input: Data(script.utf8))
        #expect(ready.trimmingCharacters(in: .whitespacesAndNewlines) == "ARGOS_WORK_KEY_READY \(signer.keyID) 1")
        let policy = try WorkNotifyTrust.make(phone: "+57 300 000 0001", summary: true, device: "mac-test",
                                              keyID: signer.keyID, now: before)
        // Firmada por un dispositivo que no está registrado aquí: no vale, aunque sea más nueva.
        let stranger = WorkSoftwareSigner.generate()
        let foreign = try WorkNotifyTrust.make(phone: "+57 300 000 0002", summary: true, device: "otro",
                                               keyID: stranger.keyID, now: before.addingTimeInterval(60))
        // Una respuesta que la oficina envía sola (trust.reply auto) no se avisa.
        let auto = try WorkReplyTrust.make(source: WorkTask.Source(kind: "whatsapp", ref: "false_2@g.us_3EB0ABC_57300@lid",
                                                                   chat: "Equipo", chatID: "2@g.us"),
                                           project: other.id, auto: true, ack: "", device: "mac-test", keyID: signer.keyID, now: before)

        let (done, doneEvents) = try task("Subir la tarifa", project: pamela, chat: "1@g.us", state: "done", at: now.addingTimeInterval(-3600))
        let (blocked, blockedEvents) = try task("Cambiar el logo", project: other, chat: "2@g.us", state: "blocked",
                                                at: now.addingTimeInterval(-3000))
        let (sentAlone, sentAloneEvents) = try task("Otra hecha", project: other, chat: "2@g.us", state: "done",
                                                    at: now.addingTimeInterval(-2900))
        let (_, openEvents) = try task("Revisar el menú", project: pamela, chat: "1@g.us", at: now.addingTimeInterval(-2800))
        let reply = WorkEvent(ts: now.addingTimeInterval(-600), task: done, kind: .replyDrafted, by: Self.writer,
                              data: ["channel": .string("whatsapp"), "text": .string("Texto privado del borrador")])
        let replyAlone = WorkEvent(ts: now.addingTimeInterval(-500), task: sentAlone, kind: .replyDrafted, by: Self.writer,
                                   data: ["channel": .string("whatsapp"), "text": .string("Hecho")])
        let secret = WorkEvent(ts: now.addingTimeInterval(-400), task: ULID(), kind: .other("vault.requested"),
                               by: WorkEvent.Actor(kind: "worker", id: "argos-work"),
                               data: ["request": .string("DB_URL.123"), "name": .string("DB_URL"), "action": .string("exec"),
                                      "project": .string(pamela.id.uuidString)])
        var all = [try WorkTrustSigning.event(policy, signer: signer, by: Self.owner, now: before),
                   try WorkTrustSigning.event(foreign, signer: stranger, by: Self.owner, now: before.addingTimeInterval(60)),
                   try WorkTrustSigning.event(auto, signer: signer, by: Self.owner, now: before)]
        all += doneEvents
        all += blockedEvents
        all += sentAloneEvents
        all += openEvents
        all += [reply, replyAlone, secret]
        try await central.append(all)

        let quiet = outsideSummary(now)
        #expect(try await notify(central, at: quiet) == "ARGOS_OFFICE_NOTIFY 1 3 0 0")
        let first = try #require(texts(central).last)
        #expect(first.chat == "573000000001@c.us")
        #expect(first.text.hasPrefix("*Te necesitan 3 cosas*"))
        #expect(first.text.contains("*Respuesta lista:* Subir la tarifa (pamela)\nhttps://argos.victalejo.dev/a/respuesta/\(done.string)"))
        #expect(first.text.contains("*Bloqueada:* Cambiar el logo (otro)\nhttps://argos.victalejo.dev/a/tarea/\(blocked.string)"))
        #expect(first.text.contains("*Secreto:* DB_URL (pamela)\nhttps://argos.victalejo.dev/a/secreto/dev-pro/DB_URL.123"))
        #expect(!first.text.contains("Texto privado") && !first.text.contains("Otra hecha"))
        // Cada enlace abre su pantalla en la app.
        for link in ["respuesta/\(done.string)", "tarea/\(blocked.string)", "secreto/dev-pro/DB_URL.123"] {
            #expect(ArgosLink(url: URL(string: "https://argos.victalejo.dev/a/" + link)!) != nil)
        }

        // Nada se repite; lo nuevo llega solo.
        #expect(try await notify(central, at: quiet) == "ARGOS_OFFICE_NOTIFY 1 0 0 0")
        let (again, againEvents) = try task("Pagar el dominio", project: pamela, chat: "1@g.us", state: "blocked", at: now)
        try await central.append(againEvents)
        try Data().write(to: central.home.appendingPathComponent("waha-fail"))
        #expect(try await notify(central, at: quiet) == "ARGOS_OFFICE_NOTIFY 1 0 0 1")
        try FileManager.default.removeItem(at: central.home.appendingPathComponent("waha-fail"))
        #expect(try await notify(central, at: quiet) == "ARGOS_OFFICE_NOTIFY 1 1 0 0")
        #expect(try #require(texts(central).last).text.hasPrefix("*Te necesita 1 cosa*\n\n*Bloqueada:* Pagar el dominio (pamela)"))
        #expect(try #require(texts(central).last).text.contains("tarea/\(again.string)"))

        // El resumen de las 8:00, una vez.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -5 * 3600)!
        let morning = try #require(calendar.date(bySettingHour: 8, minute: 6, second: 0, of: now))
        #expect(try await notify(central, at: morning) == "ARGOS_OFFICE_NOTIFY 1 0 1 0")
        let summary = try #require(texts(central).last)
        let weekday = ["domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"][calendar.component(.weekday, from: morning) - 1]
        #expect(summary.text.hasPrefix("*Resumen del \(weekday) \(calendar.component(.day, from: morning))*\n"))
        // Entraron las 5 tareas; se hicieron 2; esperan: 2 bloqueadas, la respuesta por aprobar (no la que sale sola).
        #expect(summary.text.contains("Entraron 5 · se hicieron 2 · vencen hoy 0 · esperan tu respuesta 3"))
        #expect(summary.text.hasSuffix("https://argos.victalejo.dev/a/hoy"))
        #expect(try await notify(central, at: morning.addingTimeInterval(300)) == "ARGOS_OFFICE_NOTIFY 1 0 0 0")

        // La prueba va al mismo chat; quitada la política, nada sale.
        let test = try await central.transport.runWorkCommand(OfficeNotifyCommand.test)
        try OfficeNotifyCommand.checkTest(test.stdout)
        #expect(try #require(texts(central).last).text.hasPrefix("*Argos · avisos*\nListo"))
        try await central.append([WorkTrustSigning.removal(policy, by: Self.owner)])
        #expect(try await notify(central, at: quiet) == "ARGOS_OFFICE_NOTIFY 0 0 0 0")
        #expect(throws: WorkNotifyError.noPolicy) {
            try OfficeNotifyCommand.checkTest(try LocalShell.run(
                "export PATH=\(ShellQuoting.singleQuoted(central.home.path + "/bin")):\"$PATH\"; \(OfficeNotifyCommand.test)",
                home: central.home).stdout)
        }
        #expect(texts(central).allSatisfy { $0.chat == "573000000001@c.us" })
    }

    @Test("Los problemas de la oficina se avisan: la bóveda bloqueada en seguida, un puesto que falla a la tercera",
          .enabled(if: OfficeTests.hasPython))
    func centralNotifiesOfficeTrouble() async throws {
        let base = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(base) }
        let central = try Central(chats: ["1@g.us": pamela], inbox: base.appendingPathComponent("inbox"))
        let signer = WorkSoftwareSigner.generate()
        let script = WorkReplyTrustKey.registerScript(signer: signer, device: "mac-test", deviceName: "Mac", capability: "cmd_notify")
        _ = try await central.transport.runWorkCommand("sh -s", input: Data(script.utf8))
        let now = Date()
        let policy = try WorkNotifyTrust.make(phone: "+57 300 000 0001", summary: false, device: "mac-test",
                                              keyID: signer.keyID, now: now.addingTimeInterval(-60))
        try await central.append([try WorkTrustSigning.event(policy, signer: signer, by: Self.owner, now: now.addingTimeInterval(-60))])
        let status = base.appendingPathComponent("status")
        try FileManager.default.createDirectory(at: status, withIntermediateDirectories: true)
        func post(_ name: String, _ state: String, at minute: Int) throws {
            try #"{"at": "2026-12-18T10:\#(String(format: "%02d", minute)):00Z", "state": "\#(state)", "message": "x"}"#
                .write(to: status.appendingPathComponent("\(name)-status.json"), atomically: true, encoding: .utf8)
        }

        try post("round", "locked", at: 0)
        try post("coord", "error", at: 0)
        #expect(try await notify(central, at: now) == "ARGOS_OFFICE_NOTIFY 1 1 0 0")
        #expect(try #require(texts(central).last).text.contains("*Oficina:* La bóveda de la oficina está bloqueada"))
        #expect(try await notify(central, at: now) == "ARGOS_OFFICE_NOTIFY 1 0 0 0")  // la misma pasada no cuenta otra vez
        try post("coord", "error", at: 15)
        #expect(try await notify(central, at: now) == "ARGOS_OFFICE_NOTIFY 1 0 0 0")
        try post("coord", "error", at: 35)
        #expect(try await notify(central, at: now) == "ARGOS_OFFICE_NOTIFY 1 1 0 0")
        #expect(try #require(texts(central).last).text.contains("*Oficina:* Coordinación falla desde hace varias pasadas."))
        #expect(try #require(texts(central).last).text.contains("https://argos.victalejo.dev/a/oficina"))

        // Se arregla y vuelve a pasar: se avisa otra vez.
        try post("round", "ok", at: 40)
        #expect(try await notify(central, at: now) == "ARGOS_OFFICE_NOTIFY 1 0 0 0")
        try post("round", "locked", at: 45)
        #expect(try await notify(central, at: now) == "ARGOS_OFFICE_NOTIFY 1 1 0 0")
    }

    @Test("argos-work anota cada secreto pedido una vez, con su proyecto y sin valores", .enabled(if: OfficeTests.hasPython))
    func nodeReportsSecrets() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        #expect(try LocalShell.run(WorkScript.installCommand, home: home).exitCode == 0)
        let project = home.appendingPathComponent("srv/pamela")
        try FileManager.default.createDirectory(at: project.appendingPathComponent("api"), withIntermediateDirectories: true)
        // Como la ve `argos-secret` (`pwd -P`): en macOS, /var es /private/var.
        let real = try LocalShell.run("cd \(ShellQuoting.singleQuoted(project.path)) && pwd -P", home: home).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let projects = #"{"version": 1, "projects": [{"id": "\#(pamela.id.uuidString.lowercased())", "name": "pamela", "path": "\#(project.path)"}]}"#
        try projects.write(to: home.appendingPathComponent(".config/argos/projects.json"), atomically: true, encoding: .utf8)
        let requests = home.appendingPathComponent(".config/argos/vault/requests")
        try FileManager.default.createDirectory(at: requests, withIntermediateDirectories: true)
        func request(_ name: String, _ sum: String, dir: String, age: TimeInterval = 0) throws {
            let id = "\(name).\(sum)"
            try "\(id)\t\(name)\texec\t\(Int(Date().timeIntervalSince1970 - age))\t\(dir)\n"
                .write(to: requests.appendingPathComponent(id), atomically: true, encoding: .utf8)
        }
        func reported() throws -> [WorkEvent] {
            let list = try LocalShell.run(WorkScript.listCommand(cursor: 0), home: home)
            return list.stdout.split(separator: "\n").compactMap { line -> WorkEvent? in
                let parts = line.split(separator: " ", maxSplits: 3)
                guard parts.count == 4, parts[0] == "E", case .success(let event) = WorkEvent.decode(Data(parts[3].utf8), path: String(parts[2]))
                else { return nil }
                return event
            }.filter { $0.kind.rawValue == "vault.requested" }
        }

        try request("DB_URL", "123", dir: real + "/api")
        try request("TOKEN", "456", dir: "/otra/carpeta")
        try request("VIEJO", "789", dir: real, age: 3 * 86400)  // de antes de instalar: no se avisa
        try "basura".write(to: requests.appendingPathComponent("no-vale"), atomically: true, encoding: .utf8)
        #expect(try LocalShell.run("sh \"$HOME/\(WorkScript.installedRelativePath)\" vault", home: home).exitCode == 0)
        var events = try reported()
        #expect(events.count == 2)
        let db = try #require(events.first { $0.data["name"]?.stringValue == "DB_URL" })
        #expect(db.data["request"]?.stringValue == "DB_URL.123" && db.data["action"]?.stringValue == "exec")
        #expect(db.data["project"]?.stringValue == pamela.id.uuidString)
        let token = try #require(events.first { $0.data["name"]?.stringValue == "TOKEN" })
        #expect(token.data["project"] == nil)
        #expect(Set(db.data.keys) == ["request", "name", "action", "project"])

        // Otra pasada no repite; resuelta y vuelta a pedir, se anota otra vez.
        #expect(try LocalShell.run("sh \"$HOME/\(WorkScript.installedRelativePath)\" vault", home: home).exitCode == 0)
        #expect(try reported().count == 2)
        try FileManager.default.removeItem(at: requests.appendingPathComponent("DB_URL.123"))
        #expect(try LocalShell.run("sh \"$HOME/\(WorkScript.installedRelativePath)\" vault", home: home).exitCode == 0)
        try request("DB_URL", "123", dir: real + "/api")
        #expect(try LocalShell.run("sh \"$HOME/\(WorkScript.installedRelativePath)\" vault", home: home).exitCode == 0)
        events = try reported()
        #expect(events.count == 3)
        let old = events.contains { $0.data["name"]?.stringValue == "VIEJO" }
        #expect(!old)
    }
}
