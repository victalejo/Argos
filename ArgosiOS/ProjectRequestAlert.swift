//
//  ProjectRequestAlert.swift
//  ArgosiOS
//
//  Aviso «Claude quiere crear el proyecto X» en la lista de proyectos del servidor. La
//  solicitud la lee el sondeo; solo se crea algo si el usuario acepta.
//

import SwiftUI

struct ProjectRequestAlert: ViewModifier {
    let server: Server
    let viewModel: SessionsViewModel
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        let current = viewModel.currentProjectRequest
        content
            .alert(
                current.map { ProjectCreationRequestRules.title(for: $0) } ?? "",
                isPresented: Binding(get: { current != nil }, set: { _ in }),
                presenting: current
            ) { request in
                Button("Crear") {
                    Task { errorMessage = await viewModel.acceptProjectRequest(request) }
                }
                Button("Ahora no", role: .cancel) { Task { await viewModel.declineProjectRequest(request) } }
            } message: { request in
                Text(verbatim: ProjectCreationRequestRules.message(for: request, serverName: server.name))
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
