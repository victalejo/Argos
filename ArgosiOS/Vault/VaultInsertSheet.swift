//
//  VaultInsertSheet.swift
//  ArgosiOS
//
//  «Insertar secreto» en el terminal: elegir un secreto de la bóveda y, tras Face ID,
//  teclearlo en el terminal (p. ej. cuando sudo o ssh piden una contraseña). El valor se
//  descifra en el dispositivo y no se muestra.
//

import SwiftUI

struct VaultInsertSheet: View {
    @State private var model: VaultInsertModel
    /// Escribe los bytes en el terminal.
    let type: ([UInt8]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pressReturn = true

    init(model: VaultInsertModel, type: @escaping ([UInt8]) -> Void) {
        _model = State(initialValue: model)
        self.type = type
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Insertar secreto")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancelar") { dismiss() }
                    }
                }
        }
        .task { await model.load() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
        case .unavailable(let message):
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary).padding(30)
        case .ready:
            list
        }
    }

    private var list: some View {
        List {
            Section {
                Toggle("Pulsar Intro después", isOn: $pressReturn)
            } footer: {
                Text("Se escribe en el terminal tal cual, sin mostrarlo. Úsalo cuando un programa te pida una contraseña.")
            }
            Section("Secretos") {
                ForEach(model.names, id: \.self) { (name: String) in
                    Button { insert(name) } label: {
                        Label(name, systemImage: "key").font(.body.monospaced())
                    }
                    .disabled(model.isBusy)
                }
            }
            if let error = model.errorMessage {
                Section { Text(error).foregroundStyle(.orange) }
            }
        }
    }

    private func insert(_ name: String) {
        let enter = pressReturn
        Task {
            guard let value = await model.value(of: name) else { return }
            type(VaultInsertModel.keystrokes(for: value, pressReturn: enter))
            dismiss()
        }
    }
}
