//
//  AttentionRouteTests.swift
//  ArgosTests
//
//  La bandeja de iPhone/iPad abre cada elemento con la ruta de las notificaciones.
//

import Foundation
import Testing
@testable import Argos

@Suite("Bandeja: destino → ruta de aviso")
struct AttentionRouteTests {
    let server = UUID()

    @Test("Terminal con ventana y modo de proyecto conservan sesión y pestaña")
    func terminalAndProject() {
        let handle = SessionHandle(serverID: server, sessionID: "web")
        let terminal = AttentionDestination.terminal(handle, window: 2).notificationRoute()
        #expect(terminal == NotificationRoute(serverID: server, session: "web", window: 2, tab: .terminal))
        let changes = AttentionDestination.project(handle, mode: .changes).notificationRoute()
        #expect(changes == NotificationRoute(serverID: server, session: "web", tab: .changes))
    }

    @Test("Agente persistente: abre su proyecto si la carpeta coincide; si no, la carpeta del agente")
    func persistentAgent() {
        let projects = [Project(name: "App", path: "/srv/repos/app/")]
        let agentID = UUID().uuidString
        let destination = AttentionDestination.persistentAgent(serverID: server, agentID: agentID)
        let matched = destination.notificationRoute(agentFolder: "/srv/repos/app", projects: projects)
        #expect(matched.projectPath == "/srv/repos/app/" && matched.agentID == agentID && matched.tab == .agent)
        let loose = destination.notificationRoute(agentFolder: "/srv/otro", projects: projects)
        #expect(loose.projectPath == "/srv/otro")
        let unknown = destination.notificationRoute()
        #expect(unknown.projectPath == nil && unknown.serverID == server)
    }

    @Test("Lo que iOS no abre por sí mismo lleva al servidor")
    func fallsBackToServer() {
        #expect(AttentionDestination.server(server).notificationRoute() == NotificationRoute(serverID: server))
        #expect(AttentionDestination.sync(serverID: server, projectID: UUID()).notificationRoute() == NotificationRoute(serverID: server))
    }
}
