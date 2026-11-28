//
//  ClaudeAskPlace.swift
//  ArgosCore
//
//  Dónde preguntó Claude (lógica pura): el nombre que se enseña (el proyecto, si se
//  reconoce) y a dónde lleva «Ver contexto»: el agente persistente, la ventana tmux o el
//  proyecto de la carpeta. Si no se reconoce nada, el servidor.
//

import Foundation

struct ClaudeAskPlace: Equatable, Sendable {
    let title: String
    let destination: AttentionDestination
    /// La misma idea para iPhone/iPad (que navega con `NotificationRoute`).
    let route: NotificationRoute

    static func resolve(_ ask: ClaudeAsk, serverID: Server.ID, projects: [Project]) -> ClaudeAskPlace {
        resolve(ask.origin, serverID: serverID, projects: projects)
    }

    static func resolve(_ ask: ClaudeOrigin, serverID: Server.ID, projects: [Project]) -> ClaudeAskPlace {
        let project = project(for: ask, in: projects)
        if let agentID = ask.agentID {
            return ClaudeAskPlace(
                title: project?.name ?? folderName(ask.directory) ?? String(localized: "Agente en el servidor"),
                destination: .persistentAgent(serverID: serverID, agentID: agentID),
                route: NotificationRoute(serverID: serverID, projectPath: project?.path ?? ask.directory, agentID: agentID)
            )
        }
        if let session = ask.session {
            let owner = projects.first { $0.sessionName == session } ?? project
            let name = owner?.name ?? session
            return ClaudeAskPlace(
                title: ask.window.map { String(localized: "\(name) · ventana \($0)") } ?? name,
                destination: .terminal(SessionHandle(serverID: serverID, sessionID: session), window: ask.window),
                route: NotificationRoute(serverID: serverID, session: session, window: ask.window)
            )
        }
        if let project {
            return ClaudeAskPlace(
                title: project.name,
                destination: .project(SessionHandle(serverID: serverID, sessionID: project.sessionName), mode: .terminal),
                route: NotificationRoute(serverID: serverID, projectPath: project.path, tab: .terminal)
            )
        }
        return ClaudeAskPlace(
            title: folderName(ask.directory) ?? "Claude",
            destination: .server(serverID),
            route: NotificationRoute(serverID: serverID)
        )
    }

    /// El proyecto cuya carpeta contiene la de la pregunta (el más concreto).
    static func project(for ask: ClaudeOrigin, in projects: [Project]) -> Project? {
        guard let directory = ask.directory.map(AgentFolderMatch.normalized) else { return nil }
        return projects
            .filter { project in
                let root = AgentFolderMatch.normalized(project.path)
                return directory == root || directory.hasPrefix(root == "/" ? root : root + "/")
            }
            .max { $0.path.count < $1.path.count }
    }

    private static func folderName(_ path: String?) -> String? {
        guard let last = path.map({ AgentFolderMatch.normalized($0) })?.split(separator: "/").last else { return nil }
        return String(last)
    }
}
