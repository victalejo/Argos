//
//  VaultToolbarButton.swift
//  Argos
//
//  Acceso directo a la bóveda de secretos desde la barra de herramientas (también ⇧⌘B en
//  Visualización). Abre la del servidor seleccionado; dentro se cambia de servidor.
//

import SwiftUI

struct VaultToolbarButton: View {
    let model: ArgosAppModel

    var body: some View {
        Button { model.presentVault() } label: {
            Label("Bóveda de secretos", systemImage: "key")
        }
        .disabled(!model.canPresentVault)
        .help("Bóveda de secretos (⇧⌘B)")
    }
}
