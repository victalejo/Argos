//
//  WidgetPublisher.swift
//  ArgosiOS
//
//  Deja el estado de los agentes donde lo leen los widgets (grupo de apps), los repinta y,
//  si el usuario lo activó, mantiene la Live Activity de la pantalla de bloqueo. Se llama
//  tras cada sondeo del estado de Claude (con la app delante); en segundo plano iOS mata el
//  SSH, así que widgets y actividad se marcan «sin actualizar» pasado un rato.
//

import ActivityKit
import Foundation
import WidgetKit

@MainActor
final class WidgetPublisher {
    static let shared = WidgetPublisher()

    /// Ajuste (Ajustes → Avisos): Live Activity en la pantalla de bloqueo. Desactivado por defecto.
    static let liveActivityKey = "widgets.liveActivity"
    /// Un estado sin actualizar deja de mostrarse tras este tiempo.
    static let activityStaleAfter: TimeInterval = 10 * 60

    private let defaults = UserDefaults.standard
    private var recentCI: [WidgetSnapshot.Entry] = []
    private var lastWritten: WidgetSnapshot?

    var hidesNames: Bool {
        defaults.bool(forKey: AppLockPolicy.enabledKey) && !defaults.bool(forKey: AppLockPolicy.exposesProjectsWhenLockedKey)
    }

    /// Estado de Claude de los servidores conectados → widgets y Live Activity.
    func publish(_ servers: [(server: Server, viewModel: SessionsViewModel)], now: Date = Date()) {
        let inputs = servers.map {
            WidgetSnapshotBuilder.ServerInput(name: $0.server.name, projects: $0.viewModel.projects, claude: $0.viewModel.claudeActivity)
        }
        let snapshot = WidgetSnapshotBuilder.make(servers: inputs, previousCI: recentCI, hidesNames: hidesNames, now: now)
        recentCI = snapshot.ci
        write(snapshot)
    }

    /// Resultados de CI vigilados (se enseñan en el widget).
    func noteCI(_ results: [CIResult], server: Server) {
        guard !results.isEmpty else { return }
        let fresh = results.map { WidgetSnapshotBuilder.ciEntry($0, serverName: server.name) }
        recentCI = Array((fresh + recentCI).prefix(WidgetSnapshot.maxCIEntries))
        if var last = lastWritten {
            last.entries = last.entries.filter { $0.kind != .ciFailed && $0.kind != .ciPassed }
                + recentCI.map { hidesNames ? WidgetSnapshot.Entry(kind: $0.kind, project: "", server: "") : $0 }
            last.updatedAt = Date()
            write(last)
        }
    }

    /// Borra lo que enseñan los widgets (al bloquear con nombres ocultos o desactivar).
    func clear() {
        write(WidgetSnapshot(updatedAt: Date(), hidesNames: hidesNames, entries: []))
    }

    private func write(_ snapshot: WidgetSnapshot) {
        guard snapshot != lastWritten else { return }
        lastWritten = snapshot
        // Sin grupo de apps (perfil sin él) no hay widget que alimentar, pero la actividad vive.
        if WidgetSnapshotStore.shared()?.write(snapshot) == true {
            WidgetCenter.shared.reloadAllTimelines()
        }
        Task { await updateLiveActivity(AgentActivityState(snapshot: snapshot)) }
    }

    // MARK: - Live Activity

    private func updateLiveActivity(_ state: AgentActivityState?) async {
        let enabled = defaults.bool(forKey: Self.liveActivityKey) && ActivityAuthorizationInfo().areActivitiesEnabled
        let current = Activity<AgentActivityAttributes>.activities.first
        guard enabled, let state else {
            for activity in Activity<AgentActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            return
        }
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.activityStaleAfter))
        if let current {
            await current.update(content)
        } else {
            do {
                _ = try Activity.request(attributes: AgentActivityAttributes(), content: content)
            } catch {
                Log.ssh.notice("Live Activity: no se pudo iniciar: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Al apagar el ajuste.
    func endLiveActivity() async { await updateLiveActivity(nil) }
}
