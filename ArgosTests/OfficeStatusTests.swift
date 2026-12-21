//
//  OfficeStatusTests.swift
//  ArgosTests
//
//  Estado y pausa de la oficina (Argos 3.0, fase 6c): la lectura de `argos-office-fetch status`
//  (lógica pura), cómo se ve cada puesto y qué problemas se avisan, la actividad reciente, y los
//  scripts reales: cada puesto publica su estado en la carpeta compartida y se para en pausa;
//  el central tampoco envía nada en pausa.
//

import Foundation
import Testing
@testable import Argos

@Suite("Oficina: estado, problemas y actividad")
struct OfficeStatusTests {

    private func date(_ text: String) -> Date {
        try! Date(text, strategy: Date.ISO8601FormatStyle())
    }

    private func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    @Test("La lectura corrige el reloj del servidor y descarta lo que no es válido")
    func parse() throws {
        let output = json([
            "version": "argos-office-fetch 6", "now": 1_766_000_000, "status_dir": true,
            "paused": ["at": "2025-12-17T19:30:00.123456+00:00", "device": "mac-1"],
            "whatsapp": ["at": "2025-12-17T19:40:00Z", "ok": false, "chats": 3, "messages": 2,
                         "errors": ["waha: la sesión\nno funciona", 7]],
            "posts": ["round": ["at": "2025-12-17T19:45:01Z", "state": "ok", "message": "2 mensajes"],
                      "Bad": ["at": "x"], "coord": "nada"],
        ])
        // El dispositivo va 10 s por delante del servidor.
        let received = Date(timeIntervalSince1970: 1_766_000_010)
        let reading = try #require(OfficeStatusReading.parse("ruido\n" + output + "\n", receivedAt: received))
        #expect(reading.version == "argos-office-fetch 6")
        #expect(reading.isPaused)
        #expect(reading.pausedAt == date("2025-12-17T19:30:10Z"))
        #expect(reading.hasStatusFolder)
        #expect(reading.whatsapp?.ok == false)
        #expect(reading.whatsapp?.chats == 3)
        #expect(reading.whatsapp?.errors == ["waha: la sesión no funciona"])
        #expect(Array(reading.passes.keys) == ["round"])
        #expect(reading.passes["round"]?.at == date("2025-12-17T19:45:11Z"))
        #expect(reading.passes["round"]?.message == "2 mensajes")

        #expect(OfficeStatusReading.parse("argos-office-fetch: uso", receivedAt: received) == nil)
        #expect(OfficeStatusReading.parse(json(["version": "otra cosa 1"]), receivedAt: received) == nil)
        #expect(OfficeStatusReading.date("2025-12-17T14:45:00-05:00") == date("2025-12-17T19:45:00Z"))
        #expect(OfficeStatusReading.date("2025-12-17 19:45") == nil)
    }

    @Test("Cada puesto pasa en sus minutos y se da por parado tras tres huecos")
    func schedule() {
        let now = date("2025-12-17T19:46:30Z")
        #expect(OfficePost.receptionWhatsApp.nextPass(after: now) == date("2025-12-17T20:05:00Z"))
        #expect(OfficePost.receptionMail.nextPass(after: now) == date("2025-12-17T20:01:00Z"))
        #expect(OfficePost.receptionMeet.nextPass(after: now) == date("2025-12-17T20:03:00Z"))
        #expect(OfficePost.coordination.nextPass(after: now) == date("2025-12-17T19:55:00Z"))
        #expect(OfficePost.communication.nextPass(after: now) == date("2025-12-17T19:47:00Z"))
        #expect(OfficePost.receptionWhatsApp.staleAfter == TimeInterval(70 * 60))
        #expect(OfficePost.communication.staleAfter == TimeInterval(25 * 60))
    }

    private func reading(paused: Bool = false, folder: Bool = true, whatsapp: OfficeStatusReading.WhatsApp? = nil,
                         _ passes: [String: OfficeStatusReading.Pass]) -> OfficeStatusReading {
        OfficeStatusReading(version: "argos-office-fetch 6", isPaused: paused, pausedAt: nil, hasStatusFolder: folder,
                            whatsapp: whatsapp, passes: passes)
    }

    @Test("Cada puesto enseña lo peor de sus pasadas y los problemas van de más a menos urgente")
    func evaluate() {
        let now = date("2025-12-17T19:50:00Z")
        func pass(_ state: String, _ minutesAgo: Double, _ message: String = "") -> OfficeStatusReading.Pass {
            OfficeStatusReading.Pass(at: now.addingTimeInterval(-minutesAgo * 60), state: state, message: message)
        }
        let busy = reading([
            "round": pass("ok", 5, "3 mensajes"),
            "gmail": pass("login", 9, "la sesion no vale"),
            "coord": pass("locked", 15),
            "reply": pass("ok", 3),
            // Un fallo de envío de hace dos días no tapa lo de ahora.
            "gmail-send": pass("error", 2 * 24 * 60),
        ])
        let (posts, problems) = OfficeOverview.evaluate(busy, now: now)
        #expect(posts.map(\.health) == [.ok, .login, .unknown, .locked, .ok])
        #expect(posts[0].detail == "3 mensajes")
        #expect(posts[0].lastPass == now.addingTimeInterval(-5 * 60))
        #expect(posts[0].nextPass == date("2025-12-17T20:05:00Z"))
        #expect(problems == [.vaultLocked, .mailLogin])

        // WhatsApp caído: la Recepción de WhatsApp lo dice; un puesto que no pasa, también.
        let down = OfficeStatusReading.WhatsApp(at: now, ok: false, chats: 2, messages: 0, errors: ["waha: WORKING no"])
        let quiet = reading(folder: false, whatsapp: down, ["round": pass("ok", 5), "coord": pass("ok", 3 * 60)])
        let (quietPosts, quietProblems) = OfficeOverview.evaluate(quiet, now: now)
        #expect(quietPosts.map(\.health) == [.error, .unknown, .unknown, .stale, .unknown])
        #expect(quietPosts[0].detail == "waha: WORKING no")
        #expect(quietProblems == [.whatsAppDown("waha: WORKING no"),
                                  .stale(.coordination, since: now.addingTimeInterval(-3 * 3600)), .noStatusFolder])

        // En pausa todo se ve en pausa y no se avisa de lo parado.
        let (pausedPosts, pausedProblems) = OfficeOverview.evaluate(reading(paused: true, ["coord": pass("ok", 3 * 60)]), now: now)
        #expect(pausedPosts.allSatisfy { $0.health == .paused })
        #expect(pausedProblems == [.paused(since: nil)])

        // La lectura de reuniones usa la misma sesión de claude.ai que Gmail: el mismo aviso.
        let (meetPosts, meetProblems) = OfficeOverview.evaluate(reading(["meet": pass("login", 4)]), now: now)
        #expect(meetPosts.first { $0.post == .receptionMeet }?.health == .login)
        #expect(meetProblems == [.mailLogin])
    }

    @Test("La actividad cuenta lo que hizo la oficina y lo que terminaron los agentes, lo último primero")
    func activity() throws {
        let now = Date()
        let device = WorkEvent.Actor(kind: "device", id: "mac-1")
        let created = try #require(WorkTaskActions.create(WorkTaskDraft(title: "Banner de diciembre"), by: device,
                                                         now: now.addingTimeInterval(-3600)))
        let task = try #require(created.task)
        let events = [
            created,
            WorkEvent(ts: now.addingTimeInterval(-50 * 60), task: ULID.monotonic(date: now), kind: .proposalCreated,
                      by: WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp"), data: ["title": .string("Cambiar el logo")]),
            WorkEvent(ts: now.addingTimeInterval(-40 * 60), task: task, kind: .runFinished,
                      by: WorkEvent.Actor(kind: "node", id: "dev"), data: ["state": .string("done"), "engine": .string("claude")]),
            WorkEvent(ts: now.addingTimeInterval(-30 * 60), task: task, kind: .replyDrafted,
                      by: WorkEvent.Actor(kind: "office", id: "comunicacion"), data: ["text": .string("Listo")]),
            WorkEvent(ts: now.addingTimeInterval(-20 * 60), task: task, kind: .taskComment, by: device,
                      data: ["text": .string("ok")]),
            WorkEvent(ts: now.addingTimeInterval(-3 * 86400), task: nil, kind: .officeSummary,
                      by: WorkEvent.Actor(kind: "office", id: "coordinacion")),
        ]
        let tasks = WorkFold.tasks(from: events)
        let items = OfficeActivity.recent(events, tasks: tasks, proposals: [], since: now.addingTimeInterval(-86400))
        #expect(items.map(\.action) == [.drafted, .finished(done: true), .proposed])
        #expect(items.map(\.actor) == ["comunicacion", "claude", "recepcion-whatsapp"])
        #expect(items.map(\.subject) == ["Banner de diciembre", "Banner de diciembre", "Cambiar el logo"])
        #expect(OfficeActivity.recent(events, tasks: tasks, proposals: [], since: now.addingTimeInterval(-86400), limit: 1).count == 1)
    }

    @Test("El cliente distingue un central sin actualizar y limpia el dispositivo de la pausa")
    func client() async throws {
        let old = ScriptedTransport(output: WorkCommandOutput(stdout: "", stderr: "uso", exitCode: 64))
        await #expect(throws: OfficeStatusError.outdated) { try await OfficeStatusClient(transport: old).read() }
        await #expect(throws: OfficeStatusError.outdated) {
            try await OfficeStatusClient(transport: old).setPaused(true, device: "mac-1")
        }
        let broken = ScriptedTransport(output: WorkCommandOutput(stdout: "", stderr: "python3: no existe\n", exitCode: 127))
        await #expect(throws: OfficeStatusError.failed("python3: no existe")) {
            try await OfficeStatusClient(transport: broken).read()
        }
        #expect(OfficeStatusClient.pauseCommand(device: "mac 1;rm").hasSuffix(" pause 'mac1;rm'"))
    }
}

/// Devuelve siempre la misma salida.
private struct ScriptedTransport: WorkTransport {
    let output: WorkCommandOutput

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput { output }
    func runWorkCommand(_ command: String, input: Data) async throws -> String { output.stdout }
}

/// Antepone variables de entorno a cada comando.
private struct EnvTransport: WorkTransport {
    let home: URL
    let env: String

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        try await LocalWorkTransport(home: home).runWorkCommand("\(env) \(command)")
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        try await LocalWorkTransport(home: home).runWorkCommand("\(env) \(command)", input: input)
    }
}

extension OfficeTests {

    private func posixPermissions(_ url: URL) -> Int? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    private func statusFile(_ office: Office, _ name: String) -> [String: Any]? {
        let url = office.home.appendingPathComponent("status/\(name)-status.json")
        return (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    @Test("Cada puesto publica su estado en la carpeta compartida y en pausa no hace nada")
    func postsPublishAndPause() throws {
        let office = try Office()
        // La bandeja es `<home>/inbox`: la carpeta compartida es `<home>`.
        try FileManager.default.createDirectory(at: office.home.appendingPathComponent("status"), withIntermediateDirectories: true)
        try office.setting("OFFICE_SUMMARY_HOUR=24")
        let reply = "sh \"$HOME/\(OfficeReplyScript.installedRelativePath)\""

        #expect(try office.round().exitCode == 0)
        #expect(statusFile(office, "round")?["state"] as? String == "idle")
        #expect(posixPermissions(office.home.appendingPathComponent("status/round-status.json")) == 0o640)
        #expect(try office.coord("run").exitCode == 0)
        #expect(statusFile(office, "coord")?["state"] as? String == "ok")
        #expect(try LocalShell.run(reply, home: office.home).exitCode == 0)
        #expect(statusFile(office, "reply")?["message"] as? String == "nada por redactar")

        // En pausa: nadie llama a Claude, el lote espera y cada puesto lo dice.
        try "{}".write(to: office.home.appendingPathComponent("paused"), atomically: true, encoding: .utf8)
        try office.batch("wa-20251217T194000Z.json", projects: [:], messages: [])
        #expect(try office.round().exitCode == 0)
        #expect(try office.coord("run").exitCode == 0)
        #expect(try office.gmail().exitCode == 0)
        let send = try office.gmail("send")
        #expect(send.stdout == "ARGOS_OFFICE_GMAIL_SENT 0 0\n")
        #expect(try LocalShell.run(reply, home: office.home).exitCode == 0)
        for name in ["round", "coord", "gmail", "gmail-send", "reply"] {
            #expect(statusFile(office, name)?["state"] as? String == "paused", "\(name)")
        }
        #expect(office.calls == 0)
        #expect(!office.text("\(OfficeReception.directory)/state/processed-batches").contains("wa-20251217T194000Z.json"))
    }

    @Test("El central dice cómo está la oficina, la pausa y no envía nada mientras tanto",
          .enabled(if: OfficeTests.hasPython))
    func centralStatusAndPause() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let script = home.appendingPathComponent(OfficeFetchScript.installedRelativePath)
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try OfficeFetchScript.source.write(to: script, atomically: true, encoding: .utf8)
        let shared = home.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: shared.appendingPathComponent("inbox"), withIntermediateDirectories: true)
        let transport = EnvTransport(home: home,
                                     env: "ARGOS_OFFICE_INBOX=\(ShellQuoting.singleQuoted(shared.appendingPathComponent("inbox").path))")
        let client = OfficeStatusClient(transport: transport)

        let empty = try await client.read()
        #expect(empty.version == OfficeFetchScript.version)
        #expect(!empty.isPaused && !empty.hasStatusFolder && empty.whatsapp == nil && empty.passes.isEmpty)

        let status = shared.appendingPathComponent("status")
        try FileManager.default.createDirectory(at: status, withIntermediateDirectories: true)
        try #"{"at":"2025-12-17T19:45:00Z","state":"ok","message":"al dia"}"#
            .write(to: status.appendingPathComponent("round-status.json"), atomically: true, encoding: .utf8)
        try #"{"at":"x"}"#.write(to: status.appendingPathComponent("Otro-status.json"), atomically: true, encoding: .utf8)
        try String(repeating: " ", count: 20000).appending("{}")
            .write(to: status.appendingPathComponent("coord-status.json"), atomically: true, encoding: .utf8)
        let posts = try await client.read()
        #expect(posts.hasStatusFolder)
        #expect(Array(posts.passes.keys) == ["round"])
        #expect(posts.passes["round"]?.message == "al dia")

        try await client.setPaused(true, device: "mac-test")
        let paused = shared.appendingPathComponent("paused")
        #expect(FileManager.default.fileExists(atPath: paused.path))
        #expect(posixPermissions(paused) == 0o640)
        #expect(try await client.read().isPaused)
        let auto = try await transport.runWorkCommand("python3 \"$HOME/\(OfficeFetchScript.installedRelativePath)\" auto")
        #expect(auto.stdout == "ARGOS_OFFICE_AUTO_PAUSED\n")
        await #expect(throws: OfficeReplyError.paused) {
            try await OfficeReplyClient(transport: transport).send(task: ULID.monotonic(date: Date()),
                                                                   draft: ULID.monotonic(date: Date()), text: "Hola", device: "mac-test")
        }

        try await client.setPaused(false, device: "mac-test")
        #expect(!FileManager.default.fileExists(atPath: paused.path))
        #expect(try await client.read().isPaused == false)
    }
}
