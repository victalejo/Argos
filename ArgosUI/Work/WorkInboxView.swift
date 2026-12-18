//
//  WorkInboxView.swift
//  ArgosUI
//
//  La Bandeja (Mac e iPhone/iPad): arriba, las respuestas por enviar a quien pidió una tarea
//  ya hecha; después, las propuestas que la oficina sacó de chats y correos. Nada es una tarea
//  hasta que el usuario la acepta (tal cual o editada) o la descarta. Al final, lo que la
//  oficina dio por resuelto esta semana, para devolverlo si se equivocó.
//

import SwiftUI

/// Destino de navegación de una propuesta (las tareas navegan por su `ULID`).
struct WorkProposalRoute: Hashable {
    let id: ULID
}

/// Una tarea recién aceptada que se abre con la hoja de lanzar (tras «Aceptar y lanzar»).
struct WorkLaunchRoute: Hashable {
    let id: ULID
}

struct WorkInboxList: View {
    let store: WorkLogStore

    var body: some View {
        List {
            if !store.replies.isEmpty {
                WorkReplySection(store: store)
                if !store.inbox.isEmpty {
                    Section("Propuestas") { proposals }
                }
            } else {
                proposals
            }
            if !store.resolved.isEmpty {
                resolvedSection
            }
        }
    }

    private var proposals: some View {
        ForEach(store.inbox) { (item: WorkInboxItem) in
            NavigationLink(value: WorkProposalRoute(id: item.id)) {
                WorkProposalRow(item: item)
            }
            .swipeActions(edge: .leading) {
                if WorkProposalStyle.canAcceptDirectly(item) {
                    Button("Aceptar", systemImage: "checkmark") { store.accept(item) }
                        .tint(.green)
                }
            }
            .swipeActions(edge: .trailing) {
                Button("Descartar", systemImage: "xmark", role: .destructive) { store.reject(item) }
            }
            .contextMenu {
                if WorkProposalStyle.canAcceptDirectly(item) {
                    Button("Aceptar", systemImage: "checkmark") { store.accept(item) }
                }
                Button("Descartar", systemImage: "xmark", role: .destructive) { store.reject(item) }
            }
        }
    }

    private var resolvedSection: some View {
        Section {
            ForEach(store.resolved) { (proposal: WorkProposal) in
                NavigationLink(value: WorkProposalRoute(id: proposal.id)) {
                    WorkResolvedRow(proposal: proposal)
                }
                .swipeActions(edge: .trailing) {
                    Button("Devolver a la Bandeja", systemImage: "arrow.uturn.backward") { store.reopen(proposal) }
                }
                .contextMenu {
                    Button("Devolver a la Bandeja", systemImage: "arrow.uturn.backward") { store.reopen(proposal) }
                }
            }
        } header: {
            Text("Resueltas por la oficina")
        } footer: {
            Text("Dijiste en el chat que ya estaban hechas. Si no es así, devuélvelas a la Bandeja.")
        }
    }
}

/// Una propuesta que la oficina dio por resuelta: título y por qué.
struct WorkResolvedRow: View {
    let proposal: WorkProposal

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "checkmark.circle")
                .foregroundStyle(.green)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(proposal.title).lineLimit(2).foregroundStyle(.secondary)
                if let reason = WorkProposalStyle.resolvedReason(proposal) {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct WorkProposalRow: View {
    let item: WorkInboxItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: WorkProposalStyle.symbol(item.proposal.kind))
                .foregroundStyle(.tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.proposal.title).lineLimit(2)
                Text(WorkProposalStyle.subtitle(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let quote = item.proposal.source?.quote {
                    Text("«\(quote)»")
                        .font(.caption)
                        .italic()
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if WorkProposalStyle.isUrgent(item) {
                Image(systemName: "flag.fill")
                    .foregroundStyle(.red)
                    .accessibilityLabel(Text("Urgente"))
            }
        }
        .padding(.vertical, 2)
    }
}

/// Textos y símbolos de las propuestas (compartidos por fila y detalle).
enum WorkProposalStyle {

    static func symbol(_ kind: WorkProposal.Kind) -> String {
        switch kind {
        case .task: return "tray.and.arrow.down"
        case .question: return "questionmark.bubble"
        case .followup: return "arrowshape.turn.up.left"
        }
    }

    static func kindName(_ kind: WorkProposal.Kind) -> String {
        switch kind {
        case .task: return String(localized: "Tarea propuesta")
        case .question: return String(localized: "Pregunta")
        case .followup: return String(localized: "Seguimiento")
        }
    }

    /// Por qué la oficina la dio por resuelta (con el proyecto, si lo tiene).
    static func resolvedReason(_ proposal: WorkProposal) -> String? {
        guard case .resolved(_, _, let reason, _) = proposal.status else { return nil }
        let text = [proposal.project?.name, reason].compactMap { $0 }.joined(separator: " · ")
        return text.isEmpty ? nil : text
    }

    static func isUrgent(_ item: WorkInboxItem) -> Bool {
        item.proposal.priority == .high || item.followups.contains { $0.priority == .high }
    }

    /// Se puede aceptar sin abrir el editor: comenta su tarea o ya trae proyecto.
    static func canAcceptDirectly(_ item: WorkInboxItem) -> Bool {
        item.target != nil || item.proposal.project != nil
    }

    /// «pamela · WhatsApp · Equipo, de Lina · 2 seguimientos».
    static func subtitle(_ item: WorkInboxItem) -> String {
        var parts: [String] = []
        if let target = item.target {
            parts.append(String(localized: "Para «\(target.title)»"))
        } else if let project = item.proposal.project {
            parts.append(project.name)
        }
        if let source = item.proposal.source { parts.append(WorkTaskStyle.sourceLabel(source)) }
        if !item.followups.isEmpty { parts.append(String(localized: "\(item.followups.count) seguimientos")) }
        return parts.joined(separator: " · ")
    }
}
