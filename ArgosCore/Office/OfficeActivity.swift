//
//  OfficeActivity.swift
//  ArgosCore
//
//  Lo último que hizo la oficina (Argos 3.0, fase 6c), para la pantalla Oficina, lógica pura:
//  lo que apuntaron sus puestos en el log (propuestas, duplicados, resueltas, borradores,
//  respuestas que salieron solas, el resumen del día) y lo que terminaron los agentes. Quién lo
//  hizo sale del autor del evento; el título, de la tarea o la propuesta que ya conoce la app.
//

import Foundation

struct OfficeActivityItem: Identifiable, Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case proposed, merged, resolved, drafted, sentAlone, ackedAlone, sendFailed, wroteSummary
        /// Un agente terminó una ejecución (`done`: la dio por hecha).
        case finished(done: Bool)
    }

    let id: ULID
    let at: Date
    /// `recepcion-whatsapp`, `coordinacion`… o el motor del agente (`claude`).
    let actor: String
    let action: Action
    /// La tarea o la propuesta, si se sabe.
    let subject: String?
    let task: ULID?
}

enum OfficeActivity {

    /// Lo más reciente primero, desde `since`.
    static func recent(_ events: [WorkEvent], tasks: [WorkTask], proposals: [WorkProposal],
                       since: Date, limit: Int = 8) -> [OfficeActivityItem] {
        let taskTitles = Dictionary(tasks.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let proposalTitles = Dictionary(proposals.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        var items: [OfficeActivityItem] = []
        let recent = events.filter { $0.ts >= since }.sorted { ($0.ts, $0.id.string) > ($1.ts, $1.id.string) }
        for event in recent {
            guard let item = item(for: event, taskTitles: taskTitles, proposalTitles: proposalTitles) else { continue }
            items.append(item)
            if items.count == limit { break }
        }
        return items
    }

    private static func item(for event: WorkEvent, taskTitles: [ULID: String],
                             proposalTitles: [ULID: String]) -> OfficeActivityItem? {
        let title = event.task.flatMap { taskTitles[$0] ?? proposalTitles[$0] }
            ?? event.data["title"]?.stringValue
        func make(_ action: OfficeActivityItem.Action, actor: String? = nil) -> OfficeActivityItem {
            OfficeActivityItem(id: event.id, at: event.ts, actor: actor ?? event.by.id, action: action,
                               subject: title, task: event.task)
        }
        if event.kind == .runFinished {
            let engine = event.data["engine"]?.stringValue ?? "claude"
            return make(.finished(done: event.data["state"]?.stringValue == "done"), actor: engine)
        }
        guard event.by.kind == "office" else { return nil }
        switch event.kind {
        case .proposalCreated: return make(.proposed)
        case .proposalMerged: return make(.merged)
        case .proposalResolved: return make(.resolved)
        case .replyDrafted: return make(.drafted)
        case .replySent: return make(.sentAlone)
        case .replyAcked: return make(.ackedAlone)
        case .replyFailed: return make(.sendFailed)
        case .officeSummary: return make(.wroteSummary)
        default: return nil
        }
    }
}
