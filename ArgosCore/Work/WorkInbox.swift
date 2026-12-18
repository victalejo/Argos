//
//  WorkInbox.swift
//  ArgosCore
//
//  La Bandeja (lógica pura): qué propuestas abiertas se muestran, cómo se agrupan los
//  seguimientos y qué eventos escribe aceptar o descartar. Las vistas nunca escriben eventos
//  a mano: piden una acción y `WorkLogStore` guarda lo que devuelve aquí.
//

import Foundation

/// Un elemento de la Bandeja: una propuesta abierta con sus seguimientos.
struct WorkInboxItem: Identifiable, Hashable, Sendable {
    let proposal: WorkProposal
    /// Seguimientos abiertos de esta propuesta (se aceptan o descartan con ella).
    let followups: [WorkProposal]
    /// Si es un seguimiento de una tarea que ya existe: esa tarea (aceptar = comentarla).
    let target: WorkTask?

    var id: ULID { proposal.id }
}

enum WorkInbox {

    /// Propuestas abiertas listas para la Bandeja: lo urgente primero, luego lo que vence
    /// antes y luego lo más reciente. Un seguimiento de otra propuesta abierta va dentro de
    /// ella; uno de una tarea se ofrece como comentario de esa tarea; uno de algo que ya no
    /// está (descartado o desconocido) se muestra como propuesta suelta.
    static func items(proposals: [WorkProposal], tasks: [WorkTask]) -> [WorkInboxItem] {
        let open = proposals.filter(\.status.isOpen)
        let byID = Dictionary(open.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tasksByID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var nested: [ULID: [WorkProposal]] = [:]
        var roots: [WorkProposal] = []
        for proposal in open {
            let root = root(of: proposal.id, in: byID)
            if root == proposal.id { roots.append(proposal) } else { nested[root, default: []].append(proposal) }
        }
        let items = roots.map { (proposal: WorkProposal) -> WorkInboxItem in
            // Una raíz que cerraba un ciclo apunta a otra propuesta abierta, nunca a una tarea.
            let target = proposal.followupOf.flatMap { byID[$0] == nil ? tasksByID[$0] : nil }
            let followups = (nested[proposal.id] ?? []).sorted { $0.createdAt < $1.createdAt }
            return WorkInboxItem(proposal: proposal, followups: followups, target: target)
        }
        return items.sorted(by: inboxOrder)
    }

    /// Propuesta abierta de la que cuelga `id`: sigue la cadena de seguimientos (C de B y B
    /// de A van con A). En un ciclo (dos propuestas unidas entre sí) manda la más antigua.
    private static func root(of id: ULID, in open: [ULID: WorkProposal]) -> ULID {
        var path: [ULID] = [id]
        var current = id
        while let parent = open[current]?.followupOf, open[parent] != nil {
            if let start = path.firstIndex(of: parent) { return path[start...].min() ?? parent }
            path.append(parent)
            current = parent
        }
        return current
    }

    private static func inboxOrder(_ lhs: WorkInboxItem, _ rhs: WorkInboxItem) -> Bool {
        let left = lhs.proposal, right = rhs.proposal
        let lu = left.priority == .high || lhs.followups.contains { $0.priority == .high }
        let ru = right.priority == .high || rhs.followups.contains { $0.priority == .high }
        if lu != ru { return lu }
        let ld = left.due.flatMap(WorkCalendar.deadline(of:)) ?? .distantFuture
        let rd = right.due.flatMap(WorkCalendar.deadline(of:)) ?? .distantFuture
        if ld != rd { return ld < rd }
        return left.createdAt != right.createdAt ? left.createdAt > right.createdAt : left.id > right.id
    }

    /// La tarea que crearía aceptarla tal cual, sin guardarla: para saber en qué servidor se
    /// lanzaría (y confiar en su chat desde ahí).
    static func task(from proposal: WorkProposal) -> WorkTask {
        WorkTask(id: proposal.id, title: proposal.title, notes: proposal.detail, project: proposal.project, state: .pending,
                 blockedReason: nil, priority: proposal.priority, due: proposal.due, recurrence: nil, assignee: .me,
                 source: proposal.source, createdAt: proposal.createdAt, createdBy: proposal.createdBy,
                 updatedAt: proposal.createdAt, comments: [])
    }

    /// La tarea que crearía aceptar la propuesta tal cual (también para «Editar y aceptar»).
    static func draft(of proposal: WorkProposal) -> WorkTaskDraft {
        WorkTaskDraft(title: proposal.title, notes: proposal.detail, project: proposal.project, priority: proposal.priority,
                      due: proposal.due, recurrence: nil, assignee: .me, source: proposal.source)
    }

    /// Aceptar. Un seguimiento de una tarea se convierte en comentario de esa tarea; lo demás
    /// crea la tarea con el id de la propuesta (con `draft`, si se editó) y sus seguimientos
    /// quedan como comentarios. Vacío si no hay nada que escribir (título no válido).
    static func accept(_ item: WorkInboxItem, draft: WorkTaskDraft? = nil, by actor: WorkEvent.Actor,
                       now: Date = Date()) -> [WorkEvent] {
        if let target = item.target, draft == nil {
            var events: [WorkEvent] = []
            for proposal in [item.proposal] + item.followups {
                guard let comment = WorkTaskActions.comment(commentText(proposal), on: target, by: actor, now: now) else { continue }
                events.append(comment)
                events.append(accepted(proposal, into: target.id, asComment: true, by: actor, now: now))
            }
            return events
        }
        guard let created = WorkTaskActions.create(draft ?? self.draft(of: item.proposal), id: item.proposal.id,
                                                   by: actor, now: now),
              let task = created.task else { return [] }
        var events = [created, accepted(item.proposal, into: task, asComment: false, by: actor, now: now)]
        for followup in item.followups {
            let text = commentText(followup)
            guard WorkFold.isText(text, limit: WorkFold.commentLimit) else { continue }
            events.append(WorkEvent(ts: now, task: task, kind: .taskComment, by: actor, data: ["text": .string(text)]))
            events.append(accepted(followup, into: task, asComment: true, by: actor, now: now))
        }
        return events
    }

    /// Lo que la oficina dio por resuelto en los últimos `days` días, lo más reciente primero,
    /// para revisarlo y devolverlo a la Bandeja si hace falta. Los seguimientos resueltos con
    /// su propuesta no salen aparte: vuelven con ella.
    static func resolved(proposals: [WorkProposal], now: Date = Date(), days: Int = 7) -> [WorkProposal] {
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        let resolved = proposals.filter { (proposal: WorkProposal) -> Bool in
            if case .resolved(let at, _, _, _) = proposal.status { return at >= since }
            return false
        }
        let ids = Set(resolved.map(\.id))
        return resolved
            .filter { $0.followupOf.map { !ids.contains($0) } ?? true }
            .sorted { resolvedAt($0) > resolvedAt($1) }
    }

    /// Devolver a la Bandeja lo que la oficina dio por resuelto, con sus seguimientos resueltos
    /// (en cadena). Vacío si la propuesta no está resuelta.
    static func reopen(_ proposal: WorkProposal, in proposals: [WorkProposal], by actor: WorkEvent.Actor,
                       now: Date = Date()) -> [WorkEvent] {
        guard case .resolved = proposal.status else { return [] }
        var family: [ULID] = [proposal.id]
        var front: Set<ULID> = [proposal.id]
        while !front.isEmpty {
            let next = proposals.filter { (candidate: WorkProposal) -> Bool in
                guard case .resolved = candidate.status, let parent = candidate.followupOf else { return false }
                return front.contains(parent) && !family.contains(candidate.id)
            }.map(\.id)
            family.append(contentsOf: next)
            front = Set(next)
        }
        return family.map { WorkEvent(ts: now, task: $0, kind: .proposalReopened, by: actor, data: [:]) }
    }

    private static func resolvedAt(_ proposal: WorkProposal) -> Date {
        if case .resolved(let at, _, _, _) = proposal.status { return at }
        return proposal.createdAt
    }

    /// Descartar la propuesta y sus seguimientos, con un motivo opcional (para afinar la
    /// recepción).
    static func reject(_ item: WorkInboxItem, reason: String? = nil, by actor: WorkEvent.Actor,
                       now: Date = Date()) -> [WorkEvent] {
        let text = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var data: [String: JSONValue] = [:]
        if WorkFold.isLine(text, limit: WorkFold.reasonLimit) { data["reason"] = .string(text) }
        return ([item.proposal] + item.followups).map { proposal in
            WorkEvent(ts: now, task: proposal.id, kind: .proposalRejected, by: actor, data: data)
        }
    }

    /// Texto del comentario que deja un seguimiento: qué añade y la cita de quién lo dijo.
    static func commentText(_ proposal: WorkProposal) -> String {
        var parts = [proposal.title]
        if !proposal.detail.isEmpty { parts.append(proposal.detail) }
        if let quote = proposal.source?.quote {
            let who = proposal.source?.from.map { "\($0): " } ?? ""
            parts.append("> \(who)\(quote)")
        }
        return String(parts.joined(separator: "\n\n").prefix(WorkFold.commentLimit))
    }

    private static func accepted(_ proposal: WorkProposal, into task: ULID, asComment: Bool, by actor: WorkEvent.Actor,
                                 now: Date) -> WorkEvent {
        WorkEvent(ts: now, task: proposal.id, kind: .proposalAccepted, by: actor,
                  data: ["as": .string(asComment ? "comment" : "task"), "into": .string(task.string)])
    }
}
