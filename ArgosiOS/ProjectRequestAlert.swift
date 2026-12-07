//
//  ProjectRequestAlert.swift
//  ArgosiOS
//
//  Aviso de las peticiones de Claude a Argos en la lista de proyectos del servidor. La
//  petición la lee el sondeo; solo se hace algo si el usuario acepta.
//

import SwiftUI

struct ProjectRequestAlert: ViewModifier {
    let server: Server
    let viewModel: SessionsViewModel
    let onOpen: (Project) -> Void
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        let current = viewModel.currentArgosRequest
        let project = current.flatMap { viewModel.project(for: $0) }
        content
            .alert(
                current.map { ArgosRequestRules.title(for: $0, project: project) } ?? "",
                isPresented: Binding(get: { current != nil }, set: { _ in }),
                presenting: current
            ) { request in
                if ArgosRequestRules.isActionable(request, project: project) {
                    Button(acceptTitle(request)) { Task { await accept(request) } }
                    Button("Ahora no", role: .cancel) { Task { await viewModel.decline(request) } }
                } else {
                    Button("Descartar", role: .cancel) { Task { await viewModel.decline(request) } }
                }
            } message: { request in
                Text(verbatim: ArgosRequestRules.message(for: request, project: project, serverName: server.name))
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

    private func accept(_ request: ArgosRequest) async {
        switch await viewModel.accept(request, serverID: server.id) {
        case .done: break
        case .open(let project): onOpen(project)
        case .failed(let message): errorMessage = message
        }
    }
}
