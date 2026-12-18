//
//  AttentionCenter.swift
//  ArgosiOS
//
//  La bandeja «Te necesita» en iPhone/iPad: la misma lista que el Mac (`AttentionList`)
//  con lo que esta app ya lee con la app delante: el estado de Claude en tmux del sondeo de
//  `ServerHub`, los CI vigilados y los presupuestos que lee la lista de proyectos, y los
//  agentes persistentes de cada servidor conectado (`PersistentAgentWatch`, el mismo sondeo
//  de fondo que el Mac). Puertos, envíos, revisor y bóveda tienen su propio aviso en iOS y
//  no entran aquí. También pone el número del icono de la app (solo lo que pide respuesta).
//

import Foundation
import Observation
import UserNotifications

@MainActor
@Observable
final class AttentionCenter {
    /// Ajuste (Ajustes → Avisos): número en el icono de la app. Activado por defecto.
    static let showsBadgeKey = "attention.showsAppBadge"

    private(set) var inbox = AttentionInbox()
    let watch = PersistentAgentWatch()
    @ObservationIgnored private var lastBadge: Int?

    static var showsBadge: Bool {
        UserDefaults.standard.object(forKey: showsBadgeKey) as? Bool ?? true
    }

    // MARK: - Lista

    /// Lo que espera al usuario en los servidores conectados, por urgencia.
    func items(
        servers: [(server: Server, viewModel: SessionsViewModel)],
        attachedAgents: Set<String> = []
    ) -> [AttentionItem] {
        let loaded = servers.filter { if case .loaded = $0.viewModel.state { return true } else { return false } }
        return AttentionList.build(
            inbox: inbox,
            servers: loaded.map { .init(serverID: $0.server.id, claude: $0.viewModel.claudeActivity, projects: $0.viewModel.projects) },
            persistentAgents: watch.tracker.notices(agents: watch.agents, excluding: attachedAgents),
            budgets: loaded.flatMap { entry in entry.viewModel.budgetBlocks.map { .init(serverID: entry.server.id, block: $0) } }
        )
    }

    // MARK: - Lo que recuerda

    /// Una vuelta del sondeo de Claude de un servidor.
    func absorb(serverID: Server.ID, transitions: [ClaudeTransition], snapshot: ClaudeActivitySnapshot) {
        inbox.absorb(serverID: serverID, transitions: transitions, snapshot: snapshot, ciResults: [])
    }

    /// Resultados de CI vigilados de un servidor.
    func absorbCI(_ results: [CIResult], serverID: Server.ID, snapshot: ClaudeActivitySnapshot) {
        guard !results.isEmpty else { return }
        inbox.absorb(serverID: serverID, transitions: [], snapshot: snapshot, ciResults: results)
    }

    /// Se abrió esa sesión: sus «terminó» quedan vistos.
    func markSeen(serverID: Server.ID, session: String) {
        inbox.markSeen(serverID: serverID, session: session)
    }

    /// Elegido en la bandeja: lo informativo deja de estar pendiente.
    func resolve(_ item: AttentionItem) {
        inbox.resolve(id: item.id)
        if case .persistentAgent(let serverID, let agentID) = item.destination {
            watch.markSeen(serverID: serverID, agentID: agentID)
        }
    }

    func forget(serverID: Server.ID) {
        inbox.forget(serverID: serverID)
        watch.forget(serverID: serverID)
    }

    // MARK: - Abrir

    /// Ruta (la misma de las notificaciones) que abre el elemento en su sitio.
    func route(for item: AttentionItem, servers: [(server: Server, viewModel: SessionsViewModel)]) -> NotificationRoute {
        var folder: String?
        if case .persistentAgent(let serverID, let agentID) = item.destination {
            folder = watch.overview(serverID: serverID, agentID: agentID)?.meta.workingDirectory
        }
        let projects = servers.first { $0.server.id == item.serverID }?.viewModel.projects ?? []
        return item.destination.notificationRoute(agentFolder: folder, projects: projects)
    }

    // MARK: - Número del icono

    func updateBadge(_ items: [AttentionItem]) {
        let count = Self.showsBadge ? AttentionList.responseCount(items) : 0
        guard count != lastBadge else { return }
        lastBadge = count
        Task {
            do { try await UNUserNotificationCenter.current().setBadgeCount(count) } catch {
                Log.store.notice("No se pudo poner el número del icono: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
