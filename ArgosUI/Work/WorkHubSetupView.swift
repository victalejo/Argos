//
//  WorkHubSetupView.swift
//  ArgosUI
//
//  Asistente «Configurar central» (Mac e iPhone/iPad): elegir el servidor central y los
//  nodos, instalarlo y conectar los nodos. La lógica está en `WorkHubSetupModel`.
//

import SwiftUI

struct WorkHubSetupView: View {
    @State private var model: WorkHubSetupModel
    @Environment(\.dismiss) private var dismiss

    init(candidates: [WorkHubCandidate]) {
        _model = State(initialValue: WorkHubSetupModel(candidates: candidates))
    }

    var body: some View {
        NavigationStack {
            Form { content }
                .formStyle(.grouped)
                .navigationTitle(Text("Configurar central"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cerrar") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .choose:
            WorkHubChooseSection(model: model)
        case .working(let message):
            Section { ProgressView { Text(message) } }
        case .needsRoot(let script):
            WorkHubRootScriptSection(model: model, script: script)
        case .done:
            WorkHubResultSection(model: model)
        }
    }
}

private struct WorkHubChooseSection: View {
    @Bindable var model: WorkHubSetupModel

    var body: some View {
        Section {
            Text("El central guarda una copia de todas las tareas y los demás servidores se sincronizan con él por SSH, con una clave propia que solo puede subir y bajar tareas.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Picker("Central", selection: $model.centralID) {
                ForEach(model.candidates) { candidate in
                    Text(candidate.name).tag(UUID?.some(candidate.id))
                }
            }
            TextField("Dirección del central para los nodos", text: $model.hubHost)
            TextField("Puerto", value: $model.hubPort, format: .number.grouping(.never))
            if model.central?.fingerprint == nil {
                Label("Abre antes el central en Argos para que su huella quede verificada.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
        Section("Servidores que se sincronizan") {
            ForEach(model.candidates) { candidate in
                Toggle(candidate.name, isOn: nodeBinding(candidate.id))
            }
        }
        Section {
            if let error = model.error {
                Text(error).foregroundStyle(.red)
            }
            Button("Configurar") { Task { await model.prepare() } }
                .disabled(!model.canStart)
        }
    }

    private func nodeBinding(_ id: UUID) -> Binding<Bool> {
        Binding<Bool>(
            get: { model.nodeIDs.contains(id) },
            set: { isOn in if isOn { model.nodeIDs.insert(id) } else { model.nodeIDs.remove(id) } }
        )
    }
}

private struct WorkHubRootScriptSection: View {
    let model: WorkHubSetupModel
    let script: String

    var body: some View {
        Section {
            Text("Tu usuario no puede usar sudo sin contraseña en el central. Ejecuta este script como root allí (por ejemplo, pégalo en `sudo sh` desde su terminal) y vuelve:")
                .font(.callout)
            ScrollView {
                Text(script)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 160, maxHeight: 260)
            ShareLink(item: script) { Label("Compartir o copiar el script", systemImage: "square.and.arrow.up") }
        }
        Section {
            Button("Ya lo ejecuté: conectar los servidores") { Task { await model.connectNodes() } }
            Button("Volver") { model.reset() }
        }
    }
}

private struct WorkHubResultSection: View {
    let model: WorkHubSetupModel

    var body: some View {
        if let warning = model.warning {
            Section {
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        Section("Resultado") {
            ForEach(model.results) { result in
                if let error = result.error {
                    Label { Text("\(result.name): \(error)") } icon: { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                } else {
                    Label { resultText(result) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                }
            }
        }
        Section {
            Text("Cada servidor sincroniza con el central cada dos minutos, aunque no haya ninguna app abierta.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Reintentar los que fallaron") { Task { await model.connectNodes() } }
                .disabled(model.results.allSatisfy { $0.error == nil })
        }
    }

    private func resultText(_ result: WorkHubSetupModel.NodeResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(result.name)
            if let note = result.note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
