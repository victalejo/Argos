//
//  SessionsViewModel+ArgosRequests.swift
//  ArgosCore
//
//  Peticiones de Claude a Argos: se leen en el sondeo y se aplican SOLO si el usuario acepta.
//

import Foundation

/// Qué hay que hacer en la interfaz tras aceptar.
enum ArgosRequestOutcome: Equatable, Sendable {
    case done
    /// Llevar al usuario a este proyecto (la navegación es de cada plataforma).
    case open(Project)
    case failed(String)
}

extension SessionsViewModel {

    /// La petición más antigua sin responder.
    var currentArgosRequest: ArgosRequest? {
        argosRequests.first { !handledArgosRequests.contains($0.id) }
    }

    func absorbArgosRequests(_ requests: [ArgosRequest]) {
        // Lo respondido que ya no está en el servidor deja de importar.
        handledArgosRequests.formIntersection(requests.map(\.id))
        if requests != argosRequests { argosRequests = requests }
    }

    /// Proyecto al que se refiere la petición (si lo hay y existe).
    func project(for request: ArgosRequest) -> Project? {
        ArgosRequestRules.project(of: request, in: projects)
    }

    /// Hace lo pedido y retira la petición. Si algo falla, queda pendiente (se puede
    /// reintentar) y se devuelve el motivo.
    func accept(_ request: ArgosRequest, serverID: Server.ID) async -> ArgosRequestOutcome {
        let outcome: ArgosRequestOutcome
        do {
            outcome = try await perform(request, serverID: serverID)
        } catch {
            Log.store.error("Petición de Claude: \(error.userMessage, privacy: .public)")
            return .failed(error.userMessage)
        }
        if case .failed = outcome { return outcome }
        await finish(request)
        return outcome
    }

    /// «Ahora no»: la retira sin hacer nada.
    func decline(_ request: ArgosRequest) async {
        await finish(request)
    }

    private func perform(_ request: ArgosRequest, serverID: Server.ID) async throws -> ArgosRequestOutcome {
        switch request.action {
        case .createProject(let name, let group, let path, let initGit):
            let project = Project(name: name, group: group, path: path)
            // Valida nombre, grupo, ruta y duplicados ANTES de tocar el servidor.
            let validated = try ProjectListing.validate(project, among: projects, looseSessions: projectListing.looseSessions)
            let output = try await service.runAgentScript(
                ArgosToolFiles.prepareFolderCommand(path: validated.path, initGit: initGit)
            )
            guard output.contains(ArgosToolFiles.folderReadyMarker) else {
                return .failed(String(localized: "No se pudo crear la carpeta \(validated.path) en el servidor."))
            }
            try await saveProject(validated)
            return .done
        case .enqueueTask(_, let prompt, let commit):
            guard let project = project(for: request) else { return .failed(Self.missingProjectMessage) }
            var task = ClaudeTaskRequest(prompt: prompt, session: project.sessionName, window: 0, cleanContext: false, commit: commit)
            task.source = "claude"
            task.target = ClaudeTaskRequest.agentTarget(projectPath: project.path, taskID: task.taskID)
            task.permissionMode = AgentPermissionPreferences.effectiveMode(serverID: serverID, workingDirectory: project.path)
            try await service.enqueueTask(task, projectPath: project.path)
            return .done
        case .addMemory(_, let kind, let text):
            guard let project = project(for: request) else { return .failed(Self.missingProjectMessage) }
            if let failure = await ProjectMemoryModel(service: service, project: project).addNote(kind: kind, text: text) {
                return .failed(failure)
            }
            return .done
        case .openProject:
            guard let project = project(for: request) else { return .failed(Self.missingProjectMessage) }
            return .open(project)
        }
    }

    private static var missingProjectMessage: String { String(localized: "Ese proyecto ya no está en Argos.") }

    private func finish(_ request: ArgosRequest) async {
        handledArgosRequests.insert(request.id)
        argosRequests.removeAll { $0.id == request.id }
        guard let command = ArgosToolFiles.dismissCommand(kind: request.kind, id: request.fileID) else { return }
        do {
            _ = try await service.runAgentScript(command)
        } catch {
            Log.ssh.notice("No se pudo retirar la petición de Claude: \(error.userMessage, privacy: .public)")
        }
    }
}
