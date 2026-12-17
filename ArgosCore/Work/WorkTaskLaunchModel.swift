//
//  WorkTaskLaunchModel.swift
//  ArgosCore
//
//  «Lanzar con agente» (Mac e iPhone/iPad): encola en el servidor del proyecto el encargo que
//  hace la tarea, con la conexión del propio dispositivo (es el usuario quien lanza: no hace
//  falta firma), y lo registra en el log de trabajo. El proyecto se vuelve a leer del
//  servidor justo antes, para lanzar en su carpeta de ahora.
//

import Foundation
import Observation

/// Lo que hace falta para lanzar una tarea: su servidor (por el nodo del proyecto) y su conexión.
struct WorkTaskLaunchTarget: Identifiable {
    let task: WorkTask
    let serverID: UUID
    let node: String
    let service: any SSHServicing
    var id: ULID { task.id }
}

@MainActor
@Observable
final class WorkTaskLaunchModel {

    let target: WorkTaskLaunchTarget
    var options = WorkTaskLaunch.Options()
    private(set) var launching = false
    private(set) var error: String?
    @ObservationIgnored private let store: WorkLogStore

    init(target: WorkTaskLaunchTarget, store: WorkLogStore) {
        self.target = target
        self.store = store
    }

    var task: WorkTask { target.task }

    /// Encola el encargo y lo anota. `true` si quedó en la cola del servidor.
    func launch() async -> Bool {
        guard !launching else { return false }
        launching = true
        error = nil
        defer { launching = false }
        guard let projectID = task.project?.id else {
            error = String(localized: "La tarea no tiene proyecto: elige uno antes de lanzarla.")
            return false
        }
        do {
            let projects = try await target.service.loadProjects()
            guard let project = projects.first(where: { $0.id == projectID }) else {
                error = String(localized: "Ese proyecto ya no está en \(target.node).")
                return false
            }
            var options = options
            options.permissionMode = AgentPermissionPreferences.effectiveMode(serverID: target.serverID, workingDirectory: project.path)
            let run = ULID()
            let request = try WorkTaskLaunch.request(for: task, project: project, run: run, options: options)
            try await target.service.enqueueTask(request, projectPath: project.path)
            store.launched(task, run: run, node: target.node, request: request)
            await installRunReporter()
            return true
        } catch {
            self.error = error.userMessage
            Log.store.error("No se pudo lanzar la tarea: \(error.userMessage, privacy: .public)")
            return false
        }
    }

    /// El servidor del proyecto cuenta en el log cómo acabó el encargo (`argos-work runs`):
    /// se instala o actualiza ahí aunque los eventos se entreguen por otro servidor. Si falla,
    /// el encargo sigue en marcha y se instalará con la próxima entrega a ese servidor.
    private func installRunReporter() async {
        guard let transport = target.service as? any WorkTransport else { return }
        do {
            _ = try await transport.runWorkCommand(WorkScript.installCommand)
        } catch {
            Log.store.error("No se pudo instalar argos-work en el servidor del proyecto: \(error.userMessage, privacy: .public)")
        }
    }
}
