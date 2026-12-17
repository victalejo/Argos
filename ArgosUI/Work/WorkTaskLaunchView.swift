//
//  WorkTaskLaunchView.swift
//  ArgosUI
//
//  Lanzar una tarea con un agente y ver sus ejecuciones (Mac e iPhone/iPad). El agente trabaja
//  en el servidor del proyecto, en su propia rama, aunque cierres la app.
//

import SwiftUI

/// Hoja «Lanzar con agente»: modelo y si sube a main tras el revisor.
struct WorkTaskLaunchSheet: View {
    @State private var model: WorkTaskLaunchModel
    @Environment(\.dismiss) private var dismiss

    init(target: WorkTaskLaunchTarget, store: WorkLogStore) {
        _model = State(initialValue: WorkTaskLaunchModel(target: target, store: store))
    }

    var body: some View {
        NavigationStack {
            form
                .navigationTitle("Lanzar con agente")
                .toolbar { toolbar }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 420)
        #endif
    }

    private var form: some View {
        Form {
            Section {
                Text(model.task.title).font(.headline)
                if let project = model.task.project {
                    LabeledContent("Proyecto", value: project.name)
                }
                LabeledContent("Servidor", value: model.target.node)
            } footer: {
                Text("Claude trabaja en el servidor, en un worktree y una rama propios, aunque cierres la app. Al terminar hace commit y escribe un resumen.")
            }
            Section {
                ClaudeTaskModelPicker(choice: $model.options.modelChoice)
                Toggle("Subir a main si el revisor lo aprueba", isOn: $model.options.push)
            } footer: {
                Text("Si el agente dice que la terminó y lo comprobó, la tarea queda hecha; si tiene dudas, queda por revisar.")
            }
            if let error = model.error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancelar") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            if model.launching {
                ProgressView()
            } else {
                Button("Lanzar") {
                    Task { if await model.launch() { dismiss() } }
                }
            }
        }
    }
}

/// Ejecuciones de la tarea, de la más reciente a la más antigua.
struct WorkTaskRunsSection: View {
    let runs: [WorkRun]

    var body: some View {
        if !runs.isEmpty {
            Section("Ejecuciones") {
                ForEach(runs.reversed()) { (run: WorkRun) in
                    WorkTaskRunRow(run: run)
                }
            }
        }
    }
}

private struct WorkTaskRunRow: View {
    let run: WorkRun

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(WorkRunStyle.status(run), systemImage: WorkRunStyle.symbol(run))
                .foregroundStyle(WorkRunStyle.color(run))
            Text(WorkRunStyle.details(run))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let summary = run.summary {
                Text(summary).textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Textos de una ejecución.
enum WorkRunStyle {

    static func status(_ run: WorkRun) -> String {
        switch run.phase {
        case .requested: return run.node.isEmpty ? String(localized: "En cola") : String(localized: "En cola en \(run.node)")
        case .running: return run.node.isEmpty ? String(localized: "Trabajando") : String(localized: "Trabajando en \(run.node)")
        case .finished: return finished(run)
        }
    }

    private static func finished(_ run: WorkRun) -> String {
        switch run.outcome {
        case .done?:
            switch run.verdict {
            case .complete?: return String(localized: "Terminada y comprobada")
            case .doubts?: return String(localized: "Terminada con dudas")
            case nil: return String(localized: "Terminada sin decir si la comprobó")
            }
        case .failed?: return String(localized: "Falló")
        case .paused?:
            if run.reason == "review" { return String(localized: "Frenada por el revisor") }
            return String(localized: "En pausa")
        case .cancelled?: return String(localized: "Cancelada")
        case nil: return String(localized: "Terminada")
        }
    }

    static func symbol(_ run: WorkRun) -> String {
        switch run.phase {
        case .requested: return "clock"
        case .running: return "gearshape.2"
        case .finished:
            if run.outcome == .done && run.verdict == .complete { return "checkmark.seal" }
            return run.outcome == .done ? "eye" : "exclamationmark.triangle"
        }
    }

    static func color(_ run: WorkRun) -> Color {
        switch run.phase {
        case .requested, .running: return .blue
        case .finished:
            if run.outcome == .done && run.verdict == .complete { return .green }
            return run.outcome == .done ? .purple : .orange
        }
    }

    /// «16 dic, 18:20 · rama argos/encargo-… · subida a main».
    static func details(_ run: WorkRun) -> String {
        var parts = [run.requestedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: WorkCalendar.zone))]
        if let branch = run.branch { parts.append(String(localized: "rama \(branch)")) }
        if run.pushed {
            parts.append(String(localized: "subida a main"))
        } else if !run.changes {
            parts.append(String(localized: "sin cambios"))
        } else if run.push && run.phase != .finished {
            parts.append(String(localized: "subirá a main si el revisor lo aprueba"))
        }
        if let reason = run.reason, run.outcome != .done { parts.append(reason) }
        return parts.joined(separator: " · ")
    }
}
