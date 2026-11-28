//
//  ClaudeAssistSettingsSection.swift
//  ArgosUI
//
//  Interruptor global de las ayudas con Claude en Ajustes (Mac e iPhone/iPad).
//

import SwiftUI

struct ClaudeAssistSettingsSection: View {
    @AppStorage(ClaudeAssistSettings.enabledKey) private var isEnabled = true

    var body: some View {
        Section {
            Toggle("Ayudas con Claude", isOn: $isEnabled)
        } header: {
            Text("Ayudas con Claude")
        } footer: {
            Text("«¿Qué pasó aquí?», de lenguaje natural a comando (⌘I) y «Ordenar con Claude» en «Te necesita». Usan tu suscripción de Claude: corren claude en el servidor del proyecto con el modelo rápido y sin herramientas; los secretos se quitan antes de enviar el texto.")
        }
    }
}
