//
//  SessionsViewModel+ProjectRequests.swift
//  ArgosCore
//
//  Solicitudes de Claude para crear proyectos: se leen en el sondeo y se aplican SOLO si el
//  usuario acepta (crear la carpeta en el servidor y guardar el proyecto).
//

import Foundation

extension SessionsViewModel {

    /// La solicitud más antigua sin responder.
    var currentProjectRequest: ProjectCreationRequest? {
        projectRequests.first { !handledProjectRequests.contains($0.id) }
    }

    func absorbProjectRequests(_ requests: [ProjectCreationRequest]) {
        // Lo respondido que ya no está en el servidor deja de importar.
        handledProjectRequests.formIntersection(requests.map(\.id))
        if requests != projectRequests { projectRequests = requests }
    }

    /// Crea la carpeta, añade el proyecto y retira la solicitud. Si algo falla, la solicitud
    /// queda pendiente (se puede reintentar) y se devuelve el motivo.
    func acceptProjectRequest(_ request: ProjectCreationRequest) async -> String? {
        let project = Project(name: request.name, group: request.group, path: request.path)
        do {
            // Valida nombre, grupo, ruta y duplicados ANTES de tocar el servidor.
            let validated = try ProjectListing.validate(project, among: projects, looseSessions: projectListing.looseSessions)
            let output = try await service.runAgentScript(
                ArgosToolFiles.prepareFolderCommand(path: validated.path, initGit: request.initGit)
            )
            guard output.contains(ArgosToolFiles.folderReadyMarker) else {
                return String(localized: "No se pudo crear la carpeta \(validated.path) en el servidor.")
            }
            try await saveProject(validated)
        } catch {
            Log.store.error("Solicitud de proyecto: \(error.userMessage, privacy: .public)")
            return error.userMessage
        }
        await finishProjectRequest(request)
        return nil
    }

    /// «Ahora no»: retira la solicitud sin crear nada.
    func declineProjectRequest(_ request: ProjectCreationRequest) async {
        await finishProjectRequest(request)
    }

    private func finishProjectRequest(_ request: ProjectCreationRequest) async {
        handledProjectRequests.insert(request.id)
        projectRequests.removeAll { $0.id == request.id }
        guard let command = ArgosToolFiles.dismissCommand(id: request.id) else { return }
        do {
            _ = try await service.runAgentScript(command)
        } catch {
            Log.ssh.notice("No se pudo retirar la solicitud de proyecto: \(error.userMessage, privacy: .public)")
        }
    }
}
