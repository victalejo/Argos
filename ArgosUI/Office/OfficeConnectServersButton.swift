//
//  OfficeConnectServersButton.swift
//  ArgosUI
//
//  «Conectar servidores»: mientras no se sabe qué servidor tiene la oficina, Oficina, Fuentes y
//  Avisos ofrecen conectar los que aún no se conectaron (Mac e iPhone/iPad conectan a demanda).
//  Con todos ya conectados, explica por qué no aparece en vez de ofrecer un botón que no haría
//  nada (`OfficeServerReach`). La acción la pone cada app en el entorno; sin ella, no aparece.
//

import SwiftUI

/// «Conectar servidores» de cada app: qué pueden hacer sus servidores y la acción.
struct OfficeServerConnector {
    /// Se evalúa en el `body` del botón: así la vista sigue los cambios de estado.
    var reach: @MainActor () -> OfficeServerReach
    var connect: @MainActor () -> Void
}

extension EnvironmentValues {
    @Entry var connectServers: OfficeServerConnector?
}

struct OfficeConnectServersButton: View {
    /// En una fila de botones: sin la explicación larga.
    var compact = false
    @Environment(\.connectServers) private var connectServers

    var body: some View {
        if let connectServers {
            content(connectServers)
        }
    }

    @ViewBuilder
    private func content(_ connector: OfficeServerConnector) -> some View {
        switch connector.reach() {
        case .connect:
            Button("Conectar servidores", systemImage: "bolt.horizontal") { connector.connect() }
        case .connecting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Conectando servidores…").foregroundStyle(.secondary)
            }
        case .exhausted:
            exhausted
        }
    }

    @ViewBuilder
    private var exhausted: some View {
        if compact {
            Text("Ningún servidor conectado la tiene")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Label(
                "Ninguno de tus servidores conectados tiene la oficina. Si está en uno de ellos con otro usuario, añade ese servidor otra vez con ese usuario.",
                systemImage: "info.circle"
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
