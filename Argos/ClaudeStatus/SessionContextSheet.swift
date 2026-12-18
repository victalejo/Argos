//
//  SessionContextSheet.swift
//  Argos
//
//  Hoja del Mac «Contexto al arrancar Claude» de un servidor (contenido compartido en
//  `SessionContextSettingsView`): qué le cuenta Argos a Claude al empezar una sesión.
//

import SwiftUI

struct SessionContextSheet: View {
    let target: ServerSheetTarget
    let model: ArgosAppModel
    let onClose: () -> Void

    @State private var context: SessionContextModel

    init(target: ServerSheetTarget, model: ArgosAppModel, onClose: @escaping () -> Void) {
        self.target = target
        self.model = model
        self.onClose = onClose
        _context = State(initialValue: SessionContextModel(service: target.service))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Contexto al arrancar Claude").font(.title2.weight(.semibold))
            ScrollView {
                SessionContextSettingsView(
                    model: context, projects: model.vms[target.server.id]?.projects ?? [], serverID: target.server.id
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Listo", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 520)
    }
}
