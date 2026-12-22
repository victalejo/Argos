//
//  ClaudeEnginesView.swift
//  ArgosUI
//
//  «Motores» (Mac e iPhone/iPad, Argos 3.0 fases 6d y 5): el Doctor de los CLI de cada
//  servidor. Claude Code (sesión, «Probar», hooks y el freno de encargos por uso) y los demás
//  (Codex, OpenCode, Muse Code: versión, sesión, «Probar» y, en Codex, su aislamiento; Codex y
//  Muse, también su freno). En el
//  Mac, una pestaña por servidor y la tabla del diseño; en el iPhone, una sección por servidor.
//  La lógica está en `ClaudeEnginesModel`.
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
                    Text("Los trabajadores lanzan el binario oficial de cada motor con tu cuenta, en tus servidores.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "terminal")
            }
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sin teclado").font(.callout.weight(.semibold))
                    Text("«Probar» le hace al motor una pregunta corta en ese servidor, en una carpeta temporal: gasta muy poco de tu suscripción.")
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
            ForEach(AgentEngine.allCases.filter(\.measuresQuota), id: \.self) { (engine: AgentEngine) in
                ClaudeLimitBrakeRow(engine: engine, server: server, model: model)
            }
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
private struct EngineTestButton: View {
    let busy: Bool
    let enabled: Bool
    let help: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        if busy {
            ProgressView().controlSize(.small)
        } else {
            Button("Probar", action: action)
                .controlSize(.small)
                .disabled(!enabled)
                .help(help)
        }
    }
}

/// «Probar» de Claude Code.
private struct ClaudeEngineTestButton: View {
    let server: ClaudeEnginesModel.Server
    let model: ClaudeEnginesModel

    var body: some View {
        EngineTestButton(busy: server.testing || server.loading, enabled: canTest,
                         help: "Le hace a Claude una pregunta corta en este servidor") {
            Task { await model.test(server.id) }
        }
    }

    private var canTest: Bool {
        guard let status = server.status, server.error == nil else { return false }
        return status.installed && status.loggedIn != false
    }
}

/// «Probar» de un CLI.
private struct EngineCLITestButton: View {
    let cli: EngineCLI
    let server: ClaudeEnginesModel.Server
    let model: ClaudeEnginesModel

    var body: some View {
        EngineTestButton(busy: server.cliTesting.contains(cli) || server.loading, enabled: server.summary(for: cli).testable,
                         help: "Le hace a \(cli.title) una pregunta corta en este servidor") {
            Task { await model.test(cli, on: server.id) }
        }
    }
}

/// Lo que se copia para instalar un CLI que falta (solo los que tienen un instalador conocido).
private func installHint(_ cli: EngineCLI) -> String? {
    cli == .codex ? DoctorInstallHints.codexInstall : nil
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
            ForEach(EngineCLI.allCases, id: \.self) { (cli: EngineCLI) in
                engineRow(cli)
            }
        }
        .padding(.vertical, 4)
    }

    private func engineRow(_ cli: EngineCLI) -> some View {
        let summary = server.summary(for: cli)
        return GridRow {
            Label(cli.title, systemImage: cli.systemImage).font(.body.weight(.semibold))
            Text(summary.state).foregroundStyle(summary.stateTone.color)
            Text(summary.session)
            Text(summary.headless).foregroundStyle(summary.headlessTone.color)
            engineNotesCell(cli, summary: summary)
            EngineCLITestButton(cli: cli, server: server, model: model)
        }
    }

    private func engineNotesCell(_ cli: EngineCLI, summary: EngineCLISummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(server.enginesError ?? summary.notes)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if server.engines?[cli]?.installed == false, let hint = installHint(cli) {
                Text(hint).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
            ForEach(AgentEngine.allCases.filter(\.measuresQuota), id: \.self) { (engine: AgentEngine) in
                ClaudeLimitBrakeRow(engine: engine, server: server, model: model)
            }
            ForEach(EngineCLI.allCases, id: \.self) { (cli: EngineCLI) in
                EngineCLIMobileRows(cli: cli, server: server, model: model)
            }
        } header: {
            Text(server.name)
        }
    }
}

/// Un CLI que no es Claude en el iPhone: nombre, estado, sesión y notas.
private struct EngineCLIMobileRows: View {
    let cli: EngineCLI
    let server: ClaudeEnginesModel.Server
    let model: ClaudeEnginesModel

    var body: some View {
        let summary = server.summary(for: cli)
        HStack {
            Label(cli.title, systemImage: cli.systemImage).font(.body.weight(.semibold))
            Spacer()
            EngineCLITestButton(cli: cli, server: server, model: model)
        }
        LabeledContent("Estado") { Text(summary.state).foregroundStyle(summary.stateTone.color) }
        LabeledContent("Sesión", value: summary.session)
        LabeledContent("Sin teclado") { Text(summary.headless).foregroundStyle(summary.headlessTone.color) }
        notes(summary)
    }

    private func notes(_ summary: EngineCLISummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(server.enginesError ?? summary.notes).font(.footnote).foregroundStyle(.secondary)
            if server.engines?[cli]?.installed == false, let hint = installHint(cli) {
                Text(hint).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
    }
}
#endif

/// «Frenar encargos»: desde qué uso de un motor no se lanzan encargos nuevos con él en ese
/// servidor (`ClaudeLimitBrake`). Se guarda en el servidor: vale para todos los dispositivos.
private struct ClaudeLimitBrakeRow: View {
    let engine: AgentEngine
    let server: ClaudeEnginesModel.Server
    let model: ClaudeEnginesModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Picker(selection: selection) {
                    ForEach(ClaudeLimitBrake.choices, id: \.self) { (brake: ClaudeLimitBrake) in
                        Text(brake.title).tag(ClaudeLimitBrake?.some(brake))
                    }
                } label: {
                    Text("Frenar encargos de \(engine.title)")
                }
                .disabled(server.brakes[engine] == nil || server.savingBrake != nil)
                if server.savingBrake == engine { ProgressView().controlSize(.small) }
            }
            footnote
        }
    }

    @ViewBuilder
    private var footnote: some View {
        if let error = server.brakeError {
            if engine == .claude { Text(error).font(.caption).foregroundStyle(.orange) }
        } else if engine == .claude {
            caption("Con el uso de Claude de este servidor en ese porcentaje (ventana de 5 horas o semanal), los encargos nuevos esperan; los que ya trabajan siguen. «No frenar» los deja seguir hasta que Claude corte.")
        } else if engine == .muse {
            caption("Con el uso de Muse Code en ese porcentaje (las ventanas de tu cuenta de Meta), sus encargos nuevos esperan y los automáticos van a otro motor. «No frenar» los deja seguir hasta que Muse corte.")
        } else {
            caption("Con el uso de Codex en ese porcentaje (las ventanas de su plan), sus encargos nuevos esperan y los automáticos van a otro motor. «No frenar» los deja seguir hasta que Codex corte.")
        }
    }

    private func caption(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var selection: Binding<ClaudeLimitBrake?> {
        let id = server.id
        let engine = engine
        return Binding<ClaudeLimitBrake?>(get: { server.brakes[engine] }, set: { (value: ClaudeLimitBrake?) in
            guard let value else { return }
            Task { await model.setBrake(value, engine: engine, for: id) }
        })
    }
}
