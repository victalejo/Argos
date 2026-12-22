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

/// Algo de la Bandeja: un aviso de un servidor, algo del log que te espera, una respuesta que
/// Comunicación aún redacta o una propuesta que la oficina dio por resuelta.
enum WorkInboxEntry: Identifiable, Hashable {
    case attention(AttentionItem)
    case need(WorkNeed)
    case drafting(WorkReplyItem)
    case resolved(WorkProposal)

    var id: String {
        switch self {
        case .attention(let item): return "attention-" + item.id
        case .need(let need): return need.id
        case .drafting(let item): return "drafting-" + item.id.string
        case .resolved(let proposal): return "resolved-" + proposal.id.string
        }
    }

    /// Lo abierto de una pestaña: avisos primero y luego lo más reciente arriba.
    @MainActor static func open(store: WorkLogStore, attention: [AttentionItem], filter: WorkInboxFilter) -> [WorkInboxEntry] {
        let digest = WorkToday.digest(tasks: store.tasks, inbox: store.inbox, replies: store.replies)
        let urgent: [WorkInboxEntry] = filter.includesAttention ? attention.filter(\.needsResponse).map { .attention($0) } : []
        let needs: [WorkInboxEntry] = digest.needs.filter(filter.matches)
            .sorted { (lhs: WorkNeed, rhs: WorkNeed) -> Bool in lhs.since != rhs.since ? lhs.since > rhs.since : lhs.id < rhs.id }
            .map { .need($0) }
        let drafting: [WorkInboxEntry] = filter == .all || filter == .replies
            ? store.replies.filter { (item: WorkReplyItem) -> Bool in
                if case .requested = item.reply.status { return true }
                return false
            }.map { .drafting($0) }
            : []
        return urgent + needs + drafting
    }

    /// Cuántas hay en cada pestaña (para las cifras de las pestañas).
    @MainActor static func counts(store: WorkLogStore, attention: [AttentionItem]) -> [WorkInboxFilter: Int] {
        let digest = WorkToday.digest(tasks: store.tasks, inbox: store.inbox, replies: store.replies)
        let urgent = attention.filter(\.needsResponse).count
        var counts: [WorkInboxFilter: Int] = [:]
        for filter in WorkInboxFilter.allCases {
            counts[filter] = digest.needs.filter(filter.matches).count + (filter.includesAttention ? urgent : 0)
        }
        return counts
    }
}

/// La Bandeja: pestañas por canal y todo lo que te espera en una lista. En el iPhone/iPad cada
/// fila lleva a su detalle; en el Mac (`selection`), el detalle se ve al lado.
struct WorkInboxList: View {
    let store: WorkLogStore
    var attention: [AttentionItem] = []
    var onOpenAttention: (AttentionItem) -> Void = { _ in }
    var selection: Binding<String?>?
    @Binding var filter: WorkInboxFilter

    var body: some View {
        let entries = WorkInboxEntry.open(store: store, attention: attention, filter: filter)
        List(selection: selection) {
            if entries.isEmpty {
                Text(emptyText).foregroundStyle(.secondary)
            }
            ForEach(entries) { (entry: WorkInboxEntry) in
                row(entry).tag(entry.id)
            }
            if filter == .all && !store.resolved.isEmpty {
                resolvedSection
            }
            if filter == .replies {
                Section {} footer: { Text(repliesFooter) }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            WorkInboxChips(filter: $filter, counts: WorkInboxEntry.counts(store: store, attention: attention))
        }
    }

    private var repliesFooter: LocalizedStringKey {
        if store.replyPolicies.contains(where: { (policy: WorkReplyTrust) -> Bool in !policy.removed && policy.auto }) {
            return "Comunicación las redacta cuando una tarea de WhatsApp o de correo queda hecha. Solo salen sin tu aprobación las de los chats que respondes sin preguntar."
        }
        return "Comunicación las redacta cuando una tarea de WhatsApp o de correo queda hecha. Nada se envía sin que lo apruebes."
    }

    /// El chat de la respuesta responde sin preguntar: el borrador saldrá solo.
    private func sendsAlone(_ need: WorkNeed) -> Bool {
        guard case .reply(let item) = need else { return false }
        return store.replyTrust(for: item.task.source, project: item.task.project?.id)?.auto == true
    }

    private var emptyText: LocalizedStringKey {
        filter == .all ? "Nada te espera. Lo que la oficina saque de tus chats y correos llegará aquí." : "Nada en esta pestaña."
    }

    @ViewBuilder
    private func row(_ entry: WorkInboxEntry) -> some View {
        if selection != nil {
            label(entry)
        } else {
            switch entry {
            case .attention(let item):
                Button { onOpenAttention(item) } label: { label(entry) }
                    .buttonStyle(.plain)
            case .need(let need):
                NavigationLink(value: Self.route(need)) { label(entry) }
            case .drafting(let item):
                NavigationLink(value: WorkReplyRoute(id: item.id)) { label(entry) }
            case .resolved(let proposal):
                NavigationLink(value: WorkProposalRoute(id: proposal.id)) { label(entry) }
            }
        }
    }

    /// A dónde lleva una fila en el iPhone/iPad.
    static func route(_ need: WorkNeed) -> AnyHashable {
        switch need {
        case .blocked(let task), .review(let task): return AnyHashable(task.id)
        case .reply(let item): return AnyHashable(WorkReplyRoute(id: item.id))
        case .proposal(let item): return AnyHashable(WorkProposalRoute(id: item.id))
        }
    }

    @ViewBuilder
    private func label(_ entry: WorkInboxEntry) -> some View {
        switch entry {
        case .attention(let item):
            WorkAttentionRow(item: item)
        case .need(let need):
            WorkNeedRow(need: need, now: Date(), showsAge: true, sendsAlone: sendsAlone(need))
                .modifier(WorkNeedActions(store: store, need: need))
        case .drafting(let item):
            WorkReplyRow(item: item)
        case .resolved(let proposal):
            WorkResolvedRow(proposal: proposal)
                .swipeActions(edge: .trailing) {
                    Button("Devolver a la Bandeja", systemImage: "arrow.uturn.backward") { store.reopen(proposal) }
                }
                .contextMenu {
                    Button("Devolver a la Bandeja", systemImage: "arrow.uturn.backward") { store.reopen(proposal) }
                }
        }
    }

    private var resolvedSection: some View {
        Section {
            ForEach(store.resolved) { (proposal: WorkProposal) in
                row(.resolved(proposal)).tag(WorkInboxEntry.resolved(proposal).id)
            }
        } header: {
            Text("Resueltas por la oficina")
        } footer: {
            Text("Dijiste en el chat que ya estaban hechas. Si no es así, devuélvelas a la Bandeja.")
        }
    }
}

/// Deslizar o menú contextual: aceptar o descartar una propuesta, no responder a un borrador.
private struct WorkNeedActions: ViewModifier {
    let store: WorkLogStore
    let need: WorkNeed

    func body(content: Content) -> some View {
        switch need {
        case .proposal(let item):
            content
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
        case .reply(let item):
            content
                .swipeActions(edge: .trailing) {
                    Button("No responder", systemImage: "xmark", role: .destructive) { store.dismissReply(for: item.task) }
                }
                .contextMenu {
                    Button("No responder", systemImage: "xmark", role: .destructive) { store.dismissReply(for: item.task) }
                }
        case .blocked, .review:
            content
        }
    }
}

/// Las pestañas de la Bandeja, con cuántas hay en cada una.
private struct WorkInboxChips: View {
    @Binding var filter: WorkInboxFilter
    let counts: [WorkInboxFilter: Int]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nada se ejecuta sin pasar por aquí.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(WorkInboxFilter.allCases) { (choice: WorkInboxFilter) in
                        chip(choice)
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        #if os(iOS)
        .background(.bar, ignoresSafeAreaEdges: [])
        #else
        .background(.bar)
        #endif
    }

    private func chip(_ choice: WorkInboxFilter) -> some View {
        let selected = choice == filter
        let count = counts[choice] ?? 0
        return Button { filter = choice } label: {
            HStack(spacing: 4) {
                Text(Self.title(choice))
                if count > 0 {
                    Text(count, format: .number).monospacedDigit().foregroundStyle(selected ? Color.white : Color.secondary)
                }
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.accentColor : Color.secondary.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static func title(_ filter: WorkInboxFilter) -> String {
        switch filter {
        case .all: return String(localized: "Todo")
        case .whatsapp: return "WhatsApp"
        case .gmail: return "Gmail"
        case .meet: return String(localized: "Reuniones")
        case .agents: return String(localized: "Agentes")
        case .replies: return String(localized: "Respuestas")
        case .blocked: return String(localized: "Bloqueadas")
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

    /// Se puede aceptar sin abrir el editor: comenta su tarea o ya trae proyecto seguro.
    static func canAcceptDirectly(_ item: WorkInboxItem) -> Bool {
        item.target != nil || hasSureProject(item.proposal)
    }

    /// Trae proyecto y la Recepción no dudó de cuál era.
    static func hasSureProject(_ proposal: WorkProposal) -> Bool {
        proposal.project != nil && !proposal.projectUnsure
    }

    /// «pamela» o, si la Recepción dudó entre los proyectos de la fuente, «pamela (por confirmar)».
    static func projectName(_ proposal: WorkProposal) -> String? {
        guard let project = proposal.project else { return nil }
        return proposal.projectUnsure ? String(localized: "\(project.name) (por confirmar)") : project.name
    }

    /// «pamela · WhatsApp · Equipo, de Lina · 2 seguimientos».
    static func subtitle(_ item: WorkInboxItem) -> String {
        var parts: [String] = []
        if let target = item.target {
            parts.append(String(localized: "Para «\(target.title)»"))
        } else if let project = projectName(item.proposal) {
            parts.append(project)
        }
        if let source = item.proposal.source { parts.append(WorkTaskStyle.sourceLabel(source)) }
        if !item.followups.isEmpty { parts.append(String(localized: "\(item.followups.count) seguimientos")) }
        return parts.joined(separator: " · ")
    }
}

/// Un aviso de un servidor elegido en la Bandeja del Mac: qué es y abrirlo donde se responde.
struct WorkAttentionDetail: View {
    let item: AttentionItem
    let onOpen: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(item.kind.label, systemImage: item.kind.systemImage)
        } description: {
            VStack(spacing: 4) {
                Text(item.title)
                if !item.detail.isEmpty { Text(item.detail) }
            }
        } actions: {
            Button("Abrir", action: onOpen)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }
}

#if os(macOS)
/// La Bandeja del Mac: la lista a la izquierda y lo elegido a la derecha. Si lo elegido se
/// va (se aceptó, se envió), pasa a lo siguiente.
struct WorkInboxSplit<Detail: View>: View {
    let store: WorkLogStore
    let attention: [AttentionItem]
    @Binding var filter: WorkInboxFilter
    @Binding var selection: String?
    @ViewBuilder let detail: (WorkInboxEntry) -> Detail

    var body: some View {
        let entries = WorkInboxEntry.open(store: store, attention: attention, filter: filter)
            + (filter == .all ? store.resolved.map { WorkInboxEntry.resolved($0) } : [])
        HStack(spacing: 0) {
            WorkInboxList(store: store, attention: attention, selection: $selection, filter: $filter)
                .frame(minWidth: 300, idealWidth: 360, maxWidth: 420)
            Divider()
            Group {
                if let entry = entries.first(where: { $0.id == selection }) {
                    detail(entry).id(entry.id)
                } else {
                    ContentUnavailableView("Nada elegido", systemImage: "tray",
                                           description: Text("Elige algo de la lista para verlo aquí."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: entries.map(\.id), initial: true) { (old: [String], ids: [String]) in
            guard selection.map({ !ids.contains($0) }) ?? true else { return }
            // Lo siguiente a lo que se fue (o lo primero).
            let gone = selection.flatMap { old.firstIndex(of: $0) } ?? 0
            selection = ids.isEmpty ? nil : ids[min(gone, ids.count - 1)]
        }
    }
}
#endif
