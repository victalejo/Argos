//
//  WorkTrustTests.swift
//  ArgosTests
//
//  Confianza (Argos 3.0, fase 3): el Python que pega `argos-work` (repeticiones, plegado de
//  tareas y prompt) da lo mismo que `WorkRecurrence`, `WorkFold` y `WorkTaskLaunch` de la app,
//  con el `python3` del Mac; y las políticas del log (qué cubre cada una, quitar, firmar).
//

import Foundation
import Testing
@testable import Argos

@Suite("Repeticiones de confianza: paridad con el nodo y políticas")
struct WorkTrustTests {

    private static let device = WorkEvent.Actor(kind: "device", id: "mac-test")
    private static let header = "import glob, hashlib, json, os, re, sys\n"
        + WorkScriptPython.recurrence + "\n" + WorkScriptPython.fold + "\n" + WorkScriptPython.prompt + "\n"

    /// Ejecuta `driver` tras el Python del nodo: `input` va en un archivo (primer argumento) y lo
    /// que escribe en `OUT` (segundo argumento) se devuelve; por archivo y no por la tubería, que
    /// se llena con salidas grandes.
    private static func python(_ driver: String, input: Data? = nil, argument: String? = nil) throws -> String {
        let dir = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(dir) }
        let script = dir.appendingPathComponent("parity.py")
        try (header + "OUT = open(sys.argv[2], 'w')\n" + driver).write(to: script, atomically: true, encoding: .utf8)
        var arg = argument ?? ""
        if let input {
            let file = dir.appendingPathComponent("input.json")
            try input.write(to: file)
            arg = file.path
        }
        let out = dir.appendingPathComponent("out.json")
        let result = try LocalShell.run("python3 -I \(ShellQuoting.singleQuoted(script.path)) \(ShellQuoting.singleQuoted(arg)) "
                                        + ShellQuoting.singleQuoted(out.path), home: dir)
        #expect(result.exitCode == 0, "\(result.stderr)")
        return (try? String(contentsOf: out, encoding: .utf8)) ?? ""
    }

    // MARK: - Repeticiones

    @Test("La siguiente repetición del nodo es la misma que la de la app (reglas, horas, zonas y fechas límite)")
    func recurrenceParity() throws {
        let rules = ["daily", "weekly:mon,thu", "weekly:thu,mon,", "weekly:sun", "weekly:sat,sun", "monthly:1", "monthly:15",
                     "monthly:29", "monthly:31", "weekly:", "weekly:lun", "monthly:0", "monthly:32", "hourly"]
        let times = ["00:00", "09:30", "23:59", "9:30", "24:00"]
        let zones = ["America/Bogota", "Europe/Madrid", "Asia/Tokyo", "Mars/Olympus"]
        let nows: [Double] = [1_797_433_200, 1_801_457_999, 1_835_479_800, 1_803_816_000, 1_798_761_540,
                              1_797_517_800, 1_806_107_400, 1_824_854_400]
        var cases: [[String: Any]] = []
        for rule in rules { for time in times { for zone in zones { for now in nows {
            cases.append(["rule": rule, "time": time, "tz": zone, "now": now])
        } } } }
        let output = try Self.python("""
        out = []
        for c in json.load(open(sys.argv[1])):
            r = parse_recurrence({'rule': c['rule'], 'time': c['time'], 'tz': c['tz']})
            if r is None:
                out.append(None)
                continue
            n = next_after(r, c['now'])
            out.append({'value': recurrence_value(r), 'day': n[0] if n else None, 'at': int(n[1]) if n else None})
        OUT.write(json.dumps(out))
        OUT.close()
        """, input: try JSONSerialization.data(withJSONObject: cases))
        let results = try #require(try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [Any])
        #expect(results.count == cases.count)
        var compared = 0
        for (index, item) in cases.enumerated() {
            let rule = item["rule"] as! String, time = item["time"] as! String, zone = item["tz"] as! String
            let now = Date(timeIntervalSince1970: item["now"] as! Double)
            let python = results[index] as? [String: Any]
            guard let recurrence = WorkRecurrence(rule: rule, time: time, zone: zone) else {
                #expect(python == nil, "\(rule) \(time) \(zone)")
                continue
            }
            let value = try #require(python?["value"] as? [String: String], "\(rule) \(time) \(zone)")
            #expect(value == ["rule": recurrence.ruleText, "time": recurrence.timeText, "tz": recurrence.zone.identifier])
            let next = try #require(recurrence.next(after: now))
            #expect(python?["day"] as? String == WorkCalendar.day(of: next, in: recurrence.zone), "\(rule) \(time) \(zone) \(now)")
            #expect(python?["at"] as? Int == Int(next.timeIntervalSince1970), "\(rule) \(time) \(zone) \(now)")
            compared += 1
        }
        #expect(compared > 600)
    }

    // MARK: - Plegado

    @Test("El nodo pliega las tareas igual que la app (valores no válidos, null, orden y huella)")
    func foldParity() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let base = Date(timeIntervalSince1970: 1_797_433_200)
        func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
        let a = ULID(), b = ULID(), c = ULID(), d = ULID(), e = ULID()
        let projectID = "b79df7d0-df6c-41b6-8c74-b06ed45ca2f0"
        func event(_ task: ULID, _ kind: WorkEvent.Kind, _ ts: Date, _ data: [String: JSONValue]) -> WorkEvent {
            WorkEvent(ts: ts, task: task, kind: kind, by: Self.device, data: data)
        }
        let tie1 = event(a, .taskUpdated, at(3), ["title": .string("Primero")])
        let tie2 = event(a, .taskUpdated, at(3), ["title": .string("Segundo")])
        let events: [WorkEvent] = [
            event(a, .taskCreated, at(0), [
                "title": .string("Informe"), "notes": .string("Línea 1\nLínea 2"), "state": .string("pending"),
                "assignee": .string("me"), "priority": .string("high"),
                "project": .object(["id": .string(projectID), "node": .string("dev"), "name": .string("web")]),
                "due": .object(["day": .string("2026-12-17"), "time": .string("09:30"), "tz": .string("America/Bogota")]),
                "recurrence": .object(["rule": .string("weekly:thu,mon"), "time": .string("09:30"), "tz": .string("America/Bogota")]),
                "source": .object(["kind": .string("whatsapp"), "from": .string("Ana"), "chat": .string("Grupo"),
                                   "chat_id": .string("120363@g.us"), "quote": .string("hazlo\npor favor")]),
            ]),
            event(a, .taskUpdated, at(1), ["notes": .null, "priority": .null, "title": .string("Mal\u{7}"),
                                           "state": .string("bogus"), "assignee": .string("agent")]),
            event(a, .taskUpdated, at(2), [
                "state": .string("review"),
                "due": .object(["day": .string("2026-02-30"), "tz": .string("America/Bogota")]),
                "recurrence": .object(["rule": .string("hourly"), "time": .string("09:30"), "tz": .string("America/Bogota")]),
                "project": .object(["id": .string(projectID), "node": .string("dev")]),
            ]),
            tie1, tie2,
            event(b, .taskCreated, at(0), [
                "title": .string("Sin hora"), "notes": .string("Con \u{1} control"), "state": .string("pending"),
                "due": .object(["day": .string("2027-01-02"), "tz": .string("America/Bogota")]),
                "source": .object(["kind": .string("recurrence"), "ref": .string(a.string)]),
            ]),
            event(b, .taskUpdated, at(4), ["notes": .string("")]),
            event(c, .taskUpdated, at(-10), ["state": .string("done")]),
            event(c, .taskCreated, at(0), ["title": .string("Creada después"), "state": .string("pending")]),
            event(d, .taskUpdated, at(0), ["title": .string("Sin crear"), "state": .string("pending")]),
            event(e, .taskCreated, at(0), ["title": .string("Notas largas"), "notes": .string(String(repeating: "x", count: 20_001)),
                                           "state": .string("pending")]),
        ]
        for item in events {
            let file = home.appendingPathComponent("events/\(item.relativePath).json")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (try item.encodedLine() + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        let output = try Self.python("""
        out = {}
        for tid, t in fold_tasks(sys.argv[1]).items():
            if not t['created'] or not t['title']:
                continue
            out[tid] = {'title': t['title'], 'notes': t['notes'], 'state': t['state'], 'assignee': t['assignee'],
                        'priority': t['priority'], 'project': t['project'], 'due': t['due'], 'source': t['source'],
                        'recurrence': recurrence_value(t['recurrence']) if t['recurrence'] else None,
                        'content': content_of(t)}
        OUT.write(json.dumps(out))
        OUT.close()
        """, argument: home.path)
        let python = try #require(try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        let tasks = WorkFold.tasks(from: events)
        #expect(Set(python.keys) == Set(tasks.map(\.id.string)))
        for task in tasks {
            let mine = NSDictionary(dictionary: Self.shape(task))
            #expect(mine.isEqual(to: python[task.id.string] as? [String: Any] ?? [:]), "\(task.title): \(mine) ≠ \(python[task.id.string] ?? "nada")")
        }
        let first = try #require(tasks.first { $0.id == a })
        #expect(first.title == (tie1.id > tie2.id ? "Primero" : "Segundo") && first.state == .review && first.notes.isEmpty)
    }

    /// La tarea con la forma que imprime el Python (nil = null).
    private static func shape(_ task: WorkTask) -> [String: Any] {
        func value(_ text: String?) -> Any { text.map { $0 as Any } ?? NSNull() }
        var source: Any = NSNull()
        if let item = task.source {
            var object: [String: Any] = ["kind": item.kind]
            if let ref = item.ref { object["ref"] = ref }
            if let from = item.from { object["from"] = from }
            if let chat = item.chat { object["chat"] = chat }
            if let chatID = item.chatID { object["chat_id"] = chatID }
            if let quote = item.quote { object["quote"] = quote }
            source = object
        }
        return [
            "title": task.title, "notes": task.notes, "state": task.state.rawValue, "assignee": task.assignee.rawValue,
            "priority": value(task.priority?.rawValue),
            "project": task.project.map { ["id": $0.id.uuidString, "node": $0.node, "name": $0.name] as Any } ?? NSNull(),
            "due": task.due.map { ["day": $0.day, "time": value($0.time), "tz": $0.zone] as Any } ?? NSNull(),
            "recurrence": task.recurrence.map { ["rule": $0.ruleText, "time": $0.timeText, "tz": $0.zone.identifier] as Any } ?? NSNull(),
            "source": source,
            "content": WorkTaskTrust.content(of: task),
        ]
    }

    // MARK: - Prompt

    @Test("El nodo arma el mismo prompt que la app (orígenes, citas, notas vacías, largas y recortadas)")
    func promptParity() throws {
        // Caracteres de un solo escalar: el nodo recorta por escalares y la app por caracteres, así
        // que con uno compuesto (☕️ = U+2615 U+FE0F) el corte de «notas recortadas» puede caer distinto.
        let long = String(repeating: "Ñandú ☕ ", count: 2_000)
        let sources: [WorkTask.Source?] = [
            nil,
            WorkTask.Source(kind: "whatsapp", ref: "m1", from: "Lina", quote: "  ¿Cambian el logo?\n\nPara el viernes  ",
                            chat: "Equipo web", chatID: "1@g.us"),
            WorkTask.Source(kind: "gmail", ref: "gm:1", from: nil, quote: nil, chat: "Factura"),
            WorkTask.Source(kind: "agent", ref: "x", from: "Claude", quote: String(repeating: "q", count: 600)),
            WorkTask.Source(kind: "manual", ref: nil, from: nil, quote: "no sale"),
            WorkTask.Source(kind: "recurrence", ref: ULID().string, from: nil, quote: nil),
            WorkTask.Source(kind: "telegram", ref: nil, from: "Ana", quote: "hola"),
        ]
        let notes = ["", "  Una línea  ", "Varias\nlíneas\n\n- con lista", long, String(repeating: "a", count: 12_100)]
        let titles = ["Arreglar el login", String(repeating: "Título muy largo ", count: 6), "«Comillas» y 'simples' \\ barra"]
        var cases: [[String: Any]] = []
        var expected: [(prompt: String, title: String)] = []
        for (index, source) in sources.enumerated() {
            for note in notes {
                let title = titles[(index + note.count) % titles.count]
                var task = WorkInbox.task(from: WorkProposal(id: ULID(), kind: .task, title: title, detail: note, project: nil,
                                                             priority: nil, due: nil, source: source, suggestedReply: nil,
                                                             followupOf: nil, confidence: nil, createdAt: Date(),
                                                             createdBy: Self.device, status: .open))
                task.notes = note
                var object: [String: Any] = ["kind": source?.kind ?? "manual"]
                if let source {
                    if let from = source.from { object["from"] = from }
                    if let chat = source.chat { object["chat"] = chat }
                    if let quote = source.quote { object["quote"] = quote }
                }
                cases.append(["title": title, "notes": note, "source": source == nil ? NSNull() : object])
                expected.append((WorkTaskLaunch.prompt(for: task), WorkTaskLaunch.agentTitle(task)))
            }
        }
        let output = try Self.python("""
        out = [{'prompt': task_prompt(c['title'], c['notes'], c['source']), 'title': agent_title(c['title'])}
               for c in json.load(open(sys.argv[1]))]
        OUT.write(json.dumps(out))
        OUT.close()
        """, input: try JSONSerialization.data(withJSONObject: cases))
        let results = try #require(try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [[String: String]])
        #expect(results.count == expected.count)
        for (index, result) in results.enumerated() where index < expected.count {
            #expect(result["prompt"] == expected[index].prompt, "caso \(index)")
            #expect(result["title"] == expected[index].title, "caso \(index)")
        }
        #expect(expected.allSatisfy { $0.prompt.utf8.count <= ClaudeTaskAgentScripts.maxPromptBytes })
        #expect(expected.contains { $0.prompt.contains("… (notas recortadas)") })
    }

    // MARK: - Políticas del log

    @Test("Cubre la tarea y sus repeticiones: la más cercana y, en la misma tarea, la más reciente; quitada o sin firma, nada")
    func coveringPolicies() throws {
        let signer = WorkSoftwareSigner.generate()
        let recurrence = try #require(WorkRecurrence(rule: "daily", time: "08:00", zone: "America/Bogota"))
        let project = WorkTask.ProjectRef(id: UUID(), node: "dev", name: "web")
        let root = ULID(), middle = ULID(), last = ULID(), stranger = ULID(), orphan = ULID(), missing = ULID()
        func created(_ id: ULID, parent: ULID?) -> WorkEvent {
            var data: [String: JSONValue] = ["title": .string("Informe"), "state": .string("pending"),
                                             "project": WorkTaskActions.value(project), "recurrence": WorkTaskActions.value(recurrence)]
            if let parent { data["source"] = WorkTaskActions.value(WorkTask.Source(kind: "recurrence", ref: parent.string, from: nil, quote: nil)) }
            return WorkEvent(ts: Date(), task: id, kind: .taskCreated, by: Self.device, data: data)
        }
        let base = [created(root, parent: nil), created(middle, parent: root), created(last, parent: middle),
                    created(stranger, parent: nil), created(orphan, parent: missing)]
        let tasks = WorkFold.tasks(from: base)
        func task(_ id: ULID) throws -> WorkTask { try #require(tasks.first { $0.id == id }) }
        func policy(on id: ULID, at seconds: Double) throws -> WorkTaskTrust {
            let item = try task(id == missing ? orphan : id)
            let made = try WorkTaskTrust.make(task: item, project: project.id, node: "dev", variant: "0123456789ab", push: true,
                                              device: "mac-test", keyID: signer.keyID, now: Date(timeIntervalSince1970: 1_797_433_200 + seconds))
            return id == missing ? try #require(WorkTaskTrust(payload: try made.payload().replacing(orphan.string, with: missing.string))) : made
        }
        let older = try policy(on: root, at: 0), newer = try policy(on: root, at: 60), near = try policy(on: middle, at: 0)
        let remote = try policy(on: missing, at: 0)
        var events = base
        for item in [older, newer, near, remote] { events.append(try WorkTrustSigning.event(item, signer: signer, by: Self.device)) }
        // Sin firma no cuenta.
        let unsigned = try policy(on: stranger, at: 0)
        let signedOne = try WorkTrustSigning.event(unsigned, signer: signer, by: Self.device)
        events.append(WorkEvent(ts: signedOne.ts, task: stranger, kind: .policySet, by: Self.device, data: signedOne.data))

        var policies = WorkTrustFold.policies(from: events)
        #expect(policies.count == 4)
        #expect(WorkTrustFold.covering(try task(root), tasks: tasks, policies: policies)?.id == newer.id)
        #expect(WorkTrustFold.covering(try task(last), tasks: tasks, policies: policies)?.id == near.id)
        #expect(WorkTrustFold.covering(try task(stranger), tasks: tasks, policies: policies) == nil)
        #expect(WorkTrustFold.covering(try task(orphan), tasks: tasks, policies: policies)?.id == remote.id)

        events.append(WorkTrustSigning.removal(near, by: Self.device))
        events.append(WorkTrustSigning.removal(newer, by: Self.device))
        policies = WorkTrustFold.policies(from: events)
        #expect(policies.first { $0.id == near.id }?.removed == true)
        #expect(WorkTrustFold.covering(try task(last), tasks: tasks, policies: policies)?.id == older.id)

        // Lo firmado se relee tal cual y el texto lanzado no lleva origen ni comentarios.
        let reread = try #require(WorkTaskTrust(payload: try older.payload()))
        let middleTask = try task(middle)
        #expect(reread == older && older.matches(middleTask) && older.title == "Informe")
        #expect(!older.prompt.contains("Origen:") && older.prompt.hasSuffix(WorkTaskLaunch.instructions + "\n"))
        #expect(throws: WorkTaskTrustError.notRecurring) {
            var single = try task(root)
            single.recurrence = nil
            _ = try WorkTaskTrust.make(task: single, project: project.id, node: "dev", variant: "0123456789ab", push: true,
                                       device: "mac-test", keyID: signer.keyID)
        }
    }
}

extension WorkTrustTests {

    @Test("Chats de confianza: firmadas, en su propio hilo, la más reciente cubre; quitada, de otro chat o sin firma, nada")
    func chatPolicies() throws {
        let project = UUID(), other = UUID()
        let signer = WorkSoftwareSigner.generate()
        let chat = WorkTask.Source(kind: "whatsapp", ref: "m1", from: "Lina", quote: "hola", chat: "Equipo", chatID: "1@g.us")
        func policy(at seconds: Double, push: Bool = true, source: WorkTask.Source? = nil) throws -> WorkSourceTrust {
            try WorkSourceTrust.make(source: source ?? chat, project: project, node: "dev", variant: "0123456789ab", push: push,
                                     device: "mac-test", keyID: signer.keyID, now: Date(timeIntervalSince1970: 1_797_400_000 + seconds))
        }
        let older = try policy(at: 0), newer = try policy(at: 60, push: false), gone = try policy(at: 120)
        let events = [
            try WorkTrustSigning.event(older, signer: signer, by: Self.device),
            try WorkTrustSigning.event(newer, signer: signer, by: Self.device),
            try WorkTrustSigning.event(gone, signer: signer, by: Self.device),
            WorkTrustSigning.removal(gone, by: Self.device),
        ]
        let policies = WorkTrustFold.sourcePolicies(from: events)
        #expect(policies.map(\.id) == [older.id, newer.id, gone.id])
        #expect(WorkTrustFold.covering(chat, project: project, policies: policies) == newer)
        #expect(WorkTrustFold.policies(from: events).isEmpty)
        #expect(events[0].task == older.id && events[0].data["type"]?.stringValue == "trust.source")

        var otherChat = chat
        otherChat.chatID = "2@g.us"
        var gmail = chat
        gmail.kind = "gmail"
        var unnamed = chat
        unnamed.chatID = nil
        #expect(WorkTrustFold.covering(otherChat, project: project, policies: policies) == nil)
        #expect(WorkTrustFold.covering(chat, project: other, policies: policies) == nil)
        #expect(WorkTrustFold.covering(gmail, project: project, policies: policies) == nil)
        #expect(WorkTrustFold.covering(nil, project: project, policies: policies) == nil)

        // Sin firma, en otro hilo o con otro tipo: no cuenta.
        var unsigned = events[0]
        unsigned = WorkEvent(ts: unsigned.ts, task: unsigned.task, kind: .policySet, by: Self.device, data: unsigned.data)
        let moved = WorkEvent(ts: events[1].ts, task: ULID(), kind: .policySet, by: Self.device, data: events[1].data, sig: events[1].sig)
        #expect(WorkTrustFold.sourcePolicies(from: [unsigned, moved]).isEmpty)

        // El cuerpo firmado se relee igual; sin id de chat o de otra fuente no se puede firmar.
        let raw = try older.payload()
        #expect(WorkSourceTrust(payload: raw) == older)
        #expect(String(decoding: raw, as: UTF8.self).contains("\"chat\":\"1@g.us\""))
        #expect(throws: WorkSourceTrustError.noChat) { _ = try policy(at: 0, source: unnamed) }
        #expect(throws: WorkSourceTrustError.noChat) { _ = try policy(at: 0, source: gmail) }
    }
}

private extension Data {
    func replacing(_ old: String, with new: String) -> Data {
        Data(String(decoding: self, as: UTF8.self).replacingOccurrences(of: old, with: new).utf8)
    }
}
