//
//  SecretApprovalView.swift
//  ArgosUI
//
//  Aprobar una petición de Claude (Mac e iPhone/iPad): muestra SIEMPRE servidor, proyecto,
//  destino exacto, motivo y, en `exec`, la orden; se elige el valor (de la bóveda, pegado o
//  generado), se decide si recordar y se aprueba con Face ID / Touch ID.
//

import SwiftUI

struct SecretApprovalView: View {
    let broker: SecretBroker
    let item: PendingSecret
    var onDone: () -> Void = {}

    @State private var modes: [String: ChoiceMode] = [:]
    @State private var vaultNames: [String: String] = [:]
    @State private var pasted: [String: String] = [:]
    @State private var lengths: [String: Int] = [:]
    @State private var remember = false
    @State private var anyCommand = false
    @State private var isWorking = false

    enum ChoiceMode: String, CaseIterable, Identifiable {
        case vault, paste, generate
        var id: String { rawValue }
        var label: String {
            switch self {
            case .vault: return String(localized: "De la bóveda")
            case .paste: return String(localized: "Pegar valor")
            case .generate: return String(localized: "Generar")
            }
        }
    }

    var body: some View {
        Form {
            summarySection
            if case .overwrite = item.kind {
                overwriteSection
            } else {
                valueSections
                rememberSection
            }
            if let error = broker.lastError {
                Section { Text(error).foregroundStyle(.red) }
            }
            actionSection
        }
        .formStyle(.grouped)
        .onAppear(perform: prepare)
    }

    // MARK: - Secciones

    private var summarySection: some View {
        Section {
            LabeledContent(String(localized: "Servidor"), value: item.serverName)
            LabeledContent(String(localized: "Proyecto"), value: item.projectName)
            LabeledContent(String(localized: "Carpeta"), value: item.projectRoot)
            if let destination = item.destination {
                LabeledContent(String(localized: "Destino"), value: destination.canonical)
                Text(destination.displayText).font(.caption).foregroundStyle(.secondary)
            }
            if let command = commandText {
                LabeledContent(String(localized: "Orden"), value: command)
            }
            LabeledContent(String(localized: "Motivo"), value: reasonText)
        } header: {
            Text(item.title)
        } footer: {
            Text("Puede venir de un prompt inyectado: apruébalo solo si esperabas que Claude lo pidiera.")
        }
    }

    private var overwriteSection: some View {
        Section {
            Text("Claude guardó un valor nuevo con este nombre. Si lo apruebas, sustituye al de tu bóveda (y no se escribe en ningún destino hasta que lo pidas).")
        }
    }

    @ViewBuilder
    private var valueSections: some View {
        ForEach(item.names, id: \.self) { name in
            Section(name) { valueRow(for: name) }
        }
    }

    @ViewBuilder
    private func valueRow(for name: String) -> some View {
        Picker(String(localized: "Valor"), selection: modeBinding(name)) {
            ForEach(ChoiceMode.allCases) { mode in Text(mode.label).tag(mode) }
        }
        .pickerStyle(.segmented)
        switch modes[name] ?? .vault {
        case .vault: vaultPicker(for: name)
        case .paste: SecureField(String(localized: "Valor (no se mostrará)"), text: pasteBinding(name))
        case .generate: lengthStepper(for: name)
        }
    }

    @ViewBuilder
    private func vaultPicker(for name: String) -> some View {
        if broker.vaultItems.isEmpty {
            Text("La bóveda está vacía: pega o genera un valor.").foregroundStyle(.secondary)
        } else {
            Picker(String(localized: "Secreto"), selection: vaultBinding(name)) {
                Text("Elige…").tag("")
                ForEach(broker.vaultItems) { vaultItem in Text(vaultItem.name).tag(vaultItem.name) }
            }
        }
    }

    private func lengthStepper(for name: String) -> some View {
        let length = lengths[name] ?? item.request?.length ?? SecretGenerator.defaultLength
        let binding = Binding<Int>(get: { length }, set: { lengths[name] = $0 })
        return Stepper(value: binding, in: SecretGenerator.lengthRange, step: 8) {
            Text("\(String(length)) caracteres · nadie lo verá")
        }
    }

    private var rememberSection: some View {
        Section {
            Toggle(String(localized: "Recordar para este proyecto y destino"), isOn: $remember)
            if item.destination == .exec && remember {
                Toggle(String(localized: "Para cualquier orden (no solo esta)"), isOn: $anyCommand)
            }
        } footer: {
            Text("Recordado, la misma petición (mismo servidor, proyecto, nombre y destino) se cumplirá sola. Se revoca en Secretos → Recordadas.")
        }
    }

    private var actionSection: some View {
        Section {
            Button(String(localized: "Aprobar con Face ID / Touch ID"), action: approve)
                .disabled(isWorking || !isComplete)
            Button(String(localized: "Rechazar"), role: .destructive, action: deny)
                .disabled(isWorking)
        }
    }

    // MARK: - Estado

    private var commandText: String? {
        guard case .exec(let request) = item.kind else { return nil }
        return request.command
    }

    private var reasonText: String {
        let reason = item.request?.reason ?? {
            if case .overwrite(let entry) = item.kind { return entry.reason }
            return ""
        }()
        return reason.isEmpty ? String(localized: "(sin motivo)") : reason
    }

    private var isComplete: Bool {
        if case .overwrite = item.kind { return true }
        return item.names.allSatisfy { name in
            switch modes[name] ?? .vault {
            case .vault: return !(vaultNames[name] ?? "").isEmpty
            case .paste: return !(pasted[name] ?? "").isEmpty
            case .generate: return true
            }
        }
    }

    private func prepare() {
        for name in item.names where modes[name] == nil {
            if item.isGenerate {
                modes[name] = .generate
            } else if broker.vaultItem(named: name) != nil {
                modes[name] = .vault
                vaultNames[name] = name
            } else {
                modes[name] = broker.vaultItems.isEmpty ? .paste : .vault
            }
        }
    }

    private func modeBinding(_ name: String) -> Binding<ChoiceMode> {
        Binding(get: { modes[name] ?? .vault }, set: { modes[name] = $0 })
    }

    private func vaultBinding(_ name: String) -> Binding<String> {
        Binding(get: { vaultNames[name] ?? "" }, set: { vaultNames[name] = $0 })
    }

    private func pasteBinding(_ name: String) -> Binding<String> {
        Binding(get: { pasted[name] ?? "" }, set: { pasted[name] = $0 })
    }

    private func choices() -> [String: SecretValueChoice] {
        var result: [String: SecretValueChoice] = [:]
        for name in item.names {
            switch modes[name] ?? .vault {
            case .vault: result[name] = .vault(vaultNames[name] ?? name)
            case .paste: result[name] = .newValue(pasted[name] ?? "")
            case .generate:
                result[name] = .generate(length: lengths[name] ?? item.request?.length ?? SecretGenerator.defaultLength, alphabet: .alphanumeric)
            }
        }
        return result
    }

    private func approve() {
        isWorking = true
        let choices = choices()
        Task {
            let done = await broker.approve(item, choices: choices, remember: remember, anyCommand: anyCommand)
            isWorking = false
            pasted = [:]
            if done { onDone() }
        }
    }

    private func deny() {
        isWorking = true
        Task {
            await broker.deny(item)
            isWorking = false
            onDone()
        }
    }
}
