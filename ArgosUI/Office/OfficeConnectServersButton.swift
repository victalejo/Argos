//
//  OfficeConnectServersButton.swift
//  ArgosUI
//
//  «Conectar servidores»: mientras no se sabe qué servidor tiene la oficina, Oficina, Fuentes y
//  Avisos ofrecen conectar los que aún no se conectaron (Mac e iPhone/iPad conectan a demanda).
//  La acción la pone cada app en el entorno; sin ella, el botón no aparece.
//

import SwiftUI

extension EnvironmentValues {
    @Entry var connectServers: (@MainActor () -> Void)?
}

struct OfficeConnectServersButton: View {
    @Environment(\.connectServers) private var connectServers

    var body: some View {
        if let connectServers {
            Button("Conectar servidores", systemImage: "bolt.horizontal") { connectServers() }
        }
    }
}
