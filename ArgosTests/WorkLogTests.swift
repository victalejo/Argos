//
//  WorkLogTests.swift
//  ArgosTests
//
//  Log de trabajo de Argos 3.0: ULID, formato y validación de eventos, plegado a tareas
//  (gana el último por campo, sin depender del orden de llegada) y tareas recurrentes.
//

import Foundation
import Testing
@testable import Argos

@Suite("Log de trabajo")
struct WorkLogTests {

    /// Aleatoriedad fija para ULID reproducibles.
    private struct FixedGenerator: RandomNumberGenerator {
        var value: UInt64
        mutating func next() -> UInt64 {
            value &+= 0x9E37_79B9_7F4A_7C15
            return value
        }
    }

    private func date(_ text: String) -> Date {
        guard let value = WorkEventRules.parse(text) else { Issue.record("fecha mal escrita: \(text)"); return Date() }
        return value
    }

    private let device = WorkEvent.Actor(kind: "device", id: "mac")
    private let phone = WorkEvent.Actor(kind: "device", id: "iphone")

    private func event(_ kind: WorkEvent.Kind, task: ULID, at time: String, by actor: WorkEvent.Actor? = nil,
                       _ data: [String: JSONValue] = [:]) -> WorkEvent {
        let seed = (time + kind.rawValue + (actor ?? device).id).utf8
            .reduce(UInt64(1_469_598_103_934_665_603)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        var generator = FixedGenerator(value: seed)
        let when = date(time)
        return WorkEvent(id: ULID(date: when, using: &generator), ts: when, task: task, kind: kind,
                         by: actor ?? device, data: data)
    }

    // MARK: - ULID

    @Test("Un ULID nuevo es válido, guarda su hora y ordena por tiempo")
    func ulidRoundTrip() throws {
        let earlier = date("2026-12-16T18:00:00.123Z")
        let later = date("2026-12-16T18:00:00.124Z")
        var generator = FixedGenerator(value: 42)
        let first = ULID(date: earlier, using: &generator)
        let second = ULID(date: later, using: &generator)
        #expect(first.string.count == 26)
        #expect(ULID(first.string) == first)
        #expect(abs(first.date.timeIntervalSince(earlier)) < 0.001)
        #expect(first < second)
        #expect(ULID() != ULID())
    }

    @Test("Los ULID de un mismo milisegundo crecen en el orden en que se piden")
    func ulidMonotonic() {
        let now = date("2026-12-16T18:00:00.123Z")
        let ids = (0..<500).map { _ in ULID.monotonic(date: now) }
        #expect(zip(ids, ids.dropFirst()).allSatisfy { $0 < $1 })
        #expect(ids.allSatisfy { ULID($0.string) == $0 })
        #expect(abs(ids[0].date.timeIntervalSince(now)) < 0.001 || ids[0].date > now)
    }

    @Test("Rechaza ULID mal formados", arguments: [
        "", "01JF000000000000000000000", "01JF00000000000000000000001", "01jf0000000000000000000001",
        "01JF000000000000000000000I", "81JF0000000000000000000001", "01JF00000000000000000000/1",
    ])
    func ulidRejects(_ text: String) {
        #expect(ULID(text) == nil)
    }

    // MARK: - Eventos

    @Test("Un evento se escribe en una línea y se vuelve a leer igual")
    func eventRoundTrip() throws {
        let task = ULID(date: date("2026-12-16T18:00:00Z"))
        let original = event(.taskCreated, task: task, at: "2026-12-16T18:00:00.250Z",
                             ["title": .string("Rotar la clave de Dentalink"), "priority": .string("high")])
        let line = try original.encodedLine()
        #expect(!line.contains("\n"))
        #expect(line.contains("\"v\":1"))
        let decoded = try WorkEvent.decode(Data(line.utf8), path: original.relativePath).get()
        #expect(decoded == original)
        #expect(original.relativePath == "2026-12/\(original.id.string)")
    }

    @Test("La hora viaja con milisegundos exactos")
    func timestampPrecision() throws {
        let now = Date()
        let created = WorkEvent(task: nil, kind: .taskComment, by: device)
        let decoded = try WorkEvent.decode(Data(try created.encodedLine().utf8)).get()
        #expect(decoded.ts == created.ts)
        #expect(abs(created.ts.timeIntervalSince(now)) < 1)
        #expect(WorkEventRules.format(date("2026-12-16T18:00:00.5Z")) == "2026-12-16T18:00:00.500Z")
        #expect(WorkEventRules.format(date("2026-12-16T18:00:00Z")) == "2026-12-16T18:00:00.000Z")
        #expect(WorkEventRules.parse("2026-12-16T18:00:00.123456789Z") == WorkEventRules.parse("2026-12-16T18:00:00.123Z"))
        #expect(WorkEventRules.parse("2026-12-16T18:00:00+02:00") == nil)
        #expect(WorkEventRules.parse("2026-12-16T18:00:00.Z") == nil)
        #expect(WorkEventRules.parse("2026-12-16T18:00:00.1a3Z") == nil)
    }

    @Test("Ignora los campos desconocidos y conserva los tipos nuevos")
    func eventForwardCompatible() throws {
        let line = #"{"v":1,"id":"01JF0000000000000000000001","ts":"2026-12-16T18:00:00Z","task":"01JF0000000000000000000002","kind":"handoff.sent","by":{"kind":"worker","id":"dev-pro"},"data":{"summary":"ok"},"nuevo":{"x":1}}"#
        let decoded = try WorkEvent.decode(Data(line.utf8)).get()
        #expect(decoded.kind == .other("handoff.sent"))
        #expect(decoded.data["summary"]?.stringValue == "ok")
    }

    @Test("Rechaza lo que no es un evento válido de esta versión")
    func eventRejects() {
        func reason(_ line: String, path: String? = nil) -> WorkEventRules.Rejection? {
            if case .failure(let rejection) = WorkEvent.decode(Data(line.utf8), path: path) { return rejection }
            return nil
        }
        let base = #"{"v":1,"id":"01JF0000000000000000000001","ts":"2026-12-16T18:00:00Z","task":"01JF0000000000000000000002","kind":"task.created","by":{"kind":"device","id":"mac"}}"#
        #expect(reason(base) == nil)
        #expect(reason(base.replacingOccurrences(of: #""v":1"#, with: #""v":2"#)) == .unsupportedVersion(2))
        #expect(reason(base.replacingOccurrences(of: "01JF0000000000000000000001", with: "nope")) == .badID)
        #expect(reason(base.replacingOccurrences(of: "2026-12-16T18:00:00Z", with: "ayer")) == .badTimestamp)
        #expect(reason(base.replacingOccurrences(of: "task.created", with: "Task Created")) == .badKind)
        #expect(reason(base.replacingOccurrences(of: #""id":"mac""#, with: #""id":"m\nac""#)) == .badActor)
        #expect(reason("no es json") == .malformed)
        #expect(reason(String(repeating: " ", count: WorkEventRules.maxBytes + 1)) == .tooLarge)
        // Un archivo no puede hacerse pasar por otro evento.
        let id = ULID("01JF0000000000000000000001")
        let month = id.map(WorkEventRules.month(of:)) ?? ""
        #expect(reason(base, path: "\(month)/01JF0000000000000000000001") == nil)
        #expect(reason(base, path: "\(month)/01JF0000000000000000000009") == .pathMismatch)
    }

    // MARK: - Plegado

    @Test("Crear y actualizar: gana el último cambio de cada campo")
    func foldLastWriterWins() throws {
        let task = ULID(date: date("2026-12-16T18:00:00Z"))
        let projectID = UUID()
        let events = [
            event(.taskCreated, task: task, at: "2026-12-16T18:00:00Z", [
                "title": .string("Alertas de cotización por sede"),
                "project": .object(["id": .string(projectID.uuidString), "node": .string("vic"), "name": .string("pamela")]),
                "priority": .string("normal"),
                "source": .object(["kind": .string("whatsapp"), "from": .string("María Fernanda"), "quote": .string("que llegue a la sede")]),
            ]),
            event(.taskUpdated, task: task, at: "2026-12-16T18:05:00Z", by: phone, ["priority": .string("high")]),
            event(.taskUpdated, task: task, at: "2026-12-16T18:10:00Z", ["state": .string("blocked"), "blocked_reason": .string("Faltan los WhatsApp de cada sede")]),
            event(.taskComment, task: task, at: "2026-12-16T18:11:00Z", by: phone, ["text": .string("Pedí los números a Lina")]),
        ]
        let tasks = WorkFold.tasks(from: events)
        let folded = try #require(tasks.first)
        #expect(tasks.count == 1)
        #expect(folded.title == "Alertas de cotización por sede")
        #expect(folded.project == WorkTask.ProjectRef(id: projectID, node: "vic", name: "pamela"))
        #expect(folded.priority == .high)
        #expect(folded.state == .blocked)
        #expect(folded.blockedReason == "Faltan los WhatsApp de cada sede")
        #expect(folded.source?.kind == "whatsapp")
        #expect(folded.comments.map(\.text) == ["Pedí los números a Lina"])
        #expect(folded.createdBy == device)
        #expect(folded.updatedAt == date("2026-12-16T18:11:00Z"))
    }

    @Test("El resultado no depende del orden en que llegan los eventos")
    func foldOrderIndependent() {
        let task = ULID(date: date("2026-12-16T18:00:00Z"))
        let events = [
            event(.taskCreated, task: task, at: "2026-12-16T18:00:00Z", ["title": .string("A")]),
            event(.taskUpdated, task: task, at: "2026-12-16T18:01:00Z", ["title": .string("B"), "state": .string("running")]),
            event(.taskUpdated, task: task, at: "2026-12-16T18:02:00Z", by: phone, ["state": .string("done")]),
            event(.taskComment, task: task, at: "2026-12-16T18:03:00Z", ["text": .string("hecho")]),
        ]
        let expected = WorkFold.tasks(from: events)
        for _ in 0..<20 {
            #expect(WorkFold.tasks(from: events.shuffled()) == expected)
        }
        #expect(expected.first?.title == "B")
        #expect(expected.first?.state == .done)
    }

    @Test("Un valor no válido no borra el anterior; null sí borra los opcionales")
    func foldInvalidAndNull() throws {
        let task = ULID(date: date("2026-12-16T18:00:00Z"))
        let tasks = WorkFold.tasks(from: [
            event(.taskCreated, task: task, at: "2026-12-16T18:00:00Z", ["title": .string("Tarea"), "priority": .string("high"),
                                                                     "due": .object(["day": .string("2026-12-20"), "tz": .string("America/Bogota")])]),
            event(.taskUpdated, task: task, at: "2026-12-16T18:01:00Z", ["state": .string("hecha"), "title": .string("   "),
                                                                     "due": .object(["day": .string("2026-02-30"), "tz": .string("America/Bogota")])]),
            event(.taskUpdated, task: task, at: "2026-12-16T18:02:00Z", ["priority": .null]),
        ])
        let folded = try #require(tasks.first)
        #expect(folded.state == .pending)
        #expect(folded.title == "Tarea")
        #expect(folded.due == WorkTask.Due(day: "2026-12-20", time: nil, zone: "America/Bogota"))
        #expect(folded.priority == nil)
    }

    @Test("Sin task.created no hay tarea; con relojes desfasados gana la hora del evento")
    func foldOrphansAndSkew() throws {
        let orphan = ULID(date: date("2026-12-16T17:00:00Z"))
        let skewed = ULID(date: date("2026-12-16T18:00:00Z"))
        let tasks = WorkFold.tasks(from: [
            event(.taskUpdated, task: orphan, at: "2026-12-16T17:00:00Z", ["title": .string("Huérfana")]),
            // El iPhone con el reloj atrasado actualiza «antes» de que el Mac la cree.
            event(.taskUpdated, task: skewed, at: "2026-12-16T17:59:00Z", by: phone, ["state": .string("done"), "title": .string("Viejo")]),
            event(.taskCreated, task: skewed, at: "2026-12-16T18:00:00Z", ["title": .string("Nuevo")]),
            event(.other("proposal.created"), task: skewed, at: "2026-12-16T18:01:00Z", ["title": .string("Ignorado")]),
        ])
        #expect(tasks.map(\.id) == [skewed])
        let folded = try #require(tasks.first)
        #expect(folded.title == "Nuevo")
        #expect(folded.state == .done)
    }

    @Test("El motivo de bloqueo solo se muestra mientras está bloqueada")
    func foldBlockedReason() throws {
        let task = ULID(date: date("2026-12-16T18:00:00Z"))
        let tasks = WorkFold.tasks(from: [
            event(.taskCreated, task: task, at: "2026-12-16T18:00:00Z", ["title": .string("T"), "state": .string("blocked"), "blocked_reason": .string("Esperando")]),
            event(.taskUpdated, task: task, at: "2026-12-16T18:01:00Z", ["state": .string("pending")]),
        ])
        #expect(try #require(tasks.first).blockedReason == nil)
    }

    // MARK: - Recurrencia

    @Test("Lee y vuelve a escribir las reglas de repetición")
    func recurrenceParse() throws {
        let weekly = try #require(WorkRecurrence(rule: "weekly:thu,mon", time: "09:30", zone: "America/Bogota"))
        #expect(weekly.ruleText == "weekly:mon,thu")
        #expect(weekly.timeText == "09:30")
        #expect(WorkRecurrence(rule: "monthly:31", time: "08:00", zone: "UTC") != nil)
        #expect(WorkRecurrence(rule: "weekly:lun", time: "09:00", zone: "UTC") == nil)
        #expect(WorkRecurrence(rule: "monthly:32", time: "09:00", zone: "UTC") == nil)
        #expect(WorkRecurrence(rule: "daily", time: "24:00", zone: "UTC") == nil)
        #expect(WorkRecurrence(rule: "daily", time: "9:00", zone: "UTC") == nil)
        #expect(WorkRecurrence(rule: "daily", time: "09:00", zone: "Marte/Olympus") == nil)
    }

    @Test("Calcula la siguiente vez en la zona de la tarea")
    func recurrenceNext() throws {
        let daily = try #require(WorkRecurrence(rule: "daily", time: "09:00", zone: "America/Bogota"))
        // 13:00 en Bogotá (18:00 UTC): la siguiente es mañana a las 9 (14:00 UTC).
        #expect(daily.next(after: date("2026-12-16T18:00:00Z")) == date("2026-12-17T14:00:00Z"))
        // 08:00 en Bogotá: hoy a las 9.
        #expect(daily.next(after: date("2026-12-16T13:00:00Z")) == date("2026-12-16T14:00:00Z"))

        let weekly = try #require(WorkRecurrence(rule: "weekly:mon,thu", time: "09:00", zone: "America/Bogota"))
        // Miércoles 16 → jueves 17.
        #expect(weekly.next(after: date("2026-12-16T18:00:00Z")) == date("2026-12-17T14:00:00Z"))
        // Jueves 17 después de las 9 → lunes 21.
        #expect(weekly.next(after: date("2026-12-17T15:00:00Z")) == date("2026-12-21T14:00:00Z"))

        let monthly = try #require(WorkRecurrence(rule: "monthly:31", time: "09:00", zone: "UTC"))
        // En febrero, el último día.
        #expect(monthly.next(after: date("2027-02-01T00:00:00Z")) == date("2027-02-28T09:00:00Z"))
        #expect(monthly.next(after: date("2027-02-28T10:00:00Z")) == date("2027-03-31T09:00:00Z"))
    }

    @Test("Con cambio de hora conserva la hora local")
    func recurrenceDaylightSaving() throws {
        let daily = try #require(WorkRecurrence(rule: "daily", time: "09:00", zone: "Europe/Madrid"))
        // El 28-03-2027 Madrid pasa de UTC+1 a UTC+2.
        #expect(daily.next(after: date("2027-03-27T09:00:00Z")) == date("2027-03-28T07:00:00Z"))
    }
}
