//
//  VaultInsertPanel.swift
//  Argos
//
//  «Insertar secreto» en el terminal del Mac: elegir un secreto de la bóveda y, tras
//  Touch ID, teclearlo en el terminal (cuando sudo, ssh o una base de datos piden una
//  contraseña). El valor se descifra en el Mac y no se muestra.
//

import SwiftUI

struct VaultInsertPanel: View {
    @State private var model: VaultInsertModel
    let type: ([UInt8]) -> Void
    let onClose: () -> Void
    @State private var pressReturn = true

    init(model: VaultInsertModel, type: @escaping ([UInt8]) -> Void, onClose: @escaping () -> Void) {
        _model = State(initialValue: model)
        self.type = type
        self.onClose = onClose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Insertar secreto").font(.headline)
            Text("Se escribe en el terminal tal cual, sin mostrarlo. Úsalo cuando un programa te pida una contraseña.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let error = model.errorMessage {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Toggle("Pulsar Intro después", isOn: $pressReturn)
                Spacer()
                Button("Cancelar", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 380, height: 360)
        .task { await model.load() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
        case .unavailable(let message):
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
        case .ready:
            List(model.names, id: \.self) { (name: String) in
                Button { insert(name) } label: {
                    Label(name, systemImage: "key").font(.body.monospaced())
                }
                .buttonStyle(.plain)
                .disabled(model.isBusy)
            }
        }
    }

    private func insert(_ name: String) {
        let enter = pressReturn
        Task {
            guard let value = await model.value(of: name) else { return }
            type(VaultInsertModel.keystrokes(for: value, pressReturn: enter))
            onClose()
        }
    }
}
