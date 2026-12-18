//
//  SessionContextScreen.swift
//  ArgosiOS
//
//  «Contexto al arrancar Claude» de un servidor en iPhone/iPad (contenido compartido en
//  `SessionContextSettingsView`).
//

import SwiftUI

struct SessionContextScreen: View {
    let server: Server
    let viewModel: SessionsViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var context: SessionContextModel

    init(server: Server, viewModel: SessionsViewModel) {
        self.server = server
        self.viewModel = viewModel
        _context = State(initialValue: SessionContextModel(service: viewModel.service))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                SessionContextSettingsView(model: context, projects: viewModel.projects, serverID: server.id)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Contexto al arrancar Claude")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Listo") { dismiss() } }
            }
        }
    }
}
