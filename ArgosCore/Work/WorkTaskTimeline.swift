//
//  WorkTaskTimeline.swift
//  ArgosCore
//
//  La línea de tiempo del detalle de una tarea: de dónde salió, sus comentarios, cada
//  ejecución (pedida, empezada, terminada), la respuesta a quien la pidió y el cierre, en orden.
//  Sale de lo plegado (la tarea ya trae todo eso); lógica pura.
//

import Foundation

struct WorkTimelineEntry: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// Se creó (a mano o al aceptar una propuesta de un chat o correo).
        case created(by: WorkEvent.Actor, source: WorkTask.Source?)
        case comment(WorkTask.Comment)
        /// Ejecución `number` (desde 1): pedida, empezada o terminada.
        case runRequested(WorkRun, number: Int)
        case runStarted(WorkRun, number: Int)
        case runFinished(WorkRun, number: Int)
        /// Acuse de recibo enviado al aceptarla.
        case acked(WorkAck)
        /// Comunicación dejó el borrador de la respuesta.
        case replyDrafted
        case replyQueued(text: String)
        case replyFailed(reason: String)
        case replySent(text: String)
        case replyDismissed
        /// Se cerró: hecha o descartada.
        case closed(WorkTask.State)
    }

    let at: Date
    let kind: Kind
    /// Desempata lo que pasó en el mismo instante (y da un id estable).
    let order: Int

    var id: Int { order }
}

enum WorkTaskTimeline {

    static func entries(_ task: WorkTask) -> [WorkTimelineEntry] {
        var raw: [(Date, WorkTimelineEntry.Kind)] = [(task.createdAt, .created(by: task.createdBy, source: task.source))]
        raw += task.comments.map { ($0.at, .comment($0)) }
        for (index, run) in task.runs.enumerated() {
            let number = index + 1
            raw.append((run.requestedAt, .runRequested(run, number: number)))
            if let started = run.startedAt { raw.append((started, .runStarted(run, number: number))) }
            if run.phase == .finished { raw.append((run.finishedAt ?? run.startedAt ?? run.requestedAt, .runFinished(run, number: number))) }
        }
        if let ack = task.ack { raw.append((ack.at, .acked(ack))) }
        raw += reply(task.reply)
        if !task.state.isOpen {
            // El último cambio de la tarea (la respuesta va aparte y no lo mueve); nunca antes de
            // que terminara su última ejecución.
            let lastRun = task.runs.compactMap(\.finishedAt).max() ?? task.createdAt
            raw.append((max(task.updatedAt, lastRun), .closed(task.state)))
        }
        return raw.enumerated()
            .map { WorkTimelineEntry(at: $0.element.0, kind: $0.element.1, order: $0.offset) }
            .sorted { $0.at != $1.at ? $0.at < $1.at : $0.order < $1.order }
    }

    private static func reply(_ reply: WorkReply?) -> [(Date, WorkTimelineEntry.Kind)] {
        guard let reply else { return [] }
        var raw: [(Date, WorkTimelineEntry.Kind)] = []
        if let draft = reply.draft { raw.append((draft.at, .replyDrafted)) }
        switch reply.status {
        case .requested, .drafted: break
        case .queued(let at, let text): raw.append((at, .replyQueued(text: text)))
        case .failed(let at, let reason): raw.append((at, .replyFailed(reason: reason)))
        case .sent(let at, let text): raw.append((at, .replySent(text: text)))
        case .dismissed(let at): raw.append((at, .replyDismissed))
        }
        return raw
    }

    /// Cuánto duró una ejecución terminada (o lleva, si sigue): de empezar a terminar.
    static func duration(of run: WorkRun, now: Date = Date()) -> TimeInterval? {
        guard let started = run.startedAt else { return nil }
        return max(0, (run.finishedAt ?? now).timeIntervalSince(started))
    }
}
