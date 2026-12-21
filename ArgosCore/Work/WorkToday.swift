//
//  WorkToday.swift
//  ArgosCore
//
//  Lo que enseña Hoy (Mac e iPhone/iPad), en hora de Colombia: lo que te necesita, lo que está
//  en marcha, lo que vence hoy y cuánto se cerró. Lógica pura sobre lo plegado del log; los
//  avisos de los servidores (permisos, secretos…) los suma la vista, que es quien los tiene.
//

import Foundation

/// Algo del log que espera al usuario.
enum WorkNeed: Identifiable, Hashable, Sendable {
    /// Una tarea bloqueada: algo la frenó y no sigue sola.
    case blocked(WorkTask)
    /// Un borrador de respuesta listo para enviar (o cuyo envío falló).
    case reply(WorkReplyItem)
    /// Una propuesta de la oficina.
    case proposal(WorkInboxItem)
    /// Un agente terminó con dudas o sin comprobarlo: hay que revisarla.
    case review(WorkTask)

    var id: String {
        switch self {
        case .blocked(let task): return "blocked-" + task.id.string
        case .reply(let item): return "reply-" + item.id.string
        case .proposal(let item): return "proposal-" + item.id.string
        case .review(let task): return "review-" + task.id.string
        }
    }
}

/// Una tarea con un agente trabajando, en cola o programado para hoy.
struct WorkActiveRun: Identifiable, Hashable, Sendable {
    enum Phase: Hashable, Sendable {
        /// Trabajando desde `since` (si el servidor ya dijo cuándo empezó).
        case working(since: Date?)
        /// Pedida y aún sin empezar.
        case queued
        /// Programada para más tarde, hoy.
        case scheduled(at: Date)
    }

    let task: WorkTask
    let run: WorkRun?
    let phase: Phase

    var id: ULID { task.id }
}

struct WorkTodayDigest: Hashable, Sendable {
    /// Lo que espera al usuario: bloqueadas, respuestas, propuestas y por revisar, en ese orden.
    var needs: [WorkNeed]
    /// Trabajando primero (la que más lleva arriba); luego en cola y programadas por hora.
    var active: [WorkActiveRun]
    /// Abiertas que vencen hoy o ya vencieron y nadie está haciendo (ni te esperan en `needs`).
    var due: [WorkTask]
    /// Cerradas como hechas hoy.
    var doneToday: Int
}

enum WorkToday {

    static func digest(tasks: [WorkTask], inbox: [WorkInboxItem], replies: [WorkReplyItem],
                       now: Date = Date(), zone: TimeZone = WorkCalendar.zone) -> WorkTodayDigest {
        let newestFirst: (WorkTask, WorkTask) -> Bool = { lhs, rhs in
            lhs.updatedAt != rhs.updatedAt ? lhs.updatedAt > rhs.updatedAt : lhs.id > rhs.id
        }
        let blocked: [WorkNeed] = tasks.filter { $0.state == .blocked }.sorted(by: newestFirst).map { .blocked($0) }
        let ready: [WorkNeed] = replies.filter { $0.reply.status.canSend }
            .sorted { newestFirst($0.task, $1.task) }
            .map { .reply($0) }
        let proposals: [WorkNeed] = inbox.map { .proposal($0) }
        let review: [WorkNeed] = tasks.filter { $0.state == .review }.sorted(by: newestFirst).map { .review($0) }

        let end = endOfDay(now, zone: zone)
        let due = tasks.filter { (task: WorkTask) -> Bool in
            guard task.state == .pending, let due = task.due, let deadline = WorkCalendar.deadline(of: due) else { return false }
            return deadline < end && !isScheduled(task, before: end)
        }
        .sorted { WorkTaskListing.byUrgency($0, $1, now: now) }

        let today = WorkCalendar.day(of: now, in: zone)
        let done = tasks.filter { $0.state == .done && WorkCalendar.day(of: $0.updatedAt, in: zone) == today }.count

        return WorkTodayDigest(needs: blocked + ready + proposals + review,
                               active: active(tasks, now: now, end: end),
                               due: due,
                               doneToday: done)
    }

    // MARK: - En marcha

    private static func active(_ tasks: [WorkTask], now: Date, end: Date) -> [WorkActiveRun] {
        let runs: [WorkActiveRun] = tasks.compactMap { (task: WorkTask) -> WorkActiveRun? in
            guard task.state.isOpen, task.state != .blocked, task.state != .review else { return nil }
            let run = task.runs.last
            if task.state == .running {
                if let run, run.phase == .running { return WorkActiveRun(task: task, run: run, phase: .working(since: run.startedAt)) }
                return WorkActiveRun(task: task, run: run, phase: .queued)
            }
            guard let run, run.phase == .requested, case .at(let date) = run.launch, date < end else { return nil }
            return WorkActiveRun(task: task, run: run, phase: date > now ? .scheduled(at: date) : .queued)
        }
        return runs.sorted { lhs, rhs in
            let left = rank(lhs.phase), right = rank(rhs.phase)
            if left.order != right.order { return left.order < right.order }
            if left.date != right.date { return left.date < right.date }
            return lhs.task.id < rhs.task.id
        }
    }

    private static func isScheduled(_ task: WorkTask, before end: Date) -> Bool {
        guard let run = task.runs.last, run.phase == .requested, case .at(let date) = run.launch else { return false }
        return date < end
    }

    private static func rank(_ phase: WorkActiveRun.Phase) -> (order: Int, date: Date) {
        switch phase {
        case .working(let since): return (0, since ?? .distantFuture)
        case .queued: return (1, .distantPast)
        case .scheduled(let at): return (2, at)
        }
    }

    private static func endOfDay(_ now: Date, zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
    }
}

/// Las pestañas de la Bandeja: todo lo que te espera, por canal o por tipo.
enum WorkInboxFilter: String, CaseIterable, Identifiable, Sendable {
    case all, whatsapp, gmail, meet, agents, replies, blocked

    var id: String { rawValue }

    /// Los avisos de los servidores (permisos, secretos…) frenan a un agente: van en Todo y en Bloqueadas.
    var includesAttention: Bool { self == .all || self == .blocked }

    func matches(_ need: WorkNeed) -> Bool {
        switch self {
        case .all: return true
        case .whatsapp: return need.channel == "whatsapp"
        case .gmail: return need.channel == "gmail"
        case .meet: return need.channel == "meet"
        case .agents:
            if case .review = need { return true }
            return need.channel == "agent"
        case .replies:
            if case .reply = need { return true }
            return false
        case .blocked:
            if case .blocked = need { return true }
            return false
        }
    }
}

extension WorkNeed {
    /// Origen de lo que espera (`whatsapp`, `gmail`, `agent`…), si se sabe.
    var channel: String? {
        switch self {
        case .blocked(let task), .review(let task): return task.source?.kind
        case .reply(let item): return item.task.source?.kind
        case .proposal(let item): return item.proposal.source?.kind
        }
    }

    /// Desde cuándo espera (para ordenar y decir «hace 14 min»).
    var since: Date {
        switch self {
        case .blocked(let task), .review(let task): return task.updatedAt
        case .reply(let item):
            if case .failed(let at, _) = item.reply.status { return at }
            return item.reply.draft?.at ?? item.task.updatedAt
        case .proposal(let item): return item.proposal.createdAt
        }
    }
}
