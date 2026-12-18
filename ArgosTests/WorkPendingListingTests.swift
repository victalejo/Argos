//
//  WorkPendingListingTests.swift
//  ArgosTests
//
//  Pendientes: Vencidas · Hoy · Próximas · Sin fecha en hora de Colombia, y los filtros por
//  texto, proyecto, servidor, origen y quién.
//

import Foundation
import Testing
@testable import Argos

@Suite("Pendientes: grupos por fecha y filtros")
struct WorkPendingListingTests {

    private let actor = WorkEvent.Actor(kind: "device", id: "mac-test")
    private let bogota = TimeZone(identifier: "America/Bogota")!
    /// 13:00 del 16 de diciembre en Bogotá.
    private let now = WorkEventRules.parse("2026-12-16T18:00:00Z")!
    private let shop = WorkTask.ProjectRef(id: UUID(), node: "dev-vps", name: "Tienda")
    private let site = WorkTask.ProjectRef(id: UUID(), node: "vic", name: "Web")

    private func task(_ title: String, due day: String? = nil, time: String? = nil, state: WorkTask.State = .pending,
                      project: WorkTask.ProjectRef? = nil, assignee: WorkTask.Assignee = .me, source: String? = nil,
                      notes: String = "", recurrence: WorkRecurrence? = nil) -> WorkTask {
        WorkTask(id: ULID(), title: title, notes: notes, project: project, state: state, blockedReason: nil, priority: nil,
                 due: day.map { WorkTask.Due(day: $0, time: time, zone: "America/Bogota") }, recurrence: recurrence,
                 assignee: assignee, source: source.map { WorkTask.Source(kind: $0, from: "Laura") },
                 createdAt: Date(timeIntervalSince1970: 0), createdBy: actor, updatedAt: Date(timeIntervalSince1970: 0),
                 comments: [])
    }

    @Test("Vencidas, hoy (también a una hora que aún no llega), próximas y sin fecha; las cerradas no")
    func sections() {
        let all = [
            task("Sin fecha"),
            task("Mañana", due: "2026-12-17"),
            task("Esta mañana", due: "2026-12-16", time: "09:00"),
            task("Esta tarde", due: "2026-12-16", time: "18:00"),
            task("Hoy, todo el día", due: "2026-12-16"),
            task("El lunes", due: "2026-12-14"),
            task("Hecha", due: "2026-12-14", state: .done),
        ]
        let sections = WorkPendingListing.sections(all, filter: WorkPendingFilter(), now: now, zone: bogota)
        #expect(sections.map(\.kind) == [.overdue, .today, .upcoming, .undated])
        #expect(sections.map { $0.tasks.map(\.title) } == [
            ["El lunes", "Esta mañana"],
            ["Esta tarde", "Hoy, todo el día"],
            ["Mañana"],
            ["Sin fecha"],
        ])
    }

    @Test("Los filtros se suman: texto, proyecto, servidor, origen y quién")
    func filters() {
        let all = [
            task("Banner de ofertas", project: shop, assignee: .agent, source: "whatsapp"),
            task("Certificado", project: site, source: "gmail", notes: "renovar el dominio"),
            task("Backups", project: site, assignee: .agent, recurrence: WorkRecurrence(rule: .daily, hour: 18, minute: 0, zone: bogota)),
            task("Llamar al proveedor"),
        ]
        func titles(_ filter: WorkPendingFilter) -> [String] {
            WorkPendingListing.sections(all, filter: filter, now: now, zone: bogota).flatMap(\.tasks).map(\.title).sorted()
        }
        #expect(titles(WorkPendingFilter(text: "dominio")) == ["Certificado"])
        #expect(titles(WorkPendingFilter(text: "laura")) == ["Banner de ofertas", "Certificado"])
        #expect(titles(WorkPendingFilter(projectID: site.id)) == ["Backups", "Certificado"])
        #expect(titles(WorkPendingFilter(node: "dev-vps")) == ["Banner de ofertas"])
        #expect(titles(WorkPendingFilter(origin: .recurrence)) == ["Backups"])
        #expect(titles(WorkPendingFilter(origin: .manual)) == ["Llamar al proveedor"])
        #expect(titles(WorkPendingFilter(assignee: .agent)) == ["Backups", "Banner de ofertas"])
        #expect(titles(WorkPendingFilter(node: "vic", assignee: .me)) == ["Certificado"])
        #expect(WorkPendingFilter().isEmpty && !WorkPendingFilter(text: "x").isEmpty)
        let scope = WorkPendingListing.scope(all)
        #expect(scope.tasks == 4 && scope.projects == 2 && scope.nodes == 2)
        #expect(WorkPendingListing.nodes(all) == ["dev-vps", "vic"])
    }
}
