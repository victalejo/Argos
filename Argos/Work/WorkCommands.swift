//
//  WorkCommands.swift
//  Argos
//
//  Menú Visualización → las vistas de la oficina (Hoy ⇧⌘L, Bandeja, Pendientes, Oficina,
//  Confianza) y «Nueva tarea» (⌘N), todo en la ventana de Argos.
//

import SwiftUI

struct WorkCommands: Commands {
    let model: ArgosAppModel

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button("Nueva tarea") { model.requestNewTask() }
                .keyboardShortcut("n", modifiers: .command)
            ForEach(MainDestination.views, id: \.self) { (view: MainDestination) in
                if view == .today {
                    Button(view.title) { model.show(view) }
                        .keyboardShortcut("l", modifiers: [.command, .shift])
                } else {
                    Button(view.title) { model.show(view) }
                }
                if view == .office {
                    ForEach(MainDestination.officeViews, id: \.self) { (child: MainDestination) in
                        Button(child.title) { model.show(child) }
                    }
                }
            }
        }
    }
}
