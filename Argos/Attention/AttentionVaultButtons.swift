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
            Button(VaultGrantChoice.once.title) { onDecision(.approve(.once)) }
                .buttonStyle(.borderedProminent)
                .help(VaultGrantChoice.once.help)
            Menu("Más tiempo") {
                ForEach([VaultGrantChoice.hour, .month]) { (choice: VaultGrantChoice) in
                    Button(choice.title) { onDecision(.approve(choice)) }
                        .help(choice.help)
                }
            }
            .fixedSize()
            Button("Rechazar", role: .destructive) { onDecision(.deny) }
                .buttonStyle(.bordered)
        }
        .controlSize(.small)
        .padding(.leading, 28)
    }
}
