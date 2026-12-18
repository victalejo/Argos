//
//  ClaudeLimitsScreen.swift
//  ArgosiOS
//
//  «Consumo de Claude» de un servidor en iPhone/iPad: uso por proyecto, presupuestos (se
//  editan en los encargos de cada proyecto) y la lectura de límites de la suscripción
//  (contenido compartido con el Mac en `ArgosUI`).
//

import SwiftUI

struct ClaudeLimitsScreen: View {
    let server: Server
    let viewModel: SessionsViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var setup: ClaudeLimitsSetupModel
    @State private var usage: ClaudeUsageModel
    @State private var budgets: ClaudeBudgetOverviewModel
    /// Proyecto cuyos encargos (y presupuesto) se están editando.
    @State private var editingBudget: Project?

    init(server: Server, viewModel: SessionsViewModel) {
        self.server = server
        self.viewModel = viewModel
        _setup = State(initialValue: ClaudeLimitsSetupModel(service: viewModel.service))
        _usage = State(initialValue: ClaudeUsageModel(service: viewModel.service, projects: viewModel.projects))
        _budgets = State(initialValue: ClaudeBudgetOverviewModel(service: viewModel.service, projects: viewModel.projects))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                sections
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Consumo de Claude")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Listo") { dismiss() } }
            }
            .task { await viewModel.refreshServerReadings() }
            .sheet(item: $editingBudget, onDismiss: { Task { await budgets.load() } }) { (project: Project) in
                ClaudeTasksScreen(project: project, viewModel: viewModel, serverID: server.id)
            }
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Uso").font(.headline)
            ClaudeUsageView(model: usage)
            Text("Presupuestos").font(.headline)
            ClaudeBudgetOverviewView(model: budgets) { (project: Project) in editingBudget = project }
            Text("Límites de la suscripción").font(.headline)
            ClaudeLimitsSetupView(model: setup, status: viewModel.claudeLimits, serverName: server.name)
        }
    }
}
