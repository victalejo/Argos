//
//  ClaudeLimitsSheet.swift
//  Argos
//
//  Hoja del Mac «Consumo de Claude» de un servidor: tokens y coste por proyecto y día
//  (`ClaudeUsageView`), los presupuestos de los proyectos (`ClaudeBudgetOverviewView`, se
//  editan en sus encargos) y la lectura de límites (`ClaudeLimitsSetupView`).
//

import SwiftUI

struct ClaudeLimitsSheet: View {
    let target: ServerSheetTarget
    let model: ArgosAppModel
    let onClose: () -> Void

    @State private var setup: ClaudeLimitsSetupModel
    @State private var usage: ClaudeUsageModel
    @State private var budgets: ClaudeBudgetOverviewModel
    /// Proyecto cuyos encargos (y presupuesto) se están editando.
    @State private var editingBudget: Project?

    init(target: ServerSheetTarget, model: ArgosAppModel, onClose: @escaping () -> Void) {
        self.target = target
        self.model = model
        self.onClose = onClose
        let projects = model.vms[target.server.id]?.projects ?? []
        _setup = State(initialValue: ClaudeLimitsSetupModel(service: target.service))
        _usage = State(initialValue: ClaudeUsageModel(service: target.service, projects: projects))
        _budgets = State(initialValue: ClaudeBudgetOverviewModel(service: target.service, projects: projects))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Consumo de Claude").font(.title2.weight(.semibold))
            ScrollView {
                sections.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Listo", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 640)
        .sheet(item: $editingBudget, onDismiss: { Task { await budgets.load() } }) { (project: Project) in
            if let vm = model.vms[target.server.id] {
                ClaudeTasksSheet(project: project, vm: vm, serverID: target.server.id)
            }
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 22) {
            section("Uso") { ClaudeUsageView(model: usage) }
            section("Presupuestos") {
                ClaudeBudgetOverviewView(model: budgets) { (project: Project) in editingBudget = project }
            }
            section("Límites de la suscripción") {
                ClaudeLimitsSetupView(
                    model: setup,
                    status: model.vms[target.server.id]?.claudeLimits,
                    serverName: target.server.name
                )
            }
        }
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
    }
}
