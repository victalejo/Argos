//
//  WorkReplyTests.swift
//  ArgosTests
//
//  Respuestas a quien pidió una tarea (Argos 3.0, fase 4): el ciclo `reply.*` al plegar, las
//  respuestas pendientes de la Bandeja, las acciones del dispositivo, el cliente que pide el
//  envío al central y el modelo de la vista. Lógica pura y un transporte simulado.
//

import Foundation
import Testing
@testable import Argos

@MainActor
@Suite("Trabajo: respuestas a quien pidió la tarea")
struct WorkReplyTests {

    private let mac = WorkEvent.Actor(kind: "device", id: "mac-test")
    private let office = WorkEvent.Actor(kind: "office", id: "comunicacion")
    private let sender = WorkEvent.Actor(kind: "script", id: "argos-office-fetch")
    private let project = WorkTask.ProjectRef(id: UUID(), node: "vic", name: "pamela")
    private let start = Date(timeIntervalSince1970: 1_765_900_000)

    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    /// Una tarea de WhatsApp hecha, con sus eventos.
    private func doneTask(_ title: String = "Cambiar el logo", source kind: String = "whatsapp") throws -> (ULID, [WorkEvent]) {
        let source = WorkTask.Source(kind: kind, ref: "false_1@g.us_ABC_2@lid", from: "Lina", quote: "¿Cambian el logo?",
                                     chat: "Equipo", chatID: "1@g.us")
        let created = try #require(WorkTaskActions.create(WorkTaskDraft(title: title, project: project, source: source),
                                                          by: mac, now: at(0)))
        let id = try #require(created.task)
        let done = WorkEvent(ts: at(10), task: id, kind: .taskUpdated, by: mac, data: ["state": .string("done")])
        return (id, [created, done])
    }

    private func drafted(_ task: ULID, _ text: String, _ minute: Double) -> WorkEvent {
        WorkEvent(ts: at(minute), task: task, kind: .replyDrafted, by: office,
                  data: ["channel": .string("whatsapp"), "text": .string(text)])
    }

    private func sent(_ task: ULID, _ text: String, _ minute: Double) -> WorkEvent {
        WorkEvent(ts: at(minute), task: task, kind: .replySent, by: sender,
                  data: ["channel": .string("whatsapp"), "text": .string(text), "edited": .bool(false)])
    }

    private func fold(_ events: [WorkEvent]) -> [WorkTask] { WorkFold.tasks(from: events) }

    // MARK: - Plegado

    @Test("Los tipos reply.* se leen y se escriben con su nombre")
    func kinds() {
        for raw in ["reply.drafted", "reply.requested", "reply.dismissed", "reply.sent"] {
            #expect(WorkEvent.Kind(rawValue: raw).rawValue == raw)
            if case .other = WorkEvent.Kind(rawValue: raw) { Issue.record("\(raw) no es un tipo conocido") }
        }
    }

    @Test("Un borrador espera al usuario; enviar o no responder cierran el ciclo y pedir otro lo abre")
    func cycle() throws {
        let (id, base) = try doneTask()
        let first = drafted(id, "¡Listo, Lina! Ya quedó el logo nuevo.", 11)
        var reply = try #require(fold(base + [first]).first?.reply)
        #expect(reply.status == .drafted && reply.draft?.id == first.id && reply.draft?.text == first.data["text"]?.stringValue)

        // Un borrador tardío no reabre un ciclo cerrado.
        let closed = fold(base + [first, sent(id, "Listo", 12), drafted(id, "Otro", 13)]).first?.reply
        #expect(closed?.status == .sent(at: at(12), text: "Listo"))
        #expect(closed?.draft?.id == first.id)

        let dismissed = WorkEvent(ts: at(12), task: id, kind: .replyDismissed, by: mac)
        reply = try #require(fold(base + [first, dismissed, drafted(id, "Tarde", 13)]).first?.reply)
        #expect(reply.status == .dismissed(at: at(12)) && reply.draft?.id == first.id)

        // Pedir otro reabre, con la indicación; el borrador anterior sigue a mano hasta que llega el nuevo.
        let request = WorkEvent(ts: at(14), task: id, kind: .replyRequested, by: mac, data: ["hint": .string("Más corto")])
        reply = try #require(fold(base + [first, dismissed, request]).first?.reply)
        #expect(reply.status == .requested(hint: "Más corto") && reply.draft?.id == first.id)
        let second = drafted(id, "Listo el logo 👍", 15)
        reply = try #require(fold(base + [first, dismissed, request, second]).first?.reply)
        #expect(reply.status == .drafted && reply.draft?.id == second.id)

        // Lo enviado es un hecho aunque se hubiera decidido no responder.
        reply = try #require(fold(base + [first, dismissed, sent(id, "Hecho", 16)]).first?.reply)
        #expect(reply.status == .sent(at: at(16), text: "Hecho"))
    }

    @Test("Textos vacíos, largos o con controles no cuentan, y no mueven la tarea en las listas")
    func invalidText() throws {
        let (id, base) = try doneTask()
        let bad = [drafted(id, "   ", 11), drafted(id, String(repeating: "a", count: WorkReplyFold.textLimit + 1), 12),
                   drafted(id, "con \u{07} campana", 13),
                   WorkEvent(ts: at(14), task: id, kind: .replyDrafted, by: office, data: ["text": .int(3)])]
        let task = try #require(fold(base + bad).first)
        #expect(task.reply == nil)
        #expect(task.updatedAt == at(10))
        let good = try #require(fold(base + [drafted(id, "Línea 1\nLínea 2", 20)]).first)
        #expect(good.reply?.draft?.text == "Línea 1\nLínea 2")
        #expect(good.updatedAt == at(10))
    }

    @Test("La Bandeja muestra solo las respuestas pendientes de tareas de WhatsApp hechas, la más nueva primero")
    func items() throws {
        let (a, eventsA) = try doneTask("Cambiar el logo")
        let (b, eventsB) = try doneTask("Subir la tarifa")
        let (c, eventsC) = try doneTask("Del correo", source: "gmail")
        let (d, eventsD) = try doneTask("Ya enviada")
        let reopened = WorkEvent(ts: at(30), task: b, kind: .taskUpdated, by: mac, data: ["state": .string("pending")])
        let events = eventsA + eventsB + eventsC + eventsD
            + [drafted(a, "Uno", 20), drafted(b, "Dos", 21), drafted(c, "Tres", 22), drafted(d, "Cuatro", 23), sent(d, "Cuatro", 24)]
        #expect(WorkReplies.items(tasks: fold(events)).map(\.id) == [b, a])
        #expect(WorkReplies.items(tasks: fold(events + [reopened])).map(\.id) == [a])

        let request = WorkEvent(ts: at(40), task: d, kind: .replyRequested, by: mac)
        let items = WorkReplies.items(tasks: fold(events + [request]))
        #expect(items.map(\.id) == [d, b, a])
        #expect(items.first?.reply.status == .requested(hint: nil))
    }

    @Test("Pedir otra respuesta lleva la indicación recortada; no responder apunta el borrador")
    func actions() throws {
        let (id, base) = try doneTask()
        let draft = drafted(id, "Listo", 11)
        let task = try #require(fold(base + [draft]).first)
        let request = WorkReplies.request(for: task, hint: "  más formal  ", by: mac, now: at(12))
        #expect(request.kind == .replyRequested && request.task == id && request.data["hint"]?.stringValue == "más formal")
        #expect(WorkReplies.request(for: task, hint: "  ", by: mac).data.isEmpty)
        #expect(WorkReplies.request(for: task, hint: String(repeating: "x", count: 501), by: mac).data.isEmpty)
        let dismiss = WorkReplies.dismiss(task, by: mac, now: at(12))
        #expect(dismiss.kind == .replyDismissed && dismiss.data["draft"]?.stringValue == draft.id.string)
    }

    @Test("El almacén lista las respuestas pendientes y las quita al no responder")
    func store() throws {
        let (id, base) = try doneTask()
        let store = WorkLogStore(actor: mac, fileURL: nil)
        store.record(base + [drafted(id, "Listo", 11)])
        #expect(store.replies.map(\.id) == [id])
        let task = try #require(store.task(id))
        store.dismissReply(for: task)
        #expect(store.replies.isEmpty)
        store.requestReply(for: try #require(store.task(id)), hint: "Con más detalle")
        #expect(store.replies.first?.reply.status == .requested(hint: "Con más detalle"))
    }

    // MARK: - Envío

    @Test("El cliente manda el borrador por stdin y entiende cada respuesta del central")
    func client() throws {
        let task = ULID(date: start)
        let draft = ULID(date: at(1))
        #expect(OfficeReplyClient.command(task: task)
                == "python3 \"$HOME/.config/argos/office/bin/argos-office-fetch\" reply '\(task.string)'")
        let input = try #require(try JSONSerialization.jsonObject(with: OfficeReplyClient.input(draft: draft, text: "Hola", device: "mac"))
                                 as? [String: String])
        #expect(input == ["draft": draft.string, "text": "Hola", "device": "mac"])

        let event = sent(task, "Hola", 2)
        let line = "ARGOS_WORK_REPLY_SENT \(WorkEventRules.month(of: event.id))/\(event.id.string) \(try event.encodedLine())"
        #expect(try OfficeReplyClient.result(line, task: task) == event)
        #expect(throws: OfficeReplyError.self) { try OfficeReplyClient.result(line, task: draft) }
        let elsewhere = "ARGOS_WORK_REPLY_SENT 2020-01/\(event.id.string) \(try event.encodedLine())"
        #expect(throws: OfficeReplyError.self) { try OfficeReplyClient.result(elsewhere, task: task) }

        for (code, error) in [("not-done", OfficeReplyError.notDone), ("unknown-task", .notDone), ("not-whatsapp", .notWhatsApp),
                              ("chat-not-listened", .chatNotListened), ("already-sent", .alreadySent), ("dismissed", .dismissed),
                              ("stale-draft", .staleDraft), ("unknown-draft", .staleDraft), ("bad-text", .badText)] {
            #expect(throws: error) { try OfficeReplyClient.result("ARGOS_WORK_REPLY_REFUSED \(code)", task: task) }
        }
        #expect(throws: OfficeReplyError.failed("HTTP 500")) {
            try OfficeReplyClient.result("ARGOS_WORK_REPLY_FAILED HTTP 500", task: task)
        }
        #expect(throws: OfficeReplyError.failed("ARGOS_WORK_OTHER")) { try OfficeReplyClient.result("ARGOS_WORK_OTHER", task: task) }
        for error in [OfficeReplyError.notDone, .notWhatsApp, .chatNotListened, .alreadySent, .dismissed, .staleDraft, .badText,
                      .failed("x")] {
            #expect(error.errorDescription?.isEmpty == false)
        }
    }

    @Test("El modelo carga el borrador, conserva lo editado y al enviar guarda lo que apuntó el central")
    func model() async throws {
        let (id, base) = try doneTask()
        let draft = drafted(id, "¡Listo, Lina!", 11)
        let store = WorkLogStore(actor: mac, fileURL: nil)
        store.record(base + [draft])
        let model = WorkReplyModel(taskID: id)
        let reply = try #require(store.task(id)?.reply)
        model.load(reply.draft)
        #expect(model.text == "¡Listo, Lina!" && !model.isEdited && model.canSend)
        model.text = "¡Listo, Lina! Ya quedó."
        model.load(reply.draft)
        #expect(model.text == "¡Listo, Lina! Ya quedó." && model.isEdited)
        model.text = "  "
        #expect(!model.canSend)
        model.text = String(repeating: "a", count: WorkReplyFold.textLimit + 1)
        #expect(model.isTooLong && !model.canSend)

        model.text = "¡Listo, Lina! Ya quedó."
        let refused = FakeReplyServer(answer: { _ in "ARGOS_WORK_REPLY_REFUSED stale-draft" })
        #expect(await model.send(store: store, transport: refused) == false)
        #expect(model.error == OfficeReplyError.staleDraft.errorDescription)

        let event = WorkEvent(ts: at(12), task: id, kind: .replySent, by: sender,
                              data: ["channel": .string("whatsapp"), "draft": .string(draft.id.string),
                                     "text": .string("¡Listo, Lina! Ya quedó."), "edited": .bool(true)])
        let line = "ARGOS_WORK_REPLY_SENT \(WorkEventRules.month(of: event.id))/\(event.id.string) \(try event.encodedLine())"
        let server = FakeReplyServer(answer: { _ in line })
        #expect(await model.send(store: store, transport: server))
        #expect(model.error == nil)
        let input = try #require(await server.inputs.first)
        let object = try #require(try JSONSerialization.jsonObject(with: input) as? [String: String])
        #expect(object == ["draft": draft.id.string, "text": "¡Listo, Lina! Ya quedó.", "device": "mac-test"])
        #expect(store.task(id)?.reply?.status == .sent(at: at(12), text: "¡Listo, Lina! Ya quedó."))
        #expect(store.replies.isEmpty)

        // Llega un borrador nuevo (se pidió otro): sustituye al texto.
        let newer = drafted(id, "Otra versión", 20)
        model.load(WorkReply.Draft(id: newer.id, text: "Otra versión", at: at(20)))
        #expect(model.text == "Otra versión" && !model.isEdited)
    }
}

/// Central simulado: responde lo que diga `answer` y guarda lo recibido por stdin.
private actor FakeReplyServer: WorkTransport {
    let answer: @Sendable (String) -> String
    private(set) var inputs: [Data] = []

    init(answer: @escaping @Sendable (String) -> String) {
        self.answer = answer
    }

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        WorkCommandOutput(stdout: "", stderr: "unexpected", exitCode: 127)
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        inputs.append(input)
        return answer(command)
    }
}
