//
//  ProjectRequestAlert.swift
//  Argos
//
//  Aviso «Claude quiere crear el proyecto X» de CUALQUIER servidor conectado. Las
//  solicitudes las lee el sondeador agrupado; aquí solo se muestran y se responden.
//

import SwiftUI

private struct PendingProjectRequest {
    let server: Server
    let viewModel: SessionsViewModel
    let request: ProjectCreationRequest
}

private struct ProjectRequestAlert: ViewModifier {
    let model: ArgosAppModel
    @State private var errorMessage: String?

    private var pending: PendingProjectRequest? {
        for server in model.store.servers {
            if let viewModel = model.vms[server.id], let request = viewModel.currentProjectRequest {
                return PendingProjectRequest(server: server, viewModel: viewModel, request: request)
            }
        }
        return nil
    }

    func body(content: Content) -> some View {
        let current = pending
        content
            .alert(
                current.map { ProjectCreationRequestRules.title(for: $0.request) } ?? "",
                isPresented: Binding(get: { current != nil }, set: { _ in }),
                presenting: current
            ) { item in
                Button("Crear") {
                    Task { errorMessage = await item.viewModel.acceptProjectRequest(item.request) }
                }
                .keyboardShortcut(.defaultAction)
                Button("Ahora no", role: .cancel) { Task { await item.viewModel.declineProjectRequest(item.request) } }
            } message: { item in
                Text(verbatim: ProjectCreationRequestRules.message(for: item.request, serverName: item.server.name))
            }
            .alert("No se pudo crear el proyecto", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("Aceptar", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }
}

extension View {
    /// Muestra las solicitudes de Claude para crear proyectos de todos los servidores.
    func projectRequestAlerts(_ model: ArgosAppModel) -> some View {
        modifier(ProjectRequestAlert(model: model))
    }
}
