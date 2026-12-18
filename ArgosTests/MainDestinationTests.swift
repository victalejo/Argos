//
//  MainDestinationTests.swift
//  ArgosTests
//
//  La estructura de Argos 3.0 (fase 6a): las vistas de la barra lateral, las pestañas de un
//  proyecto y la lista de Confianza. Lógica pura.
//

import Foundation
import Testing
@testable import Argos

@Suite("Ventana: vistas de la oficina y pestañas del proyecto")
struct MainDestinationTests {

    private let handle = SessionHandle(serverID: UUID(), sessionID: "tienda")

    @Test("Las vistas fijas van en el orden de la barra lateral y se recuerdan por nombre; un proyecto no")
    func views() {
        #expect(MainDestination.views == [.today, .inbox, .pending, .office, .trust])
        for view in MainDestination.views {
            #expect(view.storageName.flatMap(MainDestination.init(storageName:)) == view)
        }
        #expect(MainDestination.session(handle).storageName == nil)
        #expect(MainDestination(storageName: "session") == nil)
        #expect(MainDestination(storageName: "") == nil)
        #expect(MainDestination.session(handle).session == handle)
        #expect(MainDestination.today.session == nil)
    }

    @Test("Fuentes, Motores y Avisos cuelgan de Oficina, se recuerdan por nombre y no son listas de tareas")
    func officeViews() {
        #expect(MainDestination.officeViews == [.sources, .engines, .notices])
        for view in MainDestination.officeViews {
            #expect(view.storageName.flatMap(MainDestination.init(storageName:)) == view)
            #expect(view.taskFilter == nil)
            #expect(!MainDestination.views.contains(view))
        }
    }

    @Test("Hoy, Bandeja y Pendientes son listas de tareas; Oficina, Confianza y un proyecto no")
    func taskFilters() {
        #expect(MainDestination.today.taskFilter == .today)
        #expect(MainDestination.inbox.taskFilter == .inbox)
        #expect(MainDestination.pending.taskFilter == .open)
        #expect(MainDestination.office.taskFilter == nil)
        #expect(MainDestination.trust.taskFilter == nil)
        #expect(MainDestination.session(handle).taskFilter == nil)
    }

    @Test("Pestañas: las de la oficina solo en un proyecto, y cada modo de siempre tiene la suya")
    func projectTabs() {
        #expect(ProjectTab.visible(hasProject: true) == [.tasks, .agents, .terminal, .files, .changes, .secrets, .memory])
        #expect(ProjectTab.visible(hasProject: false) == [.agents, .terminal, .files, .changes])
        for mode in [DetailMode.terminal, .files, .changes, .agent] {
            #expect(ProjectTab(mode).detailMode == mode)
        }
        for tab in [ProjectTab.tasks, .secrets, .memory] {
            #expect(tab.detailMode == nil && tab.needsProject)
        }
    }
}

@Suite("Confianza: todas las reglas en una lista")
struct WorkTrustRulesTests {

    private let project = UUID()
    private let chat = WorkTask.Source(kind: "whatsapp", ref: "m1", from: "Lina", quote: "hola", chat: "Equipo", chatID: "1@g.us")

    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_797_400_000 + seconds) }

    private func task() throws -> WorkTask {
        let zone = try #require(TimeZone(identifier: "America/Bogota"))
        let recurrence = try #require(WorkRecurrence(rule: .weekly([2]), hour: 9, minute: 0, zone: zone))
        let actor = WorkEvent.Actor(kind: "device", id: "mac-test")
        return WorkTask(id: ULID(date: at(0)), title: "Revisar dependencias", notes: "", project: nil, state: .pending,
                        blockedReason: nil, priority: nil, due: nil, recurrence: recurrence, assignee: .me, source: nil,
                        createdAt: at(0), createdBy: actor, updatedAt: at(0), comments: [])
    }

    @Test("Junta chats, respuestas y repeticiones, la más reciente primero, sin las quitadas")
    func rules() throws {
        let signer = WorkSoftwareSigner.generate()
        let launch = try WorkSourceTrust.make(source: chat, project: project, node: "dev", variant: "0123456789ab", push: false,
                                              device: "mac-1a2b3c4d", keyID: signer.keyID, now: at(10))
        var gone = try WorkSourceTrust.make(source: chat, project: project, node: "dev", variant: "0123456789ab", push: false,
                                            device: "mac-1a2b3c4d", keyID: signer.keyID, now: at(40))
        gone.removed = true
        let reply = try WorkReplyTrust.make(source: chat, project: project, auto: false, ack: "Recibido.",
                                            device: "ios-9f8e7d6c", keyID: signer.keyID, now: at(30))
        let repeating = try WorkTaskTrust.make(task: try task(), project: project, node: "dev", variant: "0123456789ab",
                                               push: true, device: "otro", keyID: signer.keyID, now: at(20))

        let rules = WorkTrustRule.rules(tasks: [repeating], sources: [launch, gone], replies: [reply])
        #expect(rules == [.reply(reply), .repeatTask(repeating), .launchChat(launch)])
        #expect(rules.map(\.signer) == [.mobile, .other, .mac])
        #expect(Set(rules.map(\.id)).count == 3)
        #expect(rules.allSatisfy { $0.project == project })
        #expect(WorkTrustRule.rules(tasks: [], sources: [], replies: []).isEmpty)
    }
}
