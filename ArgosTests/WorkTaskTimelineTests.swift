//
//  WorkTaskTimelineTests.swift
//  ArgosTests
//
//  La línea de tiempo del detalle de una tarea: el orden de lo que pasó y dónde cae el cierre.
//

import Foundation
import Testing
@testable import Argos

@Suite("Detalle de una tarea: línea de tiempo")
struct WorkTaskTimelineTests {

    private let me = WorkEvent.Actor(kind: "device", id: "mac-test")
    private let reception = WorkEvent.Actor(kind: "office", id: "recepcion-whatsapp")

    private func date(_ text: String) -> Date { WorkEventRules.parse(text) ?? Date() }

    private func run(requested: String, started: String?, finished: String?, outcome: WorkRun.Outcome?) -> WorkRun {
        WorkRun(id: ULID(), node: "dev-vps", encargo: "abc123", push: true, engine: "claude",
                requestedAt: date(requested), requestedBy: me, phase: finished == nil ? (started == nil ? .requested : .running) : .finished,
                startedAt: started.map(date), finishedAt: finished.map(date), outcome: outcome)
    }

    @Test("Creada, ejecuciones, comentario, cerrada y la respuesta, en orden; el cierre no se va al final")
    func order() {
        let first = run(requested: "2026-12-15T21:20:00Z", started: "2026-12-15T21:21:00Z", finished: "2026-12-15T21:48:00Z", outcome: .failed)
        let second = run(requested: "2026-12-15T21:50:00Z", started: "2026-12-15T21:51:00Z", finished: "2026-12-15T22:24:00Z", outcome: .done)
        let comment = WorkTask.Comment(id: ULID(), at: date("2026-12-15T21:49:00Z"), by: me, text: "revisa también el envío")
        let reply = WorkReply(status: .sent(at: date("2026-12-16T14:41:00Z"), text: "¡Listo!"),
                              draft: WorkReply.Draft(id: ULID(), text: "¡Listo!", at: date("2026-12-15T22:26:00Z")))
        let task = WorkTask(id: ULID(), title: "Total con descuento", notes: "", project: nil, state: .done, blockedReason: nil,
                            priority: nil, due: nil, recurrence: nil, assignee: .agent,
                            source: WorkTask.Source(kind: "whatsapp", from: "Andrés", quote: "El total sale mal"),
                            createdAt: date("2026-12-15T21:02:00Z"), createdBy: reception,
                            updatedAt: date("2026-12-15T22:25:00Z"), comments: [comment], runs: [first, second], reply: reply)
        let kinds: [String] = WorkTaskTimeline.entries(task).map { (entry: WorkTimelineEntry) -> String in
            switch entry.kind {
            case .created: return "created"
            case .comment: return "comment"
            case .runRequested(_, let number): return "requested\(number)"
            case .runStarted(_, let number): return "started\(number)"
            case .runFinished(_, let number): return "finished\(number)"
            case .acked: return "acked"
            case .replyDrafted: return "drafted"
            case .replyQueued: return "queued"
            case .replyFailed: return "failed"
            case .replySent: return "sent"
            case .replyDismissed: return "dismissed"
            case .closed(let state): return "closed-\(state.rawValue)"
            }
        }
        #expect(kinds == ["created", "requested1", "started1", "finished1", "comment", "requested2", "started2", "finished2",
                          "closed-done", "drafted", "sent"])
        #expect(WorkTaskTimeline.duration(of: second) == TimeInterval(33 * 60))
        #expect(WorkTaskTimeline.duration(of: run(requested: "2026-12-15T21:20:00Z", started: nil, finished: nil, outcome: nil)) == nil)
    }
}
