//
//  SecretVaultList.swift
//  ArgosUI
//
//  La bóveda: añadir, generar, copiar (tras Face ID), rotar y revocar. Solo nombres y
//  metadatos a la vista; los valores nunca se pintan.
//

import SwiftUI

struct SecretVaultList: View {
    let broker: SecretBroker
    let copy: (String) -> Void

    @State private var editor: SecretEditorView.Mode?
    @State private var revoking: SecretVaultItem?
    @State private var resultText: String?

    var body: some View {
        List {
            Section {
                Button(String(localized: "Añadir secreto…")) { editor = .add }
                Button(String(localized: "Generar secreto fuerte…")) { editor = .generate }
            } footer: {
                Text(broker.vault.synchronizes
                     ? String(localized: "Se guarda en tu Llavero y se sincroniza por iCloud entre tus dispositivos.")
                     : String(localized: "Se guarda en el Llavero de este Mac (esta versión no usa iCloud)."))
            }
            ForEach(broker.vaultItems) { item in row(item) }
        }
        .sheet(item: $editor) { mode in editorSheet(mode) }
        .confirmationDialog(revokeTitle, isPresented: revokeBinding, titleVisibility: .visible) { revokeButtons }
        .alert(String(localized: "Secretos"), isPresented: resultBinding) {
            Button(String(localized: "Aceptar")) { resultText = nil }
        } message: { Text(resultText ?? "") }
    }

    private func row(_ item: SecretVaultItem) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.body.monospaced())
                Text(detail(item)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu(String(localized: "Acciones")) {
                Button(String(localized: "Copiar (Face ID)")) { copyValue(item) }
                Button(String(localized: "Rotar…")) { editor = .rotate(item.name) }
                Button(String(localized: "Revocar…"), role: .destructive) { revoking = item }
            }
            .fixedSize()
        }
    }

    private func detail(_ item: SecretVaultItem) -> String {
        let count = broker.deliveries(of: item.name).count
        var parts = [String(localized: "\(String(count)) destinos")]
        if item.generated { parts.append(String(localized: "generado, nadie lo ha visto")) }
        if let origin = item.origin { parts.append(origin) }
        if !item.note.isEmpty { parts.append(item.note) }
        parts.append(item.updatedAt.formatted(date: .abbreviated, time: .omitted))
        return parts.joined(separator: " · ")
    }

    private func copyValue(_ item: SecretVaultItem) {
        Task {
            if let value = await broker.revealForCopy(item.name) { copy(value) }
        }
    }

    private func editorSheet(_ mode: SecretEditorView.Mode) -> some View {
        NavigationStack {
            SecretEditorView(broker: broker, mode: mode) { message in
                editor = nil
                resultText = message
            }
        }
        .frame(minWidth: 420, minHeight: 360)
    }

    // MARK: - Revocar

    private var revokeTitle: String {
        String(localized: "¿Revocar \(revoking?.name ?? "")?")
    }

    private var revokeBinding: Binding<Bool> {
        Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } })
    }

    private var resultBinding: Binding<Bool> {
        Binding(get: { resultText != nil }, set: { if !$0 { resultText = nil } })
    }

    @ViewBuilder
    private var revokeButtons: some View {
        if let item = revoking {
            Button(String(localized: "Borrarlo de los destinos")) { revoke(item, deleteFromVault: false) }
            Button(String(localized: "Borrarlo de los destinos y de la bóveda"), role: .destructive) { revoke(item, deleteFromVault: true) }
            Button(String(localized: "Cancelar"), role: .cancel) { revoking = nil }
        }
    }

    private func revoke(_ item: SecretVaultItem, deleteFromVault: Bool) {
        revoking = nil
        Task {
            guard let result = await broker.revoke(item.name, deleteFromVault: deleteFromVault) else { return }
            resultText = SecretPropagationText.summary(result, verb: String(localized: "Borrado"))
        }
    }
}

/// Resumen de rotar/revocar para el usuario.
enum SecretPropagationText {
    static func summary(_ result: SecretPropagation, verb: String) -> String {
        var lines = [String(localized: "\(verb) en \(String(result.updated.count)) destinos.")]
        if !result.failed.isEmpty {
            lines.append(String(localized: "Fallaron:") + "\n" + result.failed.joined(separator: "\n"))
        }
        if !result.unreachable.isEmpty {
            lines.append(String(localized: "Sin conexión ahora (repítelo al conectar):") + "\n" + result.unreachable.joined(separator: "\n"))
        }
        return lines.joined(separator: "\n\n")
    }
}

/// Añadir, generar o rotar.
struct SecretEditorView: View {
    enum Mode: Identifiable, Hashable {
        case add, generate, rotate(String)
        var id: String {
            switch self {
            case .add: return "add"
            case .generate: return "generate"
            case .rotate(let name): return "rotate-\(name)"
            }
        }
    }

    let broker: SecretBroker
    let mode: Mode
    let onDone: (String?) -> Void

    @State private var name = ""
    @State private var value = ""
    @State private var note = ""
    @State private var generate = false
    @State private var length = SecretGenerator.defaultLength
    @State private var alphabet: SecretGenerator.Alphabet = .alphanumeric
    @State private var isWorking = false

    var body: some View {
        Form {
            nameSection
            valueSection
            if let error = broker.lastError { Text(error).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .navigationTitle(title)
        .toolbar { toolbar }
        .onAppear(perform: prepare)
    }

    private var title: String {
        switch mode {
        case .add: return String(localized: "Añadir secreto")
        case .generate: return String(localized: "Generar secreto")
        case .rotate(let name): return String(localized: "Rotar \(name)")
        }
    }

    @ViewBuilder
    private var nameSection: some View {
        if case .rotate = mode {
            Section {
                Text("El valor nuevo se guarda en la bóveda y se escribe en todos los destinos donde estaba.")
            }
        } else {
            Section {
                TextField(String(localized: "Nombre (p. ej. STRIPE_KEY)"), text: $name)
                    .autocorrectionDisabled()
                TextField(String(localized: "Nota (opcional)"), text: $note)
            } footer: {
                if !name.isEmpty && !SecretName.isValid(name) {
                    Text("Usa letras, números y _ (como una variable de entorno).").foregroundStyle(.red)
                }
            }
        }
    }

    @ViewBuilder
    private var valueSection: some View {
        Section {
            if mode != .generate { Toggle(String(localized: "Generarlo (nadie lo verá)"), isOn: $generate) }
            if generate || mode == .generate {
                Stepper(value: $length, in: SecretGenerator.lengthRange, step: 8) { Text("\(String(length)) caracteres") }
                Picker(String(localized: "Caracteres"), selection: $alphabet) {
                    ForEach(SecretGenerator.Alphabet.allCases, id: \.self) { option in Text(option.label).tag(option) }
                }
            } else {
                SecureField(String(localized: "Valor"), text: $value)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Cancelar")) { onDone(nil) }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(String(localized: "Guardar"), action: save).disabled(!canSave || isWorking)
        }
    }

    private var canSave: Bool {
        let named: Bool
        if case .rotate = mode { named = true } else { named = SecretName.isValid(name) }
        return named && (generate || mode == .generate || !value.isEmpty)
    }

    private func prepare() {
        if mode == .generate { generate = true }
    }

    private func save() {
        isWorking = true
        let choice: SecretValueChoice = (generate || mode == .generate) ? .generate(length: length, alphabet: alphabet) : .newValue(value)
        Task {
            defer { isWorking = false }
            switch mode {
            case .rotate(let target):
                guard let result = await broker.rotate(target, to: choice) else { return }
                value = ""
                onDone(SecretPropagationText.summary(result, verb: String(localized: "Actualizado")))
            case .add, .generate:
                let saved: Bool
                if case .generate(let length, let alphabet) = choice {
                    saved = broker.generate(name: name, length: length, alphabet: alphabet, note: note)
                } else {
                    saved = await broker.store(name: name, value: value, note: note)
                }
                value = ""
                if saved { onDone(nil) }
            }
        }
    }
}
