//
//  ProjectRequestAlert.swift
//  Argos
//
//  Aviso de las peticiones de Claude a Argos («quiere crear el proyecto X», «dejar un
//  encargo», «anotar en la memoria», «que veas el proyecto») de CUALQUIER servidor
//  conectado. Las lee el sondeador agrupado; aquí solo se muestran y se responden.
//

import SwiftUI

private struct PendingArgosRequest {
    let server: Server
    let viewModel: SessionsViewModel
    let request: ArgosRequest
    let project: Project?
}

private struct ArgosRequestAlert: ViewModifier {
    let model: ArgosAppModel
    @State private var errorMessage: String?

    private var pending: PendingArgosRequest? {
        for server in model.store.servers {
            if let viewModel = model.vms[server.id], let request = viewModel.currentArgosRequest {
                return PendingArgosRequest(server: server, viewModel: viewModel, request: request, project: viewModel.project(for: request))
            }
        }
        return nil
    }

    func body(content: Content) -> some View {
        let current = pending
        content
            .alert(
                current.map { ArgosRequestRules.title(for: $0.request, project: $0.project) } ?? "",
                isPresented: Binding(get: { current != nil }, set: { _ in }),
                presenting: current
            ) { item in
                if ArgosRequestRules.isActionable(item.request, project: item.project) {
                    Button(acceptTitle(item.request)) { Task { await accept(item) } }
                        .keyboardShortcut(.defaultAction)
                    Button("Ahora no", role: .cancel) { Task { await item.viewModel.decline(item.request) } }
                } else {
                    Button("Descartar", role: .cancel) { Task { await item.viewModel.decline(item.request) } }
                }
            } message: { item in
                Text(verbatim: ArgosRequestRules.message(for: item.request, project: item.project, serverName: item.server.name))
            }
            .alert("No se pudo completar lo que pedía Claude", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("Aceptar", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    private func acceptTitle(_ request: ArgosRequest) -> LocalizedStringKey {
        switch request.action {
        case .createProject: return "Crear"
        case .enqueueTask: return "Añadir a la cola"
        case .addMemory: return "Guardar nota"
        case .openProject: return "Abrir"
        }
    }

    private func accept(_ item: PendingArgosRequest) async {
        switch await item.viewModel.accept(item.request, serverID: item.server.id) {
        case .done:
            break
        case .open(let project):
            model.open(NotificationRoute(serverID: item.server.id, session: project.sessionName, projectPath: project.path))
        case .failed(let message):
            errorMessage = message
        }
    }
}

extension View {
    /// Muestra las peticiones de Claude a Argos de todos los servidores.
    func projectRequestAlerts(_ model: ArgosAppModel) -> some View {
        modifier(ArgosRequestAlert(model: model))
    }
}
