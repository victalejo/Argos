//
//  WorkTodayTests.swift
//  ArgosTests
//
//  Hoy: qué te necesita y en qué orden, qué está en marcha, qué vence hoy y cuánto se cerró,
//  en hora de Colombia.
//

import Foundation
import Testing
@testable import Argos

@Suite("Hoy: lo que te necesita, lo que está en marcha y las cifras del día")
struct WorkTodayTests {

    private let actor = WorkEvent.Actor(kind: "device", id: "mac-test")
    private let bogota = TimeZone(identifier: "America/Bogota")!
    /// 13:00 del 16 de diciembre en Bogotá.
    private let now = WorkEventRules.parse("2026-12-16T18:00:00Z")!

    private func date(_ text: String) -> Date { WorkEventRules.parse(text) ?? Date() }

    private func task(_ title: String, state: WorkTask.State = .pending, due day: String? = nil, time: String? = nil,
                      updated: String = "2026-12-16T15:00:00Z", runs: [WorkRun] = []) -> WorkTask {
        WorkTask(id: ULID(date: date(updated)), title: title, notes: "", project: nil, state: state, blockedReason: nil,
                 priority: nil, due: day.map { WorkTask.Due(day: $0, time: time, zone: "America/Bogota") },
                 recurrence: nil, assignee: .agent, source: nil, createdAt: date("2026-12-10T12:00:00Z"), createdBy: actor,
                 updatedAt: date(updated), comments: [], runs: runs)
    }

    private func run(_ phase: WorkRun.Phase, launch: WorkRun.Launch = .now, started: String? = nil) -> WorkRun {
        WorkRun(id: ULID(), node: "vic", encargo: phase == .requested ? "" : "abc123", push: true, engine: "claude",
                launch: launch, requestedAt: date("2026-12-16T14:00:00Z"), phase: phase, startedAt: started.map(date))
    }

    private func proposal(_ title: String) -> WorkInboxItem {
        let proposal = WorkProposal(id: ULID(), kind: .task, title: title, detail: "", project: nil, priority: nil, due: nil,
                                    source: nil, suggestedReply: nil, followupOf: nil, mergedReason: nil, confidence: nil,
                                    createdAt: date("2026-12-16T16:00:00Z"), createdBy: actor, status: .open)
        return WorkInboxItem(proposal: proposal, followups: [], target: nil)
    }

    private func reply(_ task: WorkTask, _ status: WorkReply.Status) -> WorkReplyItem {
        WorkReplyItem(task: task, reply: WorkReply(status: status, draft: nil))
    }

    @Test("Te necesita: bloqueadas, respuestas listas, propuestas y por revisar, en ese orden")
    func needsOrder() {
        let blocked = task("Bloqueada", state: .blocked)
        let review = task("Con dudas", state: .review)
        let done = task("Hecha", state: .done)
        let digest = WorkToday.digest(
            tasks: [review, blocked, done],
            inbox: [proposal("Propuesta")],
            replies: [reply(done, .drafted), reply(task("Redactando", state: .done), .requested(hint: nil))],
            now: now, zone: bogota)
        let kinds: [String] = digest.needs.map { (need: WorkNeed) -> String in
            switch need {
            case .blocked: return "blocked"
            case .reply: return "reply"
            case .proposal: return "proposal"
            case .review: return "review"
            }
        }
        // La respuesta que Comunicación aún redacta no espera al usuario.
        #expect(kinds == ["blocked", "reply", "proposal", "review"])
        #expect(Set(digest.needs.map(\.id)).count == digest.needs.count)
    }

    @Test("En marcha: trabajando (la que más lleva primero), en cola y lo programado para hoy")
    func active() {
        let long = task("Lleva más", state: .running, runs: [run(.running, started: "2026-12-16T16:00:00Z")])
        let short = task("Lleva menos", state: .running, runs: [run(.running, started: "2026-12-16T17:30:00Z")])
        let queued = task("En cola", state: .running, runs: [run(.requested)])
        let later = task("A las 18:00", runs: [run(.requested, launch: .at(date("2026-12-16T23:00:00Z")))])
        let tomorrow = task("Mañana", runs: [run(.requested, launch: .at(date("2026-12-17T14:00:00Z")))])
        let digest = WorkToday.digest(tasks: [later, queued, short, tomorrow, long], inbox: [], replies: [], now: now, zone: bogota)
        #expect(digest.active.map(\.task.title) == ["Lleva más", "Lleva menos", "En cola", "A las 18:00"])
        #expect(digest.active.last?.phase == .scheduled(at: date("2026-12-16T23:00:00Z")))
    }

    @Test("Para hoy: lo que vence hoy o venció y nadie hace; hechas: las cerradas hoy en Bogotá")
    func dueAndDone() {
        let all = [
            task("Vence hoy", due: "2026-12-16", time: "17:00"),
            task("Vencida", due: "2026-12-14"),
            task("Mañana", due: "2026-12-17"),
            task("En marcha con fecha", state: .running, due: "2026-12-16"),
            task("Programada hoy", due: "2026-12-16", runs: [run(.requested, launch: .at(date("2026-12-16T23:00:00Z")))]),
            task("Hecha hoy", state: .done, updated: "2026-12-16T06:00:00Z"),
            // 23:30 del 15 en Bogotá: fue ayer aunque en UTC ya sea el 16.
            task("Hecha ayer", state: .done, updated: "2026-12-16T04:30:00Z"),
            task("Descartada hoy", state: .dropped),
        ]
        let digest = WorkToday.digest(tasks: all, inbox: [], replies: [], now: now, zone: bogota)
        #expect(digest.due.map(\.title) == ["Vencida", "Vence hoy"])
        #expect(digest.doneToday == 1)
    }
}

@Suite("Bandeja: pestañas por canal y por tipo")
struct WorkInboxFilterTests {

    private let actor = WorkEvent.Actor(kind: "device", id: "mac-test")

    private func task(_ state: WorkTask.State, kind: String?) -> WorkTask {
        WorkTask(id: ULID(), title: "t", notes: "", project: nil, state: state, blockedReason: nil, priority: nil, due: nil,
                 recurrence: nil, assignee: .agent, source: kind.map { WorkTask.Source(kind: $0) }, createdAt: Date(),
                 createdBy: actor, updatedAt: Date(), comments: [])
    }

    private func proposal(kind: String) -> WorkNeed {
        let proposal = WorkProposal(id: ULID(), kind: .task, title: "p", detail: "", project: nil, priority: nil, due: nil,
                                    source: WorkTask.Source(kind: kind), suggestedReply: nil, followupOf: nil,
                                    mergedReason: nil, confidence: nil, createdAt: Date(), createdBy: actor, status: .open)
        return .proposal(WorkInboxItem(proposal: proposal, followups: [], target: nil))
    }

    @Test("Cada pestaña deja pasar lo suyo; los avisos de los servidores, solo Todo y Bloqueadas")
    func filters() {
        let whatsapp = proposal(kind: "whatsapp")
        let gmail = proposal(kind: "gmail")
        let meeting = proposal(kind: "meet")
        let fromAgent = proposal(kind: "agent")
        let reply = WorkNeed.reply(WorkReplyItem(task: task(.done, kind: "whatsapp"), reply: WorkReply(status: .drafted, draft: nil)))
        let blocked = WorkNeed.blocked(task(.blocked, kind: nil))
        let review = WorkNeed.review(task(.review, kind: "gmail"))
        let all = [whatsapp, gmail, meeting, fromAgent, reply, blocked, review]
        func ids(_ filter: WorkInboxFilter) -> [String] { all.filter(filter.matches).map(\.id) }
        #expect(ids(.all).count == all.count)
        #expect(ids(.whatsapp) == [whatsapp.id, reply.id])
        #expect(ids(.gmail) == [gmail.id, review.id])
        #expect(ids(.meet) == [meeting.id])
        #expect(ids(.agents) == [fromAgent.id, review.id])
        #expect(ids(.replies) == [reply.id])
        #expect(ids(.blocked) == [blocked.id])
        #expect(WorkInboxFilter.allCases.filter(\.includesAttention) == [.all, .blocked])
    }
}
