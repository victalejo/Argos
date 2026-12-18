//
//  WorkTaskListingTests.swift
//  ArgosTests
//
//  Qué entra en Hoy, Pendientes, un proyecto y Hechas, y en qué orden.
//

import Foundation
import Testing
@testable import Argos

@Suite("Log de trabajo: listados")
struct WorkTaskListingTests {

    private let actor = WorkEvent.Actor(kind: "device", id: "mac-test")
    private let bogota = TimeZone(identifier: "America/Bogota")!
    private let pamela = WorkTask.ProjectRef(id: UUID(), node: "vic", name: "pamela")
    private let argos = WorkTask.ProjectRef(id: UUID(), node: "dev", name: "Argos")

    private func date(_ text: String) -> Date { WorkEventRules.parse(text) ?? Date() }

    private func task(_ title: String, due day: String? = nil, time: String? = nil, state: WorkTask.State = .pending,
                      priority: WorkTask.Priority? = nil, project: WorkTask.ProjectRef? = nil,
                      created: String = "2026-12-10T12:00:00Z", updated: String? = nil) -> WorkTask {
        WorkTask(id: ULID(date: date(created)), title: title, notes: "", project: project, state: state, blockedReason: nil,
                 priority: priority, due: day.map { WorkTask.Due(day: $0, time: time, zone: "America/Bogota") },
                 recurrence: nil, assignee: .me, source: nil, createdAt: date(created), createdBy: actor,
                 updatedAt: date(updated ?? created), comments: [])
    }

    @Test("Hoy: lo que vence hoy, lo vencido y lo que está en marcha o bloqueado")
    func today() {
        let now = date("2026-12-16T18:00:00Z")  // 13:00 en Bogotá
        let all = [
            task("Mañana", due: "2026-12-17"),
            task("Hoy por la tarde", due: "2026-12-16", time: "17:00"),
            task("Vencida", due: "2026-12-14"),
            task("En marcha", state: .running),
            task("Sin fecha"),
            task("Hecha hoy", due: "2026-12-16", state: .done),
        ]
        let titles = WorkTaskListing.tasks(all, filter: .today, now: now, zone: bogota).map(\.title)
        #expect(titles == ["Vencida", "Hoy por la tarde", "En marcha"])
        #expect(WorkTaskListing.isOverdue(all[2], now: now))
        #expect(!WorkTaskListing.isOverdue(all[1], now: now))
    }

    @Test("Pendientes: por fecha, luego prioridad, y agrupadas por proyecto")
    func openGroups() {
        let all = [
            task("Normal sin fecha", project: pamela, created: "2026-12-01T00:00:00Z"),
            task("Alta sin fecha", priority: .high, project: pamela, created: "2026-12-05T00:00:00Z"),
            task("Con fecha", due: "2026-12-20", project: argos),
            task("Suelta"),
            task("Descartada", state: .dropped, project: argos),
        ]
        let open = WorkTaskListing.tasks(all, filter: .open)
        #expect(open.map(\.title) == ["Con fecha", "Alta sin fecha", "Normal sin fecha", "Suelta"])
        let groups = WorkTaskListing.groups(open)
        #expect(groups.map { $0.project?.name } == ["Argos", "pamela", nil])
        #expect(groups[1].tasks.map(\.title) == ["Alta sin fecha", "Normal sin fecha"])
    }

    @Test("Un proyecto muestra primero lo abierto y luego lo cerrado reciente")
    func project() {
        let all = [
            task("Cerrada antes", state: .done, project: pamela, updated: "2026-12-11T00:00:00Z"),
            task("Abierta", project: pamela),
            task("Cerrada después", state: .done, project: pamela, updated: "2026-12-12T00:00:00Z"),
            task("De otro", project: argos),
        ]
        #expect(WorkTaskListing.tasks(all, filter: .project(pamela.id)).map(\.title)
                == ["Abierta", "Cerrada después", "Cerrada antes"])
        #expect(WorkTaskListing.tasks(all, filter: .done).map(\.title) == ["Cerrada después", "Cerrada antes"])
    }

    // MARK: - Formulario

    @Test("Sin zona explícita todo va en hora de Colombia, aunque el dispositivo esté en otro huso")
    func colombiaByDefault() {
        #expect(WorkCalendar.zone.identifier == "America/Bogota")
        // 03:00 UTC del 17 son las 22:00 del 16 en Bogotá: lo del 17 todavía es mañana.
        let now = date("2026-12-17T03:00:00Z")
        let all = [task("Del 16", due: "2026-12-16"), task("Del 17", due: "2026-12-17")]
        #expect(WorkTaskListing.tasks(all, filter: .today, now: now).map(\.title) == ["Del 16"])

        var form = WorkTaskForm(now: now)
        form.title = "Llamar"
        form.hasDue = true
        form.hasTime = true
        let due = form.draft(projects: [], now: now).due
        #expect(due == WorkTask.Due(day: "2026-12-16", time: "22:00", zone: "America/Bogota"))
    }

    @Test("El formulario pasa fecha, hora y repetición al borrador en la zona dada")
    func formDraft() throws {
        let now = date("2026-12-16T18:00:00Z")
        var form = WorkTaskForm(projectID: pamela.id, now: now)
        form.title = "  Revisar cotizaciones  "
        form.hasDue = true
        form.hasTime = true
        form.dueDate = date("2026-12-17T14:30:00Z")  // 09:30 en Bogotá
        form.repeatRule = .weekly
        form.weekdays = [2, 5]
        let draft = form.draft(projects: [pamela, argos], zone: bogota, now: now)
        #expect(draft.title == "Revisar cotizaciones")
        #expect(draft.project == pamela)
        #expect(draft.due == WorkTask.Due(day: "2026-12-17", time: "09:30", zone: "America/Bogota"))
        #expect(draft.recurrence?.ruleText == "weekly:mon,thu")
        #expect(draft.recurrence?.timeText == "09:30")
        #expect(form.canSave)
        #expect(!WorkTaskForm(now: now).canSave)
    }

    @Test("Una repetición sin fecha empieza en su siguiente vez, a las 9")
    func formRepeatWithoutDue() {
        let now = date("2026-12-16T18:00:00Z")  // miércoles 13:00 en Bogotá
        var form = WorkTaskForm(now: now)
        form.title = "Informe"
        form.repeatRule = .daily
        let draft = form.draft(projects: [], zone: bogota, now: now)
        #expect(draft.due == WorkTask.Due(day: "2026-12-17", time: "09:00", zone: "America/Bogota"))
    }

    @Test("Editar parte de los datos de la tarea y los conserva")
    func formRoundTrip() throws {
        let recurrence = try #require(WorkRecurrence(rule: "monthly:15", time: "08:00", zone: "America/Bogota"))
        var original = task("Mensual", due: "2026-12-15", time: "08:00", priority: .high, project: argos)
        original.recurrence = recurrence
        original.source = WorkTask.Source(kind: "whatsapp", ref: "x", from: "Lina", quote: nil)
        let draft = WorkTaskForm(task: original).draft(projects: [argos], zone: bogota)
        #expect(WorkTaskActions.edit(original, to: draft, by: actor) == nil)
    }

    @Test("Cuándo: sin fecha, una vez o se repite; cambiar de modo deja la fecha y la repetición coherentes")
    func whenModes() {
        var form = WorkTaskForm(now: date("2026-12-16T18:00:00Z"))
        #expect(form.when == .anytime)
        form.when = .once
        #expect(form.hasDue && form.repeatRule == .none && form.when == .once)
        form.when = .repeating
        #expect(form.repeatRule == .daily && form.hasDue && form.when == .repeating)
        form.repeatRule = .monthly
        form.when = .repeating
        #expect(form.repeatRule == .monthly)
        form.when = .anytime
        #expect(!form.hasDue && form.repeatRule == .none)
        #expect(form.draft(projects: [], zone: bogota).due == nil)
    }
}
