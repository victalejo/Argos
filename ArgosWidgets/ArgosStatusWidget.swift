//
//  ArgosStatusWidget.swift
//  ArgosWidgets
//
//  Widget «Agentes»: pequeño y mediano en la pantalla de inicio; circular, rectangular y en
//  línea en la de bloqueo.
//

import SwiftUI
import WidgetKit

struct StatusEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: Date(), snapshot: Self.sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(StatusEntry(date: Date(), snapshot: context.isPreview ? Self.sample : Self.current()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        let now = Date()
        // Si la app no actualiza, el widget se repinta solo para marcarse «sin actualizar».
        let next = now.addingTimeInterval(WidgetSnapshot.staleAfter)
        completion(Timeline(entries: [StatusEntry(date: now, snapshot: Self.current())], policy: .after(next)))
    }

    static func current() -> WidgetSnapshot {
        WidgetSnapshotStore.shared()?.read() ?? .empty
    }

    static let sample = WidgetSnapshot(updatedAt: Date(), hidesNames: false, entries: [
        .init(kind: .needsYou, project: "api", server: "dev"),
        .init(kind: .running, project: "web", server: "dev"),
        .init(kind: .ciFailed, project: "app", server: "dev"),
    ])
}

struct ArgosStatusWidget: Widget {
    let kind = "ArgosStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StatusProvider()) { entry in
            StatusWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Agentes")
        .description("Qué agentes trabajan, qué te necesita y cómo va el CI.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct StatusWidgetView: View {
    let entry: StatusEntry
    @Environment(\.widgetFamily) private var family

    private var snapshot: WidgetSnapshot { entry.snapshot }
    private var stale: Bool { snapshot.isStale(now: entry.date) }

    var body: some View {
        switch family {
        case .accessoryCircular: circular
        case .accessoryRectangular: rectangular
        case .accessoryInline: inline
        case .systemMedium: medium
        default: small
        }
    }

    // MARK: Pantalla de bloqueo

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: snapshot.needsYou.isEmpty ? "terminal" : "hand.raised.fill")
                Text(verbatim: String(snapshot.needsYou.isEmpty ? snapshot.running.count : snapshot.needsYou.count))
                    .font(.headline.monospacedDigit())
            }
        }
        .accessibilityLabel(summary)
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Argos").font(.caption.weight(.semibold))
            Text(verbatim: summary).font(.caption)
            if let first = snapshot.needsYou.first ?? snapshot.running.first, !first.project.isEmpty {
                Text(verbatim: first.project).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var inline: some View {
        Text(verbatim: summary)
    }

    // MARK: Pantalla de inicio

    private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            counter("hand.raised.fill", snapshot.needsYou.count, "te necesitan", .orange)
            counter("terminal", snapshot.running.count, "en curso", .blue)
            counter(snapshot.entries(.ciFailed).isEmpty ? "checkmark.circle" : "xmark.octagon",
                    snapshot.entries(.ciFailed).count, "CI fallido", snapshot.entries(.ciFailed).isEmpty ? .green : .red)
            Spacer(minLength: 0)
            if stale { staleLabel }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var medium: some View {
        HStack(alignment: .top, spacing: 14) {
            small.frame(maxWidth: 120)
            VStack(alignment: .leading, spacing: 4) {
                if snapshot.entries.isEmpty {
                    Text("Todo tranquilo").font(.callout).foregroundStyle(.secondary)
                } else if snapshot.hidesNames {
                    Text("Nombres ocultos por el bloqueo de Argos").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(snapshot.entries.prefix(4)) { (entry: WidgetSnapshot.Entry) in
                        HStack(spacing: 6) {
                            Image(systemName: Self.symbol(entry.kind)).foregroundStyle(Self.color(entry.kind))
                            Text(verbatim: entry.project).font(.caption).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
                if stale { staleLabel }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func counter(_ symbol: String, _ count: Int, _ label: LocalizedStringKey, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 18)
            Text(verbatim: String(count)).font(.headline.monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var staleLabel: some View {
        Label("Sin actualizar", systemImage: "clock.badge.exclamationmark").font(.caption2).foregroundStyle(.secondary)
    }

    /// «2 te necesitan · 1 en curso».
    private var summary: String {
        let needs = snapshot.needsYou.count, running = snapshot.running.count
        if needs == 0 && running == 0 { return String(localized: "Argos: todo tranquilo") }
        var parts: [String] = []
        if needs > 0 { parts.append(String(localized: "\(String(needs)) te necesitan")) }
        if running > 0 { parts.append(String(localized: "\(String(running)) en curso")) }
        return parts.joined(separator: " · ")
    }

    static func symbol(_ kind: WidgetSnapshot.Entry.Kind) -> String {
        switch kind {
        case .needsYou: return "hand.raised.fill"
        case .running: return "terminal"
        case .ciFailed: return "xmark.octagon"
        case .ciPassed: return "checkmark.circle"
        }
    }

    static func color(_ kind: WidgetSnapshot.Entry.Kind) -> Color {
        switch kind {
        case .needsYou: return .orange
        case .running: return .blue
        case .ciFailed: return .red
        case .ciPassed: return .green
        }
    }
}
