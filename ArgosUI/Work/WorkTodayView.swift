//
//  WorkTodayView.swift
//  ArgosUI
//
//  Hoy (Mac e iPhone/iPad): la fecha en hora de Colombia, las cifras del día, lo que te
//  necesita (avisos de los servidores y lo del log), lo que está en marcha y lo que vence hoy.
//  Cada fila lleva a su detalle: nada se aprueba ni se envía desde aquí sin verlo entero.
//

import SwiftUI

struct WorkTodayView: View {
    let store: WorkLogStore
    /// Avisos de los servidores que piden respuesta (permisos, secretos, puertos…).
    let attention: [AttentionItem]
    let onOpenAttention: (AttentionItem) -> Void
    let onOpenInbox: () -> Void
    let onOpenOffice: (() -> Void)?
    let onToggle: (WorkTask) -> Void

    @State private var showsSummary = false

    /// Lo que cabe en «Te necesita» antes de mandar al resto a la Bandeja.
    static let visibleNeeds = 5

    var body: some View {
        list(now: Date())
            .sheet(isPresented: $showsSummary) { summarySheet }
    }

    /// La lista es la raíz (sin `TimelineView` encima) para que el título grande siga al scroll;
    /// solo la línea de la fecha se refresca cada minuto, y lo demás con cada cambio del log.
    private func list(now: Date) -> some View {
        let digest = WorkToday.digest(tasks: store.tasks, inbox: store.inbox, replies: store.replies, now: now)
        let urgent = attention.filter(\.needsResponse)
        return List {
            Section { header(digest, urgent: urgent.count, now: now) }
            needsSection(digest.needs, urgent: urgent, now: now)
            activeSection(digest.active, now: now)
            dueSection(digest.due)
        }
    }

    // MARK: - Cabecera

    private func header(_ digest: WorkTodayDigest, urgent: Int, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                TimelineView(.everyMinute) { (context: TimelineViewDefaultContext) in
                    Text(Self.dateLine(context.date))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                }
                Spacer()
                if WorkSummaryFold.current(store.summaries, now: now) != nil {
                    Button("Resumen del día") { showsSummary = true }
                        .buttonStyle(.borderless)
                        .font(.callout)
                }
            }
            stats(digest, urgent: urgent)
        }
        .padding(.vertical, 4)
    }

    private func stats(_ digest: WorkTodayDigest, urgent: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            WorkTodayStat(value: digest.needs.count + urgent, label: Text("te necesitan"),
                          tint: digest.needs.count + urgent > 0 ? ArgosBrand.attention : Color.primary)
            #if os(macOS)
            WorkTodayStat(value: digest.active.count, label: Text("agentes trabajando"), tint: .primary)
            WorkTodayStat(value: digest.due.count, label: Text("vencen hoy"), tint: .primary)
            #else
            WorkTodayStat(value: digest.active.count, label: Text("trabajando"), tint: .primary)
            #endif
            WorkTodayStat(value: digest.doneToday, label: Text("hechas"), tint: .primary)
        }
    }

    /// «miércoles 16 de diciembre · 11:24», siempre en hora de Colombia.
    static func dateLine(_ now: Date) -> String {
        var day = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
        day.timeZone = WorkCalendar.zone
        let time = now.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: WorkCalendar.zone))
        return "\(now.formatted(day)) · \(time)"
    }

    // MARK: - Te necesita

    @ViewBuilder
    private func needsSection(_ needs: [WorkNeed], urgent: [AttentionItem], now: Date) -> some View {
        let total = needs.count + urgent.count
        if total > 0 {
            let shownAttention = Array(urgent.prefix(Self.visibleNeeds))
            let shownNeeds = Array(needs.prefix(max(0, Self.visibleNeeds - shownAttention.count)))
            Section {
                ForEach(shownAttention) { (item: AttentionItem) in
                    Button { onOpenAttention(item) } label: { WorkAttentionRow(item: item) }
                        .buttonStyle(.plain)
                }
                ForEach(shownNeeds) { (need: WorkNeed) in
                    needRow(need, now: now)
                }
                if total > shownAttention.count + shownNeeds.count {
                    Button(action: onOpenInbox) {
                        Text("\(total - shownAttention.count - shownNeeds.count) más en la Bandeja")
                            .font(.callout)
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                sectionHeader(Text("Te necesita"), action: Text("Abrir bandeja"), perform: onOpenInbox)
            }
        }
    }

    @ViewBuilder
    private func needRow(_ need: WorkNeed, now: Date) -> some View {
        switch need {
        case .blocked(let task):
            NavigationLink(value: task.id) { WorkNeedRow(need: need, now: now) }
        case .reply(let item):
            NavigationLink(value: WorkReplyRoute(id: item.id)) { WorkNeedRow(need: need, now: now) }
        case .proposal(let item):
            NavigationLink(value: WorkProposalRoute(id: item.id)) { WorkNeedRow(need: need, now: now) }
        case .review(let task):
            NavigationLink(value: task.id) { WorkNeedRow(need: need, now: now) }
        }
    }

    // MARK: - En marcha

    @ViewBuilder
    private func activeSection(_ active: [WorkActiveRun], now: Date) -> some View {
        if !active.isEmpty {
            Section {
                ForEach(active) { (item: WorkActiveRun) in
                    NavigationLink(value: item.task.id) { WorkActiveRow(item: item, now: now) }
                }
            } header: {
                if let onOpenOffice {
                    sectionHeader(Text("En marcha"), action: Text("Oficina"), perform: onOpenOffice)
                } else {
                    Text("En marcha")
                }
            }
        }
    }

    // MARK: - Para hoy

    private func dueSection(_ due: [WorkTask]) -> some View {
        Section("Para hoy") {
            if due.isEmpty {
                Text("Nada más vence hoy.").foregroundStyle(.secondary)
            } else {
                ForEach(due, id: \.id) { (task: WorkTask) in
                    NavigationLink(value: task.id) {
                        WorkTaskRow(task: task, showsProject: true) { onToggle(task) }
                    }
                }
            }
        }
    }

    private func sectionHeader(_ title: Text, action: Text, perform: @escaping () -> Void) -> some View {
        HStack {
            title
            Spacer()
            Button(action: perform) {
                HStack(spacing: 2) {
                    action
                    Image(systemName: "chevron.right").imageScale(.small)
                }
            }
            .buttonStyle(.borderless)
            .textCase(nil)
            .font(.callout)
        }
    }

    // MARK: - Resumen

    private var summarySheet: some View {
        NavigationStack {
            ScrollView {
                if let summary = WorkSummaryFold.current(store.summaries) {
                    WorkSummaryCard(summary: summary, startsExpanded: true)
                        .padding()
                }
            }
            .navigationTitle("Resumen del día")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cerrar") { showsSummary = false }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 560, minHeight: 420, idealHeight: 620)
        #endif
    }
}

// MARK: - Filas

/// Una cifra del día: el número grande y qué cuenta.
private struct WorkTodayStat: View {
    let value: Int
    let label: Text
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value, format: .number)
                .font(.title.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
            label
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Fila de «Te necesita» (y de la Bandeja): tipo y canal arriba, título y de dónde viene.
struct WorkNeedRow: View {
    let need: WorkNeed
    let now: Date
    /// La Bandeja dice a la derecha cuánto lleva esperando.
    var showsAge = false
    /// Una respuesta de un chat que se responde sin preguntar: saldrá sola.
    var sendsAlone = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(kicker)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tint)
                    .textCase(.uppercase)
                Text(title).lineLimit(2)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if sendsAlone {
                    Label("Saldrá sola en unos minutos", systemImage: "paperplane.circle")
                        .font(.caption)
                        .foregroundStyle(.tint)
                }
            }
            if showsAge {
                Spacer(minLength: 8)
                Text(need.since, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
    }

    private var symbol: String {
        switch need {
        case .blocked: return "hand.raised.fill"
        case .reply: return "arrowshape.turn.up.left.fill"
        case .proposal: return "tray.and.arrow.down.fill"
        case .review: return "eye"
        }
    }

    private var tint: Color {
        switch need {
        case .blocked: return ArgosBrand.attention
        case .reply, .proposal: return .accentColor
        case .review: return .purple
        }
    }

    private var kicker: String {
        switch need {
        case .blocked: return String(localized: "Bloqueada")
        case .reply(let item):
            let channel = item.task.source.map { WorkTaskStyle.channelName($0.kind) } ?? ""
            if case .failed = item.reply.status { return String(localized: "No se pudo enviar · \(channel)") }
            return String(localized: "Respuesta por aprobar · \(channel)")
        case .proposal(let item):
            let channel = item.proposal.source.map { WorkTaskStyle.channelName($0.kind) } ?? ""
            return channel.isEmpty ? String(localized: "Propuesta") : String(localized: "Propuesta · \(channel)")
        case .review: return String(localized: "Por revisar")
        }
    }

    private var title: String {
        switch need {
        case .blocked(let task), .review(let task): return task.title
        case .reply(let item):
            let draft = item.reply.draft?.text ?? item.task.title
            return "«\(draft)»"
        case .proposal(let item): return item.proposal.title
        }
    }

    private var detail: String? {
        switch need {
        case .blocked(let task):
            let reason = task.blockedReason.map(WorkRunStyle.blockedReason)
            return [task.project?.name, reason].compactMap { $0 }.joined(separator: " · ")
        case .reply(let item):
            let who = item.task.source?.from.map { String(localized: "Para \($0)") }
            return [who, item.task.project?.name].compactMap { $0 }.joined(separator: " · ")
        case .proposal(let item):
            let from = item.proposal.source?.from.map { String(localized: "de \($0)") }
            let ago = item.proposal.createdAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
            return [WorkProposalStyle.projectName(item.proposal), from, ago].compactMap { $0 }.joined(separator: " · ")
        case .review(let task):
            let summary = task.runs.last?.summary?.split(separator: "\n").first.map(String.init)
            return [task.project?.name, summary].compactMap { $0 }.joined(separator: " · ")
        }
    }
}

/// Fila de un aviso de un servidor que pide respuesta.
struct WorkAttentionRow: View {
    let item: AttentionItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.kind.systemImage)
                .foregroundStyle(ArgosBrand.attention)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.kind.label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ArgosBrand.attention)
                    .textCase(.uppercase)
                Text(item.title).lineLimit(2)
                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// Fila de «En marcha»: motor, tarea, dónde y desde cuándo.
struct WorkActiveRow: View {
    let item: WorkActiveRun
    let now: Date

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            WorkEngineBadge(engine: item.run?.engine ?? "claude")
            VStack(alignment: .leading, spacing: 3) {
                Text(item.task.title).lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(status)
                .font(.caption.weight(.medium))
                .foregroundStyle(statusTint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(statusTint.opacity(0.12), in: Capsule())
        }
        .padding(.vertical, 2)
    }

    private var detail: String {
        var parts: [String] = []
        if let project = item.task.project?.name { parts.append(project) }
        if let node = item.run?.node, !node.isEmpty { parts.append(node) }
        if case .working(let since?) = item.phase { parts.append(Self.elapsed(from: since, to: now)) }
        return parts.joined(separator: " · ")
    }

    private var status: String {
        switch item.phase {
        case .working: return String(localized: "trabajando")
        case .queued: return String(localized: "en cola")
        case .scheduled(let at):
            let time = at.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: WorkCalendar.zone))
            return String(localized: "empieza \(time)")
        }
    }

    private var statusTint: Color {
        switch item.phase {
        case .working: return .green
        case .queued, .scheduled: return .secondary
        }
    }

    /// «18 min», «1 h 05 min».
    static func elapsed(from start: Date, to now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(start) / 60))
        if minutes < 60 { return String(localized: "\(minutes) min") }
        let hours = minutes / 60
        let rest = minutes % 60
        return String(localized: "\(hours) h \(rest) min")
    }
}

/// La inicial del motor en un círculo («C» para Claude).
struct WorkEngineBadge: View {
    let engine: String

    var body: some View {
        Text(initials)
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(tint, in: Circle())
            .accessibilityLabel(Text(name))
    }

    private var agent: CodingAgent? { CodingAgent(rawValue: engine) }

    private var name: String { agent?.displayName ?? engine }

    private var initials: String {
        switch agent {
        case .claude?: return "C"
        case .codex?: return "Cx"
        case .grok?: return "G"
        case nil: return String(engine.prefix(2)).capitalized
        }
    }

    private var tint: Color {
        switch agent {
        case .claude?: return Color(red: 0.80, green: 0.42, blue: 0.27)
        case .codex?: return Color(red: 0.13, green: 0.13, blue: 0.15)
        case .grok?: return Color(red: 0.30, green: 0.30, blue: 0.34)
        case nil: return .gray
        }
    }
}
