//
//  SidebarNavSection.swift
//  Argos
//
//  Las vistas de la oficina arriba de la barra lateral: Hoy, Bandeja, Pendientes, Oficina
//  (con Fuentes y Motores debajo) y Confianza, con lo que espera en cada una.
//

import SwiftUI

struct SidebarNavSection: View {
    let model: ArgosAppModel

    var body: some View {
        Section {
            ForEach(MainDestination.views, id: \.self) { (view: MainDestination) in
                SidebarNavRow(view: view, count: count(for: view), isUrgent: view == .inbox)
                    .tag(view)
                if view == .office {
                    ForEach(MainDestination.officeViews, id: \.self) { (child: MainDestination) in
                        SidebarNavRow(view: child, count: 0, isUrgent: false)
                            .padding(.leading, 14)
                            .tag(child)
                    }
                }
            }
        }
    }

    /// Bandeja: lo de su pestaña «Todo» (avisos, propuestas, respuestas, bloqueadas, por
    /// revisar); Pendientes: tareas abiertas.
    private func count(for view: MainDestination) -> Int {
        let store = model.workLog
        switch view {
        case .inbox:
            return WorkInboxEntry.counts(store: store, attention: model.attentionItems)[.all] ?? 0
        case .pending:
            return store.tasks.filter { (task: WorkTask) -> Bool in task.state.isOpen }.count
        default:
            return 0
        }
    }
}

private struct SidebarNavRow: View {
    let view: MainDestination
    let count: Int
    /// Lo de la Bandeja te espera a ti: su número va en el color de «te necesita».
    let isUrgent: Bool

    var body: some View {
        HStack(spacing: 8) {
            Label(view.title, systemImage: view.symbol)
            Spacer(minLength: 4)
            if count > 0 {
                Text(count, format: .number)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isUrgent ? ArgosBrand.attention : Color.secondary)
                    .accessibilityLabel(isUrgent ? "\(count) te necesitan" : "\(count)")
            }
        }
    }
}
