//
//  WorkProposal.swift
//  ArgosCore
//
//  Una propuesta de la Bandeja (Argos 3.0, fase 2): trabajo que alguien pidió en una fuente
//  (WhatsApp, Gmail, un agente) y que la oficina propone. No es una tarea hasta que el usuario
//  la acepta: entonces se crea la tarea con EL MISMO id, así que tarea y propuesta quedan
//  enlazadas sin campos extra. Sale de plegar `proposal.created/accepted/rejected/merged/
//  resolved/reopened`; todo lo leído del log se valida, porque lo escribe la oficina a partir
//  de mensajes de terceros.
//

import Foundation

struct WorkProposal: Identifiable, Hashable, Sendable {

    enum Kind: String, Sendable {
        /// Alguien pide un trabajo.
        case task
        /// Añade algo a una propuesta o tarea que ya existe (`followupOf`).
        case followup
        /// Una pregunta que espera respuesta.
        case question
    }

    enum Status: Hashable, Sendable {
        case open
        case accepted(at: Date, by: WorkEvent.Actor)
        case rejected(at: Date, by: WorkEvent.Actor, reason: String?)
        /// La oficina la dio por hecha porque el dueño lo dijo en el chat (`quote`: su mensaje).
        case resolved(at: Date, by: WorkEvent.Actor, reason: String?, quote: String?)

        var isOpen: Bool { self == .open }
    }

    let id: ULID
    var kind: Kind
    var title: String
    /// Lo necesario para hacerlo sin releer el chat (texto de la oficina, no del cliente).
    var detail: String
    var project: WorkTask.ProjectRef?
    var priority: WorkTask.Priority?
    var due: WorkTask.Due?
    /// Fuente, remitente, chat y la cita literal del mensaje que la motivó.
    var source: WorkTask.Source?
    /// Borrador de acuse de recibo para el remitente (en la fase 2 solo se copia).
    var suggestedReply: String?
    /// Propuesta o tarea a la que se suma un seguimiento.
    var followupOf: ULID?
    /// Por qué Coordinación la unió a otra (`proposal.merged`); entonces es un seguimiento.
    var mergedReason: String?
    /// Seguridad de la oficina en que es trabajo real (0…1).
    var confidence: Double?
    /// La fuente escucha para varios proyectos y la Recepción no supo de cuál es: `project` es
    /// el más probable y el dueño lo confirma al aceptarla (no se acepta sin abrirla).
    var projectUnsure = false
    var createdAt: Date
    var createdBy: WorkEvent.Actor
    var status: Status
}

// MARK: - Plegado

enum WorkProposalFold {

    static let replyLimit = 2_000

    /// Propuestas plegadas, de la más reciente a la más antigua.
    static func proposals(from events: [WorkEvent]) -> [WorkProposal] {
        var created: [ULID: WorkProposal] = [:]
        var statuses: [ULID: WorkProposal.Status] = [:]
        var merges: [ULID: (into: ULID, reason: String?)] = [:]
        for event in events.sorted(by: WorkEvent.precedes) {
            guard let id = event.task else { continue }
            switch event.kind {
            case .proposalCreated:
                // La primera válida manda: una propuesta no se edita, se acepta editada.
                if created[id] == nil, let proposal = proposal(id: id, from: event) { created[id] = proposal }
            case .proposalAccepted:
                statuses[id] = .accepted(at: event.ts, by: event.by)
            case .proposalRejected:
                let reason = event.data["reason"]?.stringValue.flatMap { WorkFold.isLine($0, limit: WorkFold.reasonLimit) ? $0 : nil }
                statuses[id] = .rejected(at: event.ts, by: event.by, reason: reason)
            case .proposalResolved:
                // Solo cierra lo abierto: lo que el usuario aceptó o descartó no cambia.
                guard (statuses[id] ?? .open) == .open else { continue }
                let reason = event.data["reason"]?.stringValue.flatMap { WorkFold.isLine($0, limit: WorkFold.reasonLimit) ? $0 : nil }
                let quote = event.data["quote"]?.stringValue.flatMap { WorkFold.isText($0, limit: WorkFold.quoteLimit) ? $0 : nil }
                statuses[id] = .resolved(at: event.ts, by: event.by, reason: reason, quote: quote)
            case .proposalReopened:
                // Deshace solo lo que resolvió la oficina.
                if case .resolved? = statuses[id] { statuses[id] = .open }
            case .proposalMerged:
                // La última manda. Si la meta no existe o no está abierta, la Bandeja la ignora.
                guard let raw = event.data["into"]?.stringValue, let into = ULID(raw), into != id else { continue }
                let reason = event.data["reason"]?.stringValue.flatMap { WorkFold.isLine($0, limit: WorkFold.reasonLimit) ? $0 : nil }
                merges[id] = (into, reason)
            case .taskCreated, .taskUpdated, .taskComment, .officeSummary, .runRequested, .runStarted, .runFinished,
                 .policySet, .policyRemoved, .replyDrafted, .replyRequested, .replyDismissed, .replySent, .replyAcked,
                 .replyQueued, .replyFailed, .other:
                continue
            }
        }
        let folded: [WorkProposal] = created.values.map { (proposal: WorkProposal) -> WorkProposal in
            var copy = proposal
            copy.status = statuses[proposal.id] ?? .open
            if let merge = merges[proposal.id] {
                copy.followupOf = merge.into
                copy.kind = .followup
                copy.mergedReason = merge.reason
            }
            return copy
        }
        return folded.sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id > $1.id }
    }

    private static func proposal(id: ULID, from event: WorkEvent) -> WorkProposal? {
        let data = event.data
        guard let title = data["title"]?.stringValue, WorkFold.isLine(title, limit: WorkFold.titleLimit) else { return nil }
        let kind = data["kind"]?.stringValue.flatMap(WorkProposal.Kind.init(rawValue:)) ?? .task
        var proposal = WorkProposal(id: id, kind: kind, title: title, detail: "", project: nil, priority: nil, due: nil,
                                    source: nil, suggestedReply: nil, followupOf: nil, confidence: nil,
                                    createdAt: event.ts, createdBy: event.by, status: .open)
        if let text = data["detail"]?.stringValue, WorkFold.isText(text, limit: WorkFold.notesLimit) { proposal.detail = text }
        if let value = data["project"] { proposal.project = WorkFold.project(value) }
        proposal.priority = data["priority"]?.stringValue.flatMap(WorkTask.Priority.init(rawValue:))
        if let value = data["due"] { proposal.due = WorkFold.due(value) }
        if let value = data["source"] { proposal.source = WorkFold.source(value) }
        if let text = data["reply"]?.stringValue, WorkFold.isText(text, limit: replyLimit) { proposal.suggestedReply = text }
        if let raw = data["followup_of"]?.stringValue, let target = ULID(raw), target != id { proposal.followupOf = target }
        if kind == .followup && proposal.followupOf == nil { proposal.kind = .task }
        if let number = number(data["confidence"]), (0...1).contains(number) { proposal.confidence = number }
        proposal.projectUnsure = proposal.project != nil && data["project_unsure"]?.boolValue == true
        return proposal
    }

    private static func number(_ value: JSONValue?) -> Double? {
        switch value {
        case .double(let number)?: return number
        case .int(let number)?: return Double(number)
        default: return nil
        }
    }
}
