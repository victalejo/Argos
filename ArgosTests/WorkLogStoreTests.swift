//
//  WorkLogStoreTests.swift
//  ArgosTests
//
//  `WorkLogStore` y `WorkTaskActions` contra el `argos-work` real en un `$HOME` temporal:
//  lo escrito sin servidor se entrega después, dos dispositivos convergen y una tarea
//  recurrente cerrada deja la siguiente.
//

import Foundation
import Testing
@testable import Argos

/// `WorkTransport` con el `sh` del Mac sobre un `$HOME` temporal.
struct LocalWorkTransport: WorkTransport {
    let home: URL

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        let result = try LocalShell.run(command, home: home)
        return WorkCommandOutput(stdout: result.stdout, stderr: result.stderr, exitCode: Int(result.exitCode))
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        let file = home.appendingPathComponent(".stdin-\(UUID().uuidString)")
        try input.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try LocalShell.run("{ \(command); } < \(ShellQuoting.singleQuoted(file.path))", home: home)
        guard let line = result.stdout.split(separator: "\n").first(where: { $0.hasPrefix("ARGOS_WORK_") }) else {
            throw WorkLogError.failed(result.stderr)
        }
        return String(line)
    }
}

/// Como `LocalWorkTransport`, pero la primera lectura del log falla (servidor que no responde).
final class FlakyListTransport: WorkTransport, @unchecked Sendable {
    private let base: LocalWorkTransport
    private let lock = NSLock()
    private var failed = false

    init(home: URL) { base = LocalWorkTransport(home: home) }

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        let fail: Bool = lock.withLock {
            guard !failed, command.contains(" list ") else { return false }
            failed = true
            return true
        }
        if fail { throw WorkLogError.failed("sin respuesta") }
        return try await base.runWorkCommand(command)
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        try await base.runWorkCommand(command, input: input)
    }
}

@MainActor
@Suite("Log de trabajo: almacén del dispositivo", .serialized)
struct WorkLogStoreTests {

    private let mac = WorkEvent.Actor(kind: "device", id: "mac-test")
    private let phone = WorkEvent.Actor(kind: "device", id: "ios-test")

    private func status(_ home: URL) async throws -> WorkLogStatus? {
        let output = try await LocalWorkTransport(home: home).runWorkCommand(WorkScript.statusCommand)
        return WorkLogReading.status(output.stdout.split(separator: "\n").map(String.init))
    }

    @Test("Lo creado sin servidor se entrega en el siguiente sondeo y otro dispositivo lo lee")
    func offlineThenDelivered() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let server = UUID()
        let client = WorkLogClient(transport: LocalWorkTransport(home: home))

        let store = WorkLogStore(actor: mac, fileURL: nil)
        let id = try #require(store.create(WorkTaskDraft(title: "Llamar a Lina")))
        #expect(store.tasks.map(\.id) == [id])
        #expect(store.unsentCount == 1)

        // Primer sondeo: el script aún no está (estado nil) → se instala al entregar.
        await store.absorb(status: nil, serverID: server, client: client)
        #expect(store.unsentCount == 0)
        let afterDelivery = try #require(try await status(home))
        #expect(afterDelivery.seq == 1)

        let other = WorkLogStore(actor: phone, fileURL: nil)
        await other.absorb(status: afterDelivery, serverID: server, client: client)
        #expect(other.tasks.map(\.title) == ["Llamar a Lina"])

        // El otro dispositivo la cierra; el primero lo ve en su siguiente sondeo.
        let task = try #require(other.task(id))
        other.setState(.done, of: task)
        await other.absorb(status: try await status(home), serverID: server, client: client)
        await store.absorb(status: try await status(home), serverID: server, client: client)
        #expect(store.task(id)?.state == .done)
    }

    @Test("Un fallo al leer el log no se queda pegado: la siguiente lectura buena lo quita")
    func readErrorClears() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let server = UUID()
        let writer = WorkLogStore(actor: phone, fileURL: nil)
        writer.create(WorkTaskDraft(title: "Llamar a Lina"))
        await writer.absorb(status: nil, serverID: server, client: WorkLogClient(transport: LocalWorkTransport(home: home)))

        let store = WorkLogStore(actor: mac, fileURL: nil)
        let client = WorkLogClient(transport: FlakyListTransport(home: home))
        await store.absorb(status: try await status(home), serverID: server, client: client)
        #expect(store.lastError != nil)
        #expect(store.tasks.isEmpty)
        await store.absorb(status: try await status(home), serverID: server, client: client)
        #expect(store.lastError == nil)
        #expect(store.tasks.map(\.title) == ["Llamar a Lina"])
    }

    @Test("Con stdin abierto (como el canal SSH, que no lo cierra) la entrega responde en seguida")
    func appendWithOpenStdin() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let event = try #require(WorkTaskActions.create(WorkTaskDraft(title: "Llamar a Lina"), by: mac))
        let lines = try WorkScript.appendLine(event) + "\n"
        let command = SSHService.boundedInput("\(WorkScript.installCommand) && \(WorkScript.appendCommand)",
                                             byteCount: lines.utf8.count)
        // Quien escribe deja stdin abierto 30 s (como el canal hasta tener la respuesta).
        let script = """
        f="$HOME/stdin.fifo"; mkfifo "$f"
        ( printf '%s' \(ShellQuoting.singleQuoted(lines)); exec sleep 30 ) > "$f" & w=$!
        { \(command); } < "$f"; kill "$w" 2>/dev/null
        """
        let clock = SuspendingClock()
        let start = clock.now
        let result = try LocalShell.run(script, home: home)
        #expect(result.stdout.contains("ARGOS_WORK_APPENDED 1 0 0"), "salida: \(result.stdout) \(result.stderr)")
        #expect(start.duration(to: clock.now) < .seconds(10))
    }

    @Test("La copia local conserva tareas, cursores y lo pendiente")
    func persistence() async throws {
        let folder = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(folder) }
        let file = folder.appendingPathComponent("work-log.json")
        let first = WorkLogStore(actor: mac, fileURL: file)
        first.create(WorkTaskDraft(title: "Pendiente sin red"))
        let reopened = WorkLogStore(actor: mac, fileURL: file)
        #expect(reopened.tasks.map(\.title) == ["Pendiente sin red"])
        #expect(reopened.unsentCount == 1)
    }

    @Test("Si el log del servidor se rehace, se vuelve a leer desde el principio")
    func serverReset() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let server = UUID()
        let client = WorkLogClient(transport: LocalWorkTransport(home: home))
        let writer = WorkLogStore(actor: mac, fileURL: nil)
        writer.create(WorkTaskDraft(title: "Uno"))
        await writer.absorb(status: nil, serverID: server, client: client)
        let reader = WorkLogStore(actor: phone, fileURL: nil)
        await reader.absorb(status: try await status(home), serverID: server, client: client)
        #expect(reader.tasks.count == 1)

        try FileManager.default.removeItem(at: home.appendingPathComponent(".config/argos/work"))
        let again = WorkLogStore(actor: mac, fileURL: nil)
        again.create(WorkTaskDraft(title: "Dos"))
        await again.absorb(status: nil, serverID: server, client: client)
        await reader.absorb(status: try await status(home), serverID: server, client: client)
        #expect(Set(reader.tasks.map(\.title)) == ["Uno", "Dos"])
    }

    // MARK: - Acciones

    @Test("Cerrar una recurrente deja la siguiente con su fecha")
    func recurringCompletion() throws {
        let recurrence = try #require(WorkRecurrence(rule: "weekly:mon,thu", time: "09:00", zone: "America/Bogota"))
        let now = try #require(WorkEventRules.parse("2026-12-16T18:00:00Z"))
        let created = try #require(WorkTaskActions.create(
            WorkTaskDraft(title: "Revisar cotizaciones", recurrence: recurrence), by: mac, now: now))
        let task = try #require(WorkFold.tasks(from: [created]).first)
        let events = WorkTaskActions.setState(.done, of: task, by: mac, now: now)
        let tasks = WorkFold.tasks(from: [created] + events)
        #expect(tasks.count == 2)
        let next = try #require(tasks.first { $0.id != task.id })
        #expect(next.title == "Revisar cotizaciones")
        #expect(next.state == .pending)
        #expect(next.due == WorkTask.Due(day: "2026-12-17", time: "09:00", zone: "America/Bogota"))
        #expect(next.source?.kind == "recurrence")
        #expect(tasks.first { $0.id == task.id }?.state == .done)
        // Cerrarla otra vez no crea otra.
        let closed = try #require(tasks.first { $0.id == task.id })
        #expect(WorkTaskActions.setState(.done, of: closed, by: mac, now: now).count == 1)
    }

    @Test("Editar solo escribe lo que cambia y vaciar borra")
    func editWritesChanges() throws {
        let created = try #require(WorkTaskActions.create(
            WorkTaskDraft(title: "Tarea", notes: "algo", priority: .high), by: mac))
        let task = try #require(WorkFold.tasks(from: [created]).first)
        #expect(WorkTaskActions.edit(task, to: WorkTaskActions.draft(of: task), by: mac) == nil)
        var draft = WorkTaskActions.draft(of: task)
        draft.notes = "  "
        draft.priority = nil
        let edit = try #require(WorkTaskActions.edit(task, to: draft, by: mac))
        #expect(Set(edit.data.keys) == ["notes", "priority"])
        let folded = try #require(WorkFold.tasks(from: [created, edit]).first)
        #expect(folded.notes.isEmpty)
        #expect(folded.priority == nil)
        #expect(WorkTaskActions.create(WorkTaskDraft(title: "   "), by: mac) == nil)
        #expect(WorkTaskActions.comment("  ", on: task, by: mac) == nil)
    }

    @Test("La fecha límite sin hora vence al final del día en su zona")
    func deadline() throws {
        let allDay = try #require(WorkCalendar.deadline(of: WorkTask.Due(day: "2026-12-16", time: nil, zone: "America/Bogota")))
        #expect(allDay == WorkEventRules.parse("2026-12-17T04:59:59Z"))
        let timed = try #require(WorkCalendar.deadline(of: WorkTask.Due(day: "2026-12-16", time: "09:30", zone: "UTC")))
        #expect(timed == WorkEventRules.parse("2026-12-16T09:30:00Z"))
        #expect(WorkCalendar.day(of: allDay, in: TimeZone(identifier: "America/Bogota")!) == "2026-12-16")
    }
}
