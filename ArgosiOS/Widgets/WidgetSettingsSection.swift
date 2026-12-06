//
//  WidgetSettingsSection.swift
//  ArgosiOS
//
//  «Widgets y pantalla de bloqueo» dentro de Ajustes → Avisos.
//

import SwiftUI

struct WidgetSettingsSection: View {
    @AppStorage(WidgetPublisher.liveActivityKey) private var liveActivity = false

    var body: some View {
        Section {
            Toggle("Live Activity en la pantalla de bloqueo", isOn: $liveActivity)
                .onChange(of: liveActivity) { _, on in
                    if !on { Task { await WidgetPublisher.shared.endLiveActivity() } }
                }
        } header: {
            Text("Widgets y pantalla de bloqueo")
        } footer: {
            Text("Añade el widget «Agentes» desde la pantalla de inicio o de bloqueo. La Live Activity muestra los agentes en curso y los que te necesitan mientras Argos está abierta; si iOS la pasa a segundo plano, se marca «sin actualizar». Con el bloqueo de Face ID activo, los nombres de proyecto no salen en pantalla de bloqueo salvo que lo permitas en Seguridad.")
        }
    }
}
