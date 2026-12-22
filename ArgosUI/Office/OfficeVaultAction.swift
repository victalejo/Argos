//
//  OfficeVaultAction.swift
//  ArgosUI
//
//  «Abrir bóveda» del aviso de bóveda bloqueada: abre la bóveda del servidor de la oficina
//  (la oficina corre con el usuario de Argos en el central, así que es la de ese servidor).
//  La acción la pone cada app en el entorno; sin ella, el botón no aparece.
//

import SwiftUI

extension EnvironmentValues {
    @Entry var openOfficeVault: (@MainActor () -> Void)?
}
