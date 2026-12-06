//
//  AgentLiveActivityWidget.swift
//  ArgosWidgets
//
//  Live Activity de los agentes: en la pantalla de bloqueo y en la Dynamic Island mientras
//  algún agente trabaja o te necesita. La arranca y actualiza la app (solo si el usuario la
//  activó en Ajustes → Avisos).
//

import ActivityKit
import SwiftUI
import WidgetKit

struct AgentLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            LockScreenView(state: context.state, isStale: context.isStale)
                .padding()
                .activityBackgroundTint(.black.opacity(0.35))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(String(context.state.needsYou), systemImage: "hand.raised.fill").foregroundStyle(.orange)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Label(String(context.state.running), systemImage: "terminal").foregroundStyle(.blue)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(verbatim: context.state.headline ?? String(localized: "Argos")).lineLimit(1)
                }
            } compactLeading: {
                Image(systemName: context.state.needsYou > 0 ? "hand.raised.fill" : "terminal")
                    .foregroundStyle(context.state.needsYou > 0 ? .orange : .blue)
            } compactTrailing: {
                Text(verbatim: String(context.state.needsYou > 0 ? context.state.needsYou : context.state.running))
                    .font(.caption.monospacedDigit())
            } minimal: {
                Image(systemName: context.state.needsYou > 0 ? "hand.raised.fill" : "terminal")
            }
        }
    }
}

private struct LockScreenView: View {
    let state: AgentActivityState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Argos").font(.headline)
                Spacer()
                if isStale { Label("Sin actualizar", systemImage: "clock.badge.exclamationmark").font(.caption2) }
            }
            if state.needsYou > 0 {
                Label(needsText, systemImage: "hand.raised.fill").foregroundStyle(.orange)
            }
            if state.running > 0 {
                Label(runningText, systemImage: "terminal").foregroundStyle(.blue)
            }
            if state.ciFailed > 0 {
                Label(ciText, systemImage: "xmark.octagon").foregroundStyle(.red)
            }
            if let headline = state.headline {
                Text(verbatim: headline).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .font(.callout)
    }

    private var needsText: String {
        state.needsYou == 1 ? String(localized: "1 agente te necesita") : String(localized: "\(String(state.needsYou)) agentes te necesitan")
    }
    private var runningText: String {
        state.running == 1 ? String(localized: "1 agente en curso") : String(localized: "\(String(state.running)) agentes en curso")
    }
    private var ciText: String {
        state.ciFailed == 1 ? String(localized: "1 CI fallido") : String(localized: "\(String(state.ciFailed)) CI fallidos")
    }
}
