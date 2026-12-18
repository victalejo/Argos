//
//  WorkCommands.swift
//  Argos
//
//  Menú Visualización → «Tareas» (⇧⌘L): abre la ventana de tareas de Argos 3.0.
//

import SwiftUI

struct WorkCommands: Commands {
    static let windowID = "argos-work"
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button("Tareas") { openWindow(id: Self.windowID) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
        }
    }
}
