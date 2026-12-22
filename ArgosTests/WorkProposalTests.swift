//
//  WorkProposalTests.swift
//  ArgosTests
//
//  Propuestas de la Bandeja: plegado (validando lo que escribe la oficina), agrupación de
//  seguimientos y qué eventos escriben aceptar y descartar.
//

import Foundation
import Testing
@testable import Argos

@Suite("Log de trabajo: propuestas y Bandeja")
@MainActor
struct WorkProposalTests {

    private let office = WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp")
    private let mac = WorkEvent.Actor(kind: "device", id: "mac-test")
    private let pamela = WorkTask.ProjectRef(id: UUID(), node: "vic", name: "pamela")

    private func date(_ text: String) -> Date { WorkEventRules.parse(text) ?? Date() }

    private func proposed(_ title: String, at time: String = "2026-12-16T15:00:00Z", kind: String = "task",
                          followupOf: ULID? = nil, extra: [String: JSONValue] = [:]) -> WorkEvent {
        var data: [String: JSONValue] = [
            "title": .string(title), "kind": .string(kind), "detail": .string("Detalle de \(title)"),
            "project": WorkTaskActions.value(pamela), "priority": .string("normal"),
            "source": .object(["kind": .string("whatsapp"), "ref": .string("msg-\(title)"), "from": .string("Lina"),
                               "quote": .string("¿Me ayudas con \(title)?"), "chat": .string("Equipo pamela")]),
            "reply": .string("Recibido, lo reviso."),
        ]
        if let followupOf { data["followup_of"] = .string(followupOf.string) }
        data.merge(extra) { _, new in new }
        return WorkEvent(ts: date(time), task: ULID(date: date(time)), kind: .proposalCreated, by: office, data: data)
    }

    @Test("Una propuesta se pliega con su origen y sigue abierta hasta aceptarla o descartarla")
    func fold() throws {
        let event = proposed("Cambiar el logo")
        // Ida y vuelta por el formato en disco: lo que lee otro dispositivo.
        let line = try event.encodedLine()
        guard case .success(let read) = WorkEvent.decode(Data(line.utf8)) else { Issue.record("no se leyó"); return }
        let proposal = try #require(WorkProposalFold.proposals(from: [read]).first)
        #expect(proposal.id == event.task)
        #expect(proposal.title == "Cambiar el logo")
        #expect(proposal.project == pamela)
        #expect(proposal.source == WorkTask.Source(kind: "whatsapp", ref: "msg-Cambiar el logo", from: "Lina",
                                                   quote: "¿Me ayudas con Cambiar el logo?", chat: "Equipo pamela"))
        #expect(proposal.suggestedReply == "Recibido, lo reviso.")
        #expect(proposal.status == .open)
        // Una propuesta no es una tarea: el plegado de tareas la ignora.
        #expect(WorkFold.tasks(from: [read]).isEmpty)

        let id = try #require(event.task)
        let rejected = WorkEvent(ts: date("2026-12-16T16:00:00Z"), task: id, kind: .proposalRejected, by: mac,
                                 data: ["reason": .string("Es de otro cliente")])
        let folded = WorkProposalFold.proposals(from: [rejected, event])
        #expect(folded.first?.status == .rejected(at: rejected.ts, by: mac, reason: "Es de otro cliente"))
    }

    @Test("Lo no válido de la oficina se ignora sin romper la propuesta")
    func validation() {
        let noTitle = proposed("x", extra: ["title": .string("  ")])
        let followupWithoutTarget = proposed("Seguimiento suelto", kind: "followup")
        let wild = proposed("Raro", extra: ["confidence": .double(7), "priority": .string("urgentísima"),
                                            "project": .string("pamela"), "kind": .string("orden")])
        let folded = WorkProposalFold.proposals(from: [noTitle, followupWithoutTarget, wild])
        #expect(folded.map(\.title).sorted() == ["Raro", "Seguimiento suelto"])
        #expect(folded.first { $0.title == "Seguimiento suelto" }?.kind == .task)
        let raro = folded.first { $0.title == "Raro" }
        #expect(raro?.kind == .task)
        #expect(raro?.confidence == nil)
        #expect(raro?.priority == nil)
        #expect(raro?.project == nil)
    }

    @Test("Un proyecto por confirmar se marca y no se acepta sin abrir la propuesta")
    func unsureProject() throws {
        let sure = try #require(WorkProposalFold.proposals(from: [proposed("Seguro")]).first)
        #expect(sure.projectUnsure == false)
        #expect(WorkProposalStyle.projectName(sure) == "pamela")

        let unsure = try #require(WorkProposalFold.proposals(from: [proposed("Dudoso", extra: ["project_unsure": .bool(true)])]).first)
        #expect(unsure.project == pamela)
        #expect(unsure.projectUnsure)
        #expect(WorkProposalStyle.projectName(unsure) == "pamela (por confirmar)")
        let item = WorkInboxItem(proposal: unsure, followups: [], target: nil)
        #expect(!WorkProposalStyle.canAcceptDirectly(item))
        #expect(WorkProposalStyle.canAcceptDirectly(WorkInboxItem(proposal: sure, followups: [], target: nil)))
        // El borrador del editor trae el proyecto probable para confirmarlo o cambiarlo.
        #expect(WorkInbox.draft(of: unsure).project == pamela)

        // Sin proyecto no hay nada que confirmar; un valor que no es booleano no cuenta.
        let none = try #require(WorkProposalFold.proposals(from: [proposed("Sin proyecto", extra: ["project": .null, "project_unsure": .bool(true)])]).first)
        #expect(none.project == nil)
        #expect(!none.projectUnsure)
        let odd = try #require(WorkProposalFold.proposals(from: [proposed("Raro", extra: ["project_unsure": .string("true")])]).first)
        #expect(!odd.projectUnsure)
    }

    @Test("Bandeja: lo urgente primero y los seguimientos dentro de su propuesta o como comentario de su tarea")
    func inbox() throws {
        let base = proposed("Arreglar el pago", at: "2026-12-16T14:00:00Z")
        let baseID = try #require(base.task)
        let urgent = proposed("Caída en producción", at: "2026-12-16T13:00:00Z", extra: ["priority": .string("high")])
        let followup = proposed("Añadir el recibo", at: "2026-12-16T15:00:00Z", kind: "followup", followupOf: baseID)
        let taskEvent = try #require(WorkTaskActions.create(WorkTaskDraft(title: "Informe mensual", project: pamela), by: mac,
                                                            now: date("2026-12-15T10:00:00Z")))
        let taskID = try #require(taskEvent.task)
        let onTask = proposed("¿Cómo va el informe?", at: "2026-12-16T16:00:00Z", kind: "followup", followupOf: taskID)

        let all = [base, urgent, followup, taskEvent, onTask]
        let items = WorkInbox.items(proposals: WorkProposalFold.proposals(from: all), tasks: WorkFold.tasks(from: all))
        #expect(items.map(\.proposal.title) == ["Caída en producción", "¿Cómo va el informe?", "Arreglar el pago"])
        #expect(items[2].followups.map(\.title) == ["Añadir el recibo"])
        #expect(items[1].target?.id == taskID)
    }

    @Test("Aceptar crea la tarea con el id de la propuesta, su origen y los seguimientos como comentarios")
    func accept() throws {
        let base = proposed("Arreglar el pago", at: "2026-12-16T14:00:00Z")
        let baseID = try #require(base.task)
        let followup = proposed("Añadir el recibo", at: "2026-12-16T15:00:00Z", kind: "followup", followupOf: baseID)
        let item = try #require(WorkInbox.items(proposals: WorkProposalFold.proposals(from: [base, followup]), tasks: []).first)

        var edited = WorkInbox.draft(of: item.proposal)
        edited.title = "Arreglar el pago con tarjeta"
        let events = WorkInbox.accept(item, draft: edited, by: mac, now: date("2026-12-16T17:00:00Z"))
        let all = [base, followup] + events
        let task = try #require(WorkFold.tasks(from: all).first)
        #expect(task.id == baseID)
        #expect(task.title == "Arreglar el pago con tarjeta")
        #expect(task.notes == "Detalle de Arreglar el pago")
        #expect(task.project == pamela)
        #expect(task.source?.chat == "Equipo pamela")
        #expect(task.source?.quote == "¿Me ayudas con Arreglar el pago?")
        #expect(task.comments.count == 1)
        #expect(task.comments.first?.text.contains("> Lina: ¿Me ayudas con Añadir el recibo?") == true)
        #expect(WorkProposalFold.proposals(from: all).allSatisfy { !$0.status.isOpen })
        #expect(WorkInbox.items(proposals: WorkProposalFold.proposals(from: all), tasks: [task]).isEmpty)
    }

    @Test("Aceptar un seguimiento de una tarea solo la comenta; descartar cierra también los seguimientos")
    func followupAndReject() throws {
        let taskEvent = try #require(WorkTaskActions.create(WorkTaskDraft(title: "Informe mensual", project: pamela), by: mac,
                                                            now: date("2026-12-15T10:00:00Z")))
        let taskID = try #require(taskEvent.task)
        let onTask = proposed("¿Cómo va el informe?", kind: "followup", followupOf: taskID)
        var all = [taskEvent, onTask]
        let item = try #require(WorkInbox.items(proposals: WorkProposalFold.proposals(from: all), tasks: WorkFold.tasks(from: all)).first)
        all += WorkInbox.accept(item, by: mac, now: date("2026-12-16T17:00:00Z"))
        let tasks = WorkFold.tasks(from: all)
        #expect(tasks.count == 1)
        #expect(tasks.first?.comments.count == 1)

        let base = proposed("Arreglar el pago", at: "2026-12-16T14:00:00Z")
        let baseID = try #require(base.task)
        let followup = proposed("Añadir el recibo", at: "2026-12-16T15:00:00Z", kind: "followup", followupOf: baseID)
        let parent = try #require(WorkInbox.items(proposals: WorkProposalFold.proposals(from: [base, followup]), tasks: []).first)
        let rejected = WorkInbox.reject(parent, reason: "  Ya está hecho  ", by: mac, now: date("2026-12-16T17:00:00Z"))
        #expect(rejected.count == 2)
        let folded = WorkProposalFold.proposals(from: [base, followup] + rejected)
        #expect(folded.allSatisfy {
            if case .rejected(_, _, let reason) = $0.status { return reason == "Ya está hecho" }
            return false
        })
        #expect(WorkFold.tasks(from: [base, followup] + rejected).isEmpty)
    }

    @Test("El almacén muestra la Bandeja y aceptar la vacía y crea la tarea")
    func store() throws {
        let store = WorkLogStore(actor: mac, fileURL: nil)
        let event = proposed("Cambiar el logo")
        store.record([event])
        #expect(store.inbox.count == 1)
        let item = try #require(store.inbox.first)
        store.accept(item)
        #expect(store.inbox.isEmpty)
        #expect(store.task(item.id)?.title == "Cambiar el logo")
        #expect(store.proposal(item.id)?.status.isOpen == false)
    }

    private func merged(_ id: ULID?, into: ULID?, reason: String = "Es lo mismo", at time: String = "2026-12-16T20:00:00Z") -> WorkEvent {
        WorkEvent(ts: date(time), task: id, kind: .proposalMerged, by: WorkEvent.Actor(kind: "office", id: "coordinacion"),
                  data: ["into": .string(into?.string ?? ""), "reason": .string(reason)])
    }

    @Test("Coordinación une duplicados: la sobrante queda dentro de la otra, o de la tarea, sin cerrarse")
    func merges() throws {
        let first = proposed("Cambiar el logo", at: "2026-12-16T15:00:00Z")
        let second = proposed("Logo nuevo en la web", at: "2026-12-16T16:00:00Z")
        let task = try #require(WorkTaskActions.create(WorkTaskDraft(title: "Arreglar el formulario", project: pamela), by: mac,
                                                       now: date("2026-12-16T14:00:00Z")))
        let third = proposed("¿Cómo va el formulario?", at: "2026-12-16T17:00:00Z")
        let lost = proposed("Algo suelto", at: "2026-12-16T18:00:00Z")
        let events = [first, second, task, third, lost,
                      merged(second.task, into: first.task, reason: "Los dos piden el logo nuevo"),
                      merged(third.task, into: task.task),
                      merged(lost.task, into: ULID(date: Date()))]
        let proposals = WorkProposalFold.proposals(from: events)
        let logo = try #require(proposals.first { $0.id == second.task })
        #expect(logo.kind == .followup)
        #expect(logo.followupOf == first.task)
        #expect(logo.mergedReason == "Los dos piden el logo nuevo")
        #expect(logo.status == .open)

        let inbox = WorkInbox.items(proposals: proposals, tasks: WorkFold.tasks(from: events))
        #expect(inbox.count == 3)
        #expect(inbox.first { $0.id == first.task }?.followups.map(\.id) == [second.task].compactMap { $0 })
        #expect(inbox.first { $0.id == third.task }?.target?.id == task.task)
        // Unida a algo que no existe: sigue sola en la Bandeja.
        #expect(inbox.contains { $0.id == lost.task && $0.followups.isEmpty && $0.target == nil })
    }

    @Test("Los seguimientos en cadena van con la primera y un ciclo no hace desaparecer nada")
    func chainsAndCycles() throws {
        let a = proposed("A", at: "2026-12-16T15:00:00Z")
        let b = proposed("B", at: "2026-12-16T16:00:00Z", kind: "followup", followupOf: a.task)
        let c = proposed("C", at: "2026-12-16T17:00:00Z", kind: "followup", followupOf: b.task)
        let chain = WorkInbox.items(proposals: WorkProposalFold.proposals(from: [a, b, c]), tasks: [])
        #expect(chain.count == 1)
        #expect(chain.first?.id == a.task)
        #expect(chain.first?.followups.map(\.title) == ["B", "C"])

        // A unida a B y B a A: queda una, la más antigua, con la otra dentro.
        let x = proposed("X", at: "2026-12-16T15:00:00Z")
        let y = proposed("Y", at: "2026-12-16T16:00:00Z")
        let cycle = WorkInbox.items(proposals: WorkProposalFold.proposals(from: [x, y, merged(x.task, into: y.task),
                                                                               merged(y.task, into: x.task)]), tasks: [])
        #expect(cycle.count == 1)
        #expect(cycle.first?.id == x.task)
        #expect(cycle.first?.followups.map(\.title) == ["Y"])
    }

    @Test("Un resumen por día, el último manda, y Hoy muestra el de hoy o el de ayer")
    func summaries() throws {
        let coord = WorkEvent.Actor(kind: "office", id: "coordinacion")
        func summary(_ day: String, _ text: String, at time: String, ok: Bool = true) -> WorkEvent {
            WorkEvent(ts: date(time), task: nil, kind: .officeSummary, by: coord,
                      data: ["day": .string(day), "text": .string(text), "ok": .bool(ok)])
        }
        let events = [
            summary("2026-12-15", "Ayer", at: "2026-12-16T00:00:00Z"),
            summary("2026-12-16", "Sin hacer: bóveda bloqueada", at: "2026-12-17T00:00:00Z", ok: false),
            summary("2026-12-16", "Hoy entraron 3", at: "2026-12-17T01:00:00Z"),
            summary("2026-02-30", "Día que no existe", at: "2026-12-17T01:00:00Z"),
            summary("2026-12-14", "   ", at: "2026-12-17T01:00:00Z"),
        ]
        let folded = WorkSummaryFold.summaries(from: events)
        #expect(folded.map(\.day) == ["2026-12-16", "2026-12-15"])
        #expect(folded.first?.text == "Hoy entraron 3")
        #expect(folded.first?.ok == true)
        // Un resumen no es una tarea ni una propuesta.
        #expect(WorkFold.tasks(from: events).isEmpty)
        #expect(WorkProposalFold.proposals(from: events).isEmpty)

        // 2026-12-16 a las 20:00 en Colombia es 2026-12-17T01:00Z.
        #expect(WorkSummaryFold.current(folded, now: date("2026-12-17T01:00:00Z"))?.day == "2026-12-16")
        // El 17 por la mañana aún no hay el de ese día: se ve el del 16.
        #expect(WorkSummaryFold.current(folded, now: date("2026-12-17T14:00:00Z"))?.day == "2026-12-16")
        #expect(WorkSummaryFold.current(folded, now: date("2026-12-19T14:00:00Z")) == nil)
    }

    @Test("El resumen se pinta sin enlaces ni imágenes")
    func summaryText() {
        let text = WorkSummaryText.attributed("# Resumen\n- **Urgente**: [pagar](https://example.com/x) ![p](https://example.com/p.png)\nFin")
        #expect(String(text.characters).hasPrefix("Resumen\n• Urgente: pagar"))
        #expect(!text.runs.contains { $0.link != nil || $0.imageURL != nil })
    }

    private func resolvedEvent(_ id: ULID?, reason: String = "Dijo que ya está en producción", via: ULID? = nil,
                               at time: String = "2026-12-16T21:00:00Z") -> WorkEvent {
        var data: [String: JSONValue] = ["reason": .string(reason), "quote": .string("Ya está en producción"),
                                         "ref": .string("m1")]
        if let via { data["via"] = .string(via.string) }
        return WorkEvent(ts: date(time), task: id, kind: .proposalResolved, by: office, data: data)
    }

    @Test("La oficina resuelve lo abierto, no lo que el usuario ya decidió, y se puede devolver a la Bandeja")
    func resolveAndReopen() throws {
        let logo = proposed("Cambiar el logo", at: "2026-12-16T15:00:00Z")
        let howIsIt = proposed("¿Cómo va el logo?", at: "2026-12-16T16:00:00Z", kind: "followup", followupOf: logo.task)
        let form = proposed("Arreglar el formulario", at: "2026-12-16T17:00:00Z")
        let invoice = proposed("Enviar la factura", at: "2026-12-16T18:00:00Z")
        let rejectedInvoice = WorkEvent(ts: date("2026-12-16T19:00:00Z"), task: invoice.task, kind: .proposalRejected,
                                        by: mac, data: [:])
        var events = [logo, howIsIt, form, invoice, rejectedInvoice,
                      resolvedEvent(logo.task), resolvedEvent(howIsIt.task, via: logo.task),
                      resolvedEvent(invoice.task)]
        var proposals = WorkProposalFold.proposals(from: events)
        let resolvedLogo = try #require(proposals.first { $0.id == logo.task })
        #expect(resolvedLogo.status == .resolved(at: date("2026-12-16T21:00:00Z"), by: office,
                                                 reason: "Dijo que ya está en producción", quote: "Ya está en producción"))
        #expect(!resolvedLogo.status.isOpen)
        // Lo descartado por el usuario sigue descartado.
        if case .rejected? = proposals.first(where: { $0.id == invoice.task })?.status {} else { Issue.record("La factura debía seguir descartada") }

        let tasks = WorkFold.tasks(from: events)
        #expect(WorkInbox.items(proposals: proposals, tasks: tasks).map(\.id) == [form.task].compactMap { $0 })
        // Resueltas: solo la raíz (su seguimiento vuelve con ella) y solo de la última semana.
        let now = date("2026-12-17T12:00:00Z")
        #expect(WorkInbox.resolved(proposals: proposals, now: now).map(\.id) == [logo.task].compactMap { $0 })
        #expect(WorkInbox.resolved(proposals: proposals, now: date("2026-12-25T12:00:00Z")).isEmpty)

        // Devolverla reabre también su seguimiento, y la Bandeja vuelve a tenerlos juntos.
        let reopen = WorkInbox.reopen(resolvedLogo, in: proposals, by: mac, now: date("2026-12-17T12:00:00Z"))
        #expect(Set(reopen.compactMap(\.task)) == Set([logo.task, howIsIt.task].compactMap { $0 }))
        #expect(reopen.allSatisfy { $0.kind == .proposalReopened })
        events += reopen
        proposals = WorkProposalFold.proposals(from: events)
        let inbox = WorkInbox.items(proposals: proposals, tasks: tasks)
        #expect(inbox.first { $0.id == logo.task }?.followups.map(\.id) == [howIsIt.task].compactMap { $0 })
        #expect(WorkInbox.resolved(proposals: proposals, now: now).isEmpty)
        // Reabrir algo que no resolvió la oficina no escribe nada.
        let open = try #require(proposals.first { $0.id == form.task })
        #expect(WorkInbox.reopen(open, in: proposals, by: mac).isEmpty)
    }
}
