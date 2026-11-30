//
//  AttentionVaultButtons.swift
//  Argos
//
//  Responder a un agente que pide usar un secreto con aprobación, bajo su fila de la
//  bandeja. Permitir pide Touch ID o la contraseña del Mac.
//

import SwiftUI

struct AttentionVaultButtons: View {
    let onDecision: (VaultApprovalDecision) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button("Permitir una vez") { onDecision(.once) }
                .buttonStyle(.borderedProminent)
                .help("El agente puede usarlo una vez en los próximos 10 minutos")
            Button("Durante 1 hora") { onDecision(.hour) }
                .buttonStyle(.bordered)
            Button("Rechazar", role: .destructive) { onDecision(.deny) }
                .buttonStyle(.bordered)
        }
        .controlSize(.small)
        .padding(.leading, 28)
    }
}
