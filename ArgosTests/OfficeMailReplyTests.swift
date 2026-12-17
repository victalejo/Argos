//
//  OfficeMailReplyTests.swift
//  ArgosTests
//
//  Respuestas por correo (Argos 3.0, fase 4c): Comunicación redacta también para las tareas de
//  Gmail, el central valida y deja la orden en la cola (`argos-office-fetch reply`) y la oficina
//  la envía (`argos-office-gmail send`) con un `claude` simulado que ejecuta el hook de verdad.
//  Nada sale del Mac.
//

import Foundation
import Testing
@testable import Argos

extension OfficeTests {

    private static let mailDevice = WorkEvent.Actor(kind: "device", id: "mac-test")
    private static let mailOffice = WorkEvent.Actor(kind: "office", id: "comunicacion")
    private static let mailbox = "mcp__claude_ai_Gmail_a1b2c3d4"

    /// Una tarea de un correo de `project`, hecha hace un momento.
    private func mailTask(_ title: String, project: WorkTask.ProjectRef, account: String? = "Owner@Example.com",
                          doneMinutesAgo: Double = 1) throws -> (ULID, [WorkEvent]) {
        let source = WorkTask.Source(kind: "gmail", ref: "gm:18c1aaaabbbbcccc", from: "Ana Gómez <ana@cliente.com>",
                                     quote: "¿Me envías la cotización de \(title.lowercased())?", chat: "Cotización",
                                     chatID: "gm:18c1aaaa00000000", account: account)
        let created = try #require(WorkTaskActions.create(WorkTaskDraft(title: title, notes: "Detalle de \(title)", project: project,
                                                                        source: source),
                                                          by: Self.mailDevice, now: Date().addingTimeInterval(-3600)))
        let id = try #require(created.task)
        let done = WorkEvent(ts: Date().addingTimeInterval(-doneMinutesAgo * 60), task: id, kind: .taskUpdated,
                             by: Self.mailDevice, data: ["state": .string("done")])
        return (id, [created, done])
    }

    private func mailDraft(_ task: ULID, _ text: String) -> WorkEvent {
        WorkEvent(task: task, kind: .replyDrafted, by: Self.mailOffice, data: ["channel": .string("gmail"), "text": .string(text)])
    }

    /// `claude` del envío: ejecuta el hook de `--settings` con la llamada de `send-input.json` (o la
    /// herramienta de `send-tool.txt`) y, si la deja pasar, responde como Gmail (`send-result.txt`),
    /// con un error (`send-apierror`) o se corta sin respuesta (`send-hang`).
    private func prepareSend(_ office: Office, input: [String: Any]) throws {
        try """
        #!/bin/sh
        printf '%s\\n' "$@" > "$HOME/send-args.txt"
        settings=; tool=
        while [ $# -gt 0 ]; do
          case $1 in --settings) settings=$2; shift ;; --allowedTools) tool=$2; shift ;; esac
          shift
        done
        cat > "$HOME/send-prompt.txt"
        echo x >> "$HOME/send-calls"
        name=$(cat "$HOME/send-tool.txt" 2>/dev/null || printf '%s' "$tool")
        input=$(cat "$HOME/send-input.json")
        cmd=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$settings")
        jq -n -c --arg n "$name" --argjson i "$input" '{type: "assistant", message: {content: [{type: "tool_use", id: "toolu_1", name: $n, input: $i}]}}'
        if jq -n -c --arg n "$name" --argjson i "$input" '{hook_event_name: "PreToolUse", tool_name: $n, tool_input: $i}' \\
             | sh -c "$cmd" > /dev/null 2> "$HOME/hook-err.txt"; then
          printf '%s\\n' "$input" >> "$HOME/hook-allowed.ndjson"
          [ -f "$HOME/send-hang" ] && exit 143
          if [ -f "$HOME/send-apierror" ]; then
            jq -n -c '{type: "user", message: {content: [{type: "tool_result", tool_use_id: "toolu_1", is_error: true, content: "Gmail API 500"}]}}'
          else
            jq -n -c --arg t "$(cat "$HOME/send-result.txt")" '{type: "user", message: {content: [{type: "tool_result", tool_use_id: "toolu_1", content: [{type: "text", text: $t}]}]}}'
          fi
        else
          jq -n -c --arg e "$(cat "$HOME/hook-err.txt")" '{type: "user", message: {content: [{type: "tool_result", tool_use_id: "toolu_1", is_error: true, content: ("PreToolUse:reply hook error: " + $e)}]}}'
        fi
        echo '{"type":"result","subtype":"success","total_cost_usd":0.03,"result":"hecho"}'

        """.write(to: office.home.appendingPathComponent("fake-send.sh"), atomically: true, encoding: .utf8)
        try JSONSerialization.data(withJSONObject: input).write(to: office.home.appendingPathComponent("send-input.json"))
        try #"{"id":"19bbbbccccdddd00","threadId":"18c1aaaa00000000","viewUrl":"https://mail.example/x"}"#
            .write(to: office.home.appendingPathComponent("send-result.txt"), atomically: true, encoding: .utf8)
        try """
        claude.ai Gmail a1b2c3d4: https://gmail.example/mcp (HTTP) - ✓ Connected
        claude.ai Gmail e5f6a7b8: https://gmail.example/mcp (HTTP) - ✓ Connected
        claude.ai WhatsApp: https://wa.example/mcp (HTTP) - ✓ Connected

        """.write(to: office.home.appendingPathComponent("mcp-list.txt"), atomically: true, encoding: .utf8)
        try office.setting("OFFICE_GMAIL_ACCOUNTS='\(Self.mailbox)=owner@example.com mcp__claude_ai_Gmail_e5f6a7b8=otra@example.com'")
    }

    private func sendCalls(_ office: Office) -> Int {
        office.text("send-calls").split(separator: "\n").count
    }

    private func outbox(_ office: Office) -> URL { office.home.appendingPathComponent("outbox") }

    /// Una orden como la que deja el central, `hoursAgo` horas atrás.
    private func order(_ office: Office, task: ULID = ULID(), text: String = "Hola Ana, ya te envié la cotización.",
                       hoursAgo: Double = 0) throws -> ULID {
        let id = ULID()
        let at = Date().addingTimeInterval(-hoursAgo * 3600)
        let object: [String: Any] = ["v": 1, "order": id.string, "task": task.string, "draft": ULID().string,
                                     "project": pamela.id.uuidString, "account": "owner@example.com",
                                     "message": "18c1aaaabbbbcccc", "thread": "18c1aaaa00000000", "text": text,
                                     "at": ISO8601DateFormatter().string(from: at)]
        try FileManager.default.createDirectory(at: outbox(office), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: outbox(office).appendingPathComponent("\(id.string).json"))
        return id
    }

    // MARK: - Comunicación

    @Test("Comunicación redacta la respuesta a un correo con el asunto y los ejemplos del mismo canal",
          .enabled(if: OfficeTests.hasJQ))
    func communicationDraftsMail() async throws {
        let office = try Office()
        #expect(try LocalShell.run("sh \"$HOME/\(OfficeReplyScript.installedRelativePath)\"", home: office.home).exitCode == 0)

        let (task, events) = try mailTask("La web", project: pamela, doneMinutesAgo: -0.01)
        let chatSource = WorkTask.Source(kind: "whatsapp", ref: "false_1@g.us_X_2@lid", from: "Lina", quote: "Hola",
                                         chat: "Grupo", chatID: "1@g.us")
        let whatsApp = try #require(WorkTaskActions.create(WorkTaskDraft(title: "Otra", project: pamela, source: chatSource),
                                                           by: Self.mailDevice, now: Date().addingTimeInterval(-86400 * 9)))
        let chatExample = try #require(whatsApp.task)
        let (mailExample, mailEvents) = try mailTask("Logo", project: pamela, doneMinutesAgo: 60 * 24 * 9)
        let sender = WorkEvent.Actor(kind: "script", id: "argos-office-gmail")
        let sentChat = WorkEvent(ts: Date().addingTimeInterval(-86400), task: chatExample, kind: .replySent, by: sender,
                                 data: ["channel": .string("whatsapp"), "text": .string("Listo parce 🙌")])
        let sentMail = WorkEvent(ts: Date().addingTimeInterval(-90000), task: mailExample, kind: .replySent, by: sender,
                                 data: ["channel": .string("gmail"), "text": .string("Hola Ana,\n\nYa quedó el logo.\n\nSaludos")])
        try await office.append(events + [whatsApp] + mailEvents + [sentChat, sentMail])

        try office.answer(structured: ["respuestas": [["tarea": task.string, "texto": "Hola Ana,\n\nYa te envié la cotización de la web."]]])
        let result = try LocalShell.run("sh \"$HOME/\(OfficeReplyScript.installedRelativePath)\"", home: office.home)
        #expect(result.exitCode == 0, "\(result.stderr)")
        let prompt = office.text("claude-prompt.txt")
        for fragment in ["\"canal\": \"correo\"", "\"asunto\": \"Cotización\"", "Ya quedó el logo", "Ana Gómez"] {
            #expect(prompt.contains(fragment), "\(fragment)")
        }
        #expect(!prompt.contains("Listo parce") && !prompt.contains("es_grupo"))
        let drafted = try #require(try await office.events().last { $0.kind == .replyDrafted && $0.task == task })
        #expect(drafted.data["channel"]?.stringValue == "gmail")
        #expect(WorkFold.tasks(from: try await office.events()).first { $0.id == task }?.reply?.status == .drafted)
    }

    // MARK: - Central y oficina

    @Test("El central deja la respuesta a un correo en la cola y la oficina la envía una vez, al remitente y con firma",
          .enabled(if: OfficeTests.hasPython && OfficeTests.hasJQ))
    func mailReplyGoesOut() async throws {
        let office = try Office()
        let central = try Central(chats: [:], mail: [(pamela, OfficeSources.Mail(senders: ["@cliente.com"]))], inbox: office.inbox)
        let (task, events) = try mailTask("La web", project: pamela)
        let first = mailDraft(task, "Hola Ana, ya está.")
        try await central.append(events + [first])

        let queued = try await central.send(task, draft: first.id, text: "Hola Ana,\n\nya te envié la cotización.")
        #expect(queued.kind == .replyQueued && queued.task == task)
        #expect(queued.data["channel"]?.stringValue == "gmail" && queued.data["edited"] == .bool(true))
        #expect(queued.data["device"]?.stringValue == "mac-test" && queued.data["draft"]?.stringValue == first.id.string)
        let orderID = try #require(queued.data["order"]?.stringValue)
        let file = outbox(office).appendingPathComponent("\(orderID).json")
        let order = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(order["account"] as? String == "owner@example.com" && order["message"] as? String == "18c1aaaabbbbcccc")
        #expect(order["thread"] as? String == "18c1aaaa00000000" && order["task"] as? String == task.string)
        #expect(order["text"] as? String == "Hola Ana,\n\nya te envié la cotización.")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o640)
        let folder = try FileManager.default.attributesOfItem(atPath: outbox(office).path)[.posixPermissions] as? Int
        #expect(folder.map { $0 & 0o777 } == 0o750)
        #expect(central.requests.isEmpty)
        let reply = try #require(WorkFold.tasks(from: try await central.events()).first { $0.id == task }?.reply)
        #expect(reply.status == .queued(at: queued.ts, text: "Hola Ana,\n\nya te envié la cotización.") && !reply.status.isPending)
        await #expect(throws: OfficeReplyError.alreadyQueued) { try await central.send(task, draft: first.id, text: "Otra vez") }

        // La oficina: una llamada a responder en ese buzón, con el texto exacto y la firma.
        try prepareSend(office, input: ["messageId": "18c1aaaabbbbcccc", "body": "Hola Ana,\n\nya te envié la cotización.",
                                        "includeSignature": true])
        let run = try office.gmail("send")
        #expect(run.exitCode == 0, "\(run.stderr)")
        #expect(run.stdout.contains("ARGOS_OFFICE_GMAIL_SENT 1 0"))
        #expect(office.text("hook-allowed.ndjson").split(separator: "\n").count == 1)
        let args = office.text("send-args.txt").split(separator: "\n").map(String.init)
        #expect(args.contains("\(Self.mailbox)__reply") && args.contains("stream-json") && args.contains("--settings"))
        for denied in ["mcp__claude_ai_WhatsApp", "mcp__claude_ai_Gmail_e5f6a7b8", "\(Self.mailbox)__get_thread",
                       "\(Self.mailbox)__send_message", "\(Self.mailbox)__forward"] {
            #expect(args.contains(denied), "\(denied)")
        }
        #expect(!args.contains("\(Self.mailbox)") && args.filter { $0 == "\(Self.mailbox)__reply" }.count == 1)
        #expect(office.text("send-prompt.txt").contains("\"includeSignature\":true"))

        let sent = try #require(try await office.events().first { $0.kind == .replySent })
        #expect(sent.task == task && sent.by == WorkEvent.Actor(kind: "script", id: "argos-office-gmail"))
        #expect(sent.data["order"]?.stringValue == orderID && sent.data["message"]?.stringValue == "19bbbbccccdddd00")
        #expect(sent.data["thread"]?.stringValue == "18c1aaaa00000000" && sent.data["channel"]?.stringValue == "gmail")
        #expect(sent.data["text"]?.stringValue == "Hola Ana,\n\nya te envié la cotización.")
        let both = try await central.events() + [sent]
        #expect(WorkFold.tasks(from: both).first { $0.id == task }?.reply?.status == .sent(at: sent.ts, text: "Hola Ana,\n\nya te envié la cotización."))

        // No se repite.
        #expect(try office.gmail("send").exitCode == 0)
        #expect(sendCalls(office) == 1)
        #expect(try await office.events().filter { $0.kind == .replySent }.count == 1)
    }

    @Test("El central no encola un correo de un proyecto que ya no lee correo ni uno sin buzón",
          .enabled(if: OfficeTests.hasPython))
    func mailReplyRefused() async throws {
        let office = try Office()
        let central = try Central(chats: [:], mail: [(pamela, OfficeSources.Mail(labels: ["Clientes"]))], inbox: office.inbox)
        let (foreign, foreignEvents) = try mailTask("De otro proyecto", project: other)
        let foreignDraft = mailDraft(foreign, "Hola")
        let (orphan, orphanEvents) = try mailTask("Sin buzón", project: pamela, account: nil)
        let orphanDraft = mailDraft(orphan, "Hola")
        try await central.append(foreignEvents + orphanEvents + [foreignDraft, orphanDraft])
        await #expect(throws: OfficeReplyError.mailNotListened) { try await central.send(foreign, draft: foreignDraft.id, text: "Hola") }
        await #expect(throws: OfficeReplyError.noMailbox) { try await central.send(orphan, draft: orphanDraft.id, text: "Hola") }
        #expect(!FileManager.default.fileExists(atPath: outbox(office).path))

        // Una app que no guarda el buzón en la tarea: sale de la propuesta (mismo id).
        let proposal = WorkEvent(ts: Date().addingTimeInterval(-7200), task: orphan, kind: .proposalCreated,
                                 by: WorkEvent.Actor(kind: "office", id: "recepcion-gmail"),
                                 data: ["kind": .string("task"), "title": .string("Sin buzón"),
                                        "source": .object(["kind": .string("gmail"), "ref": .string("gm:18c1aaaabbbbcccc"),
                                                           "account": .string("owner@example.com")])])
        try await central.append([proposal])
        let queued = try await central.send(orphan, draft: orphanDraft.id, text: "Hola")
        #expect(queued.kind == .replyQueued && queued.data["edited"] == .bool(false))
        let orderID = try #require(queued.data["order"]?.stringValue)
        let order = try JSONSerialization.jsonObject(with: Data(contentsOf: outbox(office).appendingPathComponent("\(orderID).json")))
        #expect((order as? [String: Any])?["account"] as? String == "owner@example.com")
    }

    @Test("La oficina no envía lo que no es la orden exacta y, tras tres intentos, lo da por fallido",
          .enabled(if: OfficeTests.hasJQ))
    func mailSendRefusesOtherCalls() async throws {
        let office = try Office()
        let task = ULID()
        _ = try order(office, task: task, text: "Hola Ana, ya está.")
        // Texto cambiado, con copia, sin firma y otra herramienta: el hook no deja pasar ninguna.
        let attempts: [([String: Any], String?)] = [
            (["messageId": "18c1aaaabbbbcccc", "body": "Hola Ana, ya está. Llámame.", "includeSignature": true], nil),
            (["messageId": "18c1aaaabbbbcccc", "body": "Hola Ana, ya está.", "includeSignature": true, "cc": ["x@y.com"]], nil),
            (["messageId": "18c1aaaabbbbcccc", "body": "Hola Ana, ya está.", "includeSignature": true], "\(Self.mailbox)__send_message"),
        ]
        for (index, (input, tool)) in attempts.enumerated() {
            try prepareSend(office, input: input)
            if let tool { try tool.write(to: office.home.appendingPathComponent("send-tool.txt"), atomically: true, encoding: .utf8) }
            let run = try office.gmail("send")
            #expect(run.exitCode == 0, "\(run.stderr)")
            #expect(office.text("hook-err.txt").contains("solo se permite una respuesta"))
            #expect(sendCalls(office) == index + 1)
        }
        #expect(office.text("hook-allowed.ndjson").isEmpty)
        let failed = try #require(try await office.events().first { $0.kind == .replyFailed })
        #expect(failed.task == task && failed.data["reason"]?.stringValue == "error")
        #expect(try office.gmail("send").exitCode == 0)
        #expect(sendCalls(office) == 3)
    }

    @Test("Una orden vencida no sale y una llamada sin respuesta queda como «no se sabe»",
          .enabled(if: OfficeTests.hasJQ))
    func mailSendExpiresAndUnknown() async throws {
        let office = try Office()
        let old = ULID()
        _ = try order(office, task: old, hoursAgo: 25)
        let hung = ULID()
        _ = try order(office, task: hung)
        try prepareSend(office, input: ["messageId": "18c1aaaabbbbcccc", "body": "Hola Ana, ya te envié la cotización.",
                                        "includeSignature": true])
        try Data().write(to: office.home.appendingPathComponent("send-hang"))
        #expect(try office.gmail("send").exitCode == 0)
        #expect(sendCalls(office) == 1)
        let failed = try await office.events().filter { $0.kind == .replyFailed }
        #expect(failed.first { $0.task == old }?.data["reason"]?.stringValue == "expired")
        #expect(failed.first { $0.task == hung }?.data["reason"]?.stringValue == "unknown")

        // Un error de Gmail sí se reintenta; una pasada que se cortó con la llamada en marcha, no.
        let retried = ULID()
        let retriedOrder = try order(office, task: retried)
        try FileManager.default.removeItem(at: office.home.appendingPathComponent("send-hang"))
        try Data().write(to: office.home.appendingPathComponent("send-apierror"))
        #expect(try office.gmail("send").exitCode == 0)
        #expect(sendCalls(office) == 2)
        #expect(try await office.events().filter { $0.kind == .replyFailed && $0.task == retried }.isEmpty)
        let marker = office.home.appendingPathComponent("\(OfficeReception.directory)/state/mail-out/\(retriedOrder.string)")
        try "sending\n".write(to: marker, atomically: true, encoding: .utf8)
        #expect(try office.gmail("send").exitCode == 0)
        #expect(sendCalls(office) == 2)
        let lost = try await office.events().first { $0.kind == .replyFailed && $0.task == retried }
        #expect(lost?.data["reason"]?.stringValue == "unknown")
    }
}
