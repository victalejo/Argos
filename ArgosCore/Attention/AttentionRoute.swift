//
//  AttentionRoute.swift
//  ArgosCore
//
//  Destino de la bandeja → ruta de aviso (`NotificationRoute`), para abrir un elemento por
//  el mismo camino que una notificación tocada (iPhone/iPad). Lógica pura.
//

import Foundation

extension AttentionDestination {

    /// `agentFolder`: carpeta del agente persistente (si se conoce), para abrirlo en el
    /// proyecto de esa carpeta (con la ruta tal como la guarda el proyecto).
    func notificationRoute(agentFolder: String? = nil, projects: [Project] = []) -> NotificationRoute {
        switch self {
        case .terminal(let handle, let window):
            return NotificationRoute(serverID: handle.serverID, session: handle.sessionID, window: window, tab: .terminal)
        case .project(let handle, let mode):
            return NotificationRoute(serverID: handle.serverID, session: handle.sessionID, tab: Self.tab(for: mode))
        case .persistentAgent(let serverID, let agentID):
            let project = agentFolder.flatMap { (folder: String) -> Project? in
                projects.first { (project: Project) in AgentFolderMatch.same(project.path, folder) }
            }
            return NotificationRoute(serverID: serverID, projectPath: project?.path ?? agentFolder, agentID: agentID)
        case .agent(let handle, _):
            return NotificationRoute(serverID: handle.serverID, session: handle.sessionID, tab: .agent)
        case .taskReview(let serverID, _, let session):
            return NotificationRoute(serverID: serverID, session: session)
        case .server(let id), .sync(let id, _), .vaultApproval(let id, _):
            return NotificationRoute(serverID: id)
        }
    }

    private static func tab(for mode: DetailMode) -> NotificationRoute.Tab {
        switch mode {
        case .terminal: return .terminal
        case .files: return .files
        case .changes: return .changes
        case .agent: return .agent
        }
    }
}
