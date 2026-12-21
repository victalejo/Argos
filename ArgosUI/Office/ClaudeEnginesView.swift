//
//  ClaudeEnginesView.swift
//  ArgosUI
//
//  «Motores» (Mac e iPhone/iPad, Argos 3.0 fase 6d): el Doctor de los CLI de cada servidor.
//  Hoy solo Claude Code: si está, con qué sesión, si funciona sin teclado (al pulsar «Probar»),
//  sus hooks y el freno de encargos por uso. En el Mac, una pestaña por servidor y la tabla
//  del diseño; en el iPhone, una sección por servidor. La lógica está en `ClaudeEnginesModel`.
//

import SwiftUI

struct ClaudeEnginesView: View {
    @State private var model: ClaudeEnginesModel
    @State private var selected: UUID?

    init(candidates: [WorkHubCandidate]) {
        _model = State(initialValue: ClaudeEnginesModel(candidates: candidates))
        _selected = State(initialValue: candidates.first?.id)
    }

    var body: some View {
        Form {
            Section {
                Text("Doctor · qué CLI hay en cada servidor y cómo inicia sesión.").foregroundStyle(.secondary)
            }
            if model.servers.isEmpty {
                Section {
                    Text("Conecta un servidor para ver sus motores.").foregroundStyle(.secondary)
                }
            }
            #if os(macOS)
            if let server = currentServer {
                macTable(server)
            }
            #else
            ForEach(model.servers) { (server: ClaudeEnginesModel.Server) in
                ClaudeEngineMobileSection(server: server, model: model)
            }
            #endif
            notes
        }
        .formStyle(.grouped)
        .navigationTitle("Motores")
        .toolbar { toolbar }
        .task { await model.load() }
    }

    private var notes: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Código: siempre con tus CLI y tu suscripción").font(.callout.weight(.semibold))
                    Text("Los trabajadores lanzan el binario oficial de Claude Code con tu cuenta, en tus servidores.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "terminal")
            }
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sin teclado").font(.callout.weight(.semibold))
                    Text("«Probar» le hace a Claude una pregunta corta en ese servidor, en una carpeta temporal: gasta muy poco de tu suscripción.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "keyboard.badge.ellipsis")
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button("Probar todos") { Task { await model.testAll() } }
                .disabled(model.isTesting || model.servers.isEmpty)
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Actualizar", systemImage: "arrow.clockwise") { Task { await model.load() } }
        }
    }

    #if os(macOS)
    private var currentServer: ClaudeEnginesModel.Server? {
        model.servers.first { $0.id == selected } ?? model.servers.first
    }

    private func macTable(_ server: ClaudeEnginesModel.Server) -> some View {
        Section {
            if model.servers.count > 1 {
                Picker("Servidor", selection: selectionBinding) {
                    ForEach(model.servers) { (server: ClaudeEnginesModel.Server) in
                        Text(server.name).tag(UUID?.some(server.id))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            ClaudeEngineTable(server: server, model: model)
            ClaudeLimitBrakeRow(server: server, model: model)
        } header: {
            Text(server.name)
        }
    }

    private var selectionBinding: Binding<UUID?> {
        Binding<UUID?>(get: { currentServer?.id }, set: { (id: UUID?) in selected = id })
    }
    #endif
}

extension ClaudeEngineSummary.Tone {
    var color: Color {
        switch self {
        case .ok: return .green
        case .warning: return .orange
        case .problem: return .red
        case .neutral: return .secondary
        }
    }
}

/// «Probar», o lo que se está haciendo.
private struct ClaudeEngineTestButton: View {
    let server: ClaudeEnginesModel.Server
    let model: ClaudeEnginesModel

    var body: some View {
        if server.testing || server.loading {
            ProgressView().controlSize(.small)
        } else {
            Button("Probar") { Task { await model.test(server.id) } }
                .controlSize(.small)
                .disabled(!canTest)
                .help("Le hace a Claude una pregunta corta en este servidor")
        }
    }

    private var canTest: Bool {
        guard let status = server.status, server.error == nil else { return false }
        return status.installed && status.loggedIn != false
    }
}

#if os(macOS)
/// Motor · estado · sesión · sin teclado · notas, como la tabla del diseño.
private struct ClaudeEngineTable: View {
    let server: ClaudeEnginesModel.Server
    let model: ClaudeEnginesModel

    var body: some View {
        let summary = server.summary
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                Text("MOTOR")
                Text("ESTADO")
                Text("SESIÓN")
                Text("SIN TECLADO")
                Text("NOTAS")
                Color.clear.frame(width: 1, height: 1)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            GridRow {
                Label("Claude Code", systemImage: "sparkles").font(.body.weight(.semibold))
                Text(summary.state).foregroundStyle(summary.stateTone.color)
                Text(summary.session)
                Text(summary.headless).foregroundStyle(summary.headlessTone.color)
                notesCell(summary)
                ClaudeEngineTestButton(server: server, model: model)
            }
        }
        .padding(.vertical, 4)
    }

    private func notesCell(_ summary: ClaudeEngineSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(server.error ?? summary.notes)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if server.status?.installed == false {
                Text(DoctorInstallHints.claudeInstall)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#else
/// Un servidor en el iPhone: Claude Code con sus datos uno debajo de otro.
private struct ClaudeEngineMobileSection: View {
    let server: ClaudeEnginesModel.Server
    let model: ClaudeEnginesModel

    var body: some View {
        let summary = server.summary
        Section {
            HStack {
                Label("Claude Code", systemImage: "sparkles").font(.body.weight(.semibold))
                Spacer()
                ClaudeEngineTestButton(server: server, model: model)
            }
            LabeledContent("Estado") { Text(summary.state).foregroundStyle(summary.stateTone.color) }
            LabeledContent("Sesión", value: summary.session)
            LabeledContent("Sin teclado") { Text(summary.headless).foregroundStyle(summary.headlessTone.color) }
            VStack(alignment: .leading, spacing: 3) {
                Text(server.error ?? summary.notes).font(.footnote).foregroundStyle(.secondary)
                if server.status?.installed == false {
                    Text(DoctorInstallHints.claudeInstall)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            ClaudeLimitBrakeRow(server: server, model: model)
        } header: {
            Text(server.name)
        }
    }
}
#endif

/// «Frenar encargos»: desde qué uso de Claude no se lanzan encargos nuevos en ese servidor
/// (`ClaudeLimitBrake`). Se guarda en el servidor: vale para todos los dispositivos.
private struct ClaudeLimitBrakeRow: View {
    let server: ClaudeEnginesModel.Server
    let model: ClaudeEnginesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Picker("Frenar encargos", selection: selection) {
                    ForEach(ClaudeLimitBrake.choices, id: \.self) { (brake: ClaudeLimitBrake) in
                        Text(brake.title).tag(ClaudeLimitBrake?.some(brake))
                    }
                }
                .disabled(server.brake == nil || server.savingBrake)
                if server.savingBrake { ProgressView().controlSize(.small) }
            }
            footnote
        }
    }

    @ViewBuilder
    private var footnote: some View {
        if let error = server.brakeError {
            Text(error).font(.caption).foregroundStyle(.orange)
        } else {
            Text("Con el uso de Claude de este servidor en ese porcentaje (ventana de 5 horas o semanal), los encargos nuevos esperan; los que ya trabajan siguen. «No frenar» los deja seguir hasta que Claude corte.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var selection: Binding<ClaudeLimitBrake?> {
        let id = server.id
        return Binding<ClaudeLimitBrake?>(get: { server.brake }, set: { (value: ClaudeLimitBrake?) in
            guard let value else { return }
            Task { await model.setBrake(value, for: id) }
        })
    }
}
