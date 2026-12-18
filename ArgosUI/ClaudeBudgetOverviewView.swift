//
//  ClaudeBudgetOverviewView.swift
//  ArgosUI
//
//  Sección «Presupuestos» de la hoja de consumo (Mac e iPhone/iPad): cada proyecto con tope,
//  lo gastado frente a él y si está en pausa. Se edita en los encargos del proyecto.
//

import SwiftUI

struct ClaudeBudgetOverviewView: View {
    let model: ClaudeBudgetOverviewModel
    /// Abre los encargos del proyecto (donde se edita su presupuesto).
    let onEdit: (Project) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .task { await model.load() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().controlSize(.small)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                Button("Reintentar") { Task { await model.load() } }
            }
        case .ready:
            if model.rows.isEmpty {
                Text("Ningún proyecto tiene presupuesto. Se pone en los encargos de cada proyecto y frena su cola cuando se pasa del tope.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(model.rows) { (row: ClaudeBudgetOverviewModel.Row) in
                    ClaudeBudgetOverviewRow(row: row, onEdit: onEdit)
                }
            }
        }
    }
}

private struct ClaudeBudgetOverviewRow: View {
    let row: ClaudeBudgetOverviewModel.Row
    let onEdit: (Project) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if row.isNewerFormat {
                Text("Lo guardó una versión más nueva de Argos: actualiza la app para verlo.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                meters
            }
            if let block = row.block {
                Label(block.message(), systemImage: "pause.circle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var header: some View {
        HStack {
            Text(row.name).font(.body.weight(.medium))
            Spacer()
            if let project = row.project {
                Button("Editar") { onEdit(project) }
                    .accessibilityLabel(Text("Editar el presupuesto de \(row.name)"))
            }
        }
    }

    @ViewBuilder
    private var meters: some View {
        switch row.evaluation.window {
        case .meter(let meter):
            ClaudeBudgetMeterView(meter: meter, text: ClaudeBudgetText.window(meter))
        case .unavailable:
            Text("Tope de la ventana de 5 h sin datos: activa los límites de Claude más abajo.")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        case .notSet:
            EmptyView()
        }
        if let daily = row.evaluation.daily {
            ClaudeBudgetMeterView(meter: daily, text: ClaudeBudgetText.daily(daily))
        }
    }
}
