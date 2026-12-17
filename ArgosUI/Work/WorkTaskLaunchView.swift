//
//  WorkTaskLaunchView.swift
//  ArgosUI
//
//  Lanzar una tarea con un agente y ver sus ejecuciones (Mac e iPhone/iPad). El agente trabaja
//  en el servidor del proyecto, en su propia rama, aunque cierres la app. «A una hora» la lanza
//  el propio servidor con una orden firmada por este dispositivo.
//

import SwiftUI

/// Hoja «Lanzar con agente»: cuándo, modelo y si sube a main tras el revisor.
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
            whenSection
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

    private var whenSection: some View {
        Section {
            Picker("Cuándo", selection: scheduledBinding) {
                Text("Ahora").tag(false)
                Text("A una hora").tag(true)
            }
            .pickerStyle(.segmented)
            if model.options.startAt != nil {
                DatePicker("Hora (Colombia)", selection: startBinding, in: Self.allowedRange(), displayedComponents: [.date, .hourAndMinute])
                    .environment(\.timeZone, WorkCalendar.zone)
            }
        } footer: {
            if model.options.startAt != nil {
                Text("El servidor la lanzará a esa hora aunque la app esté cerrada. Este dispositivo firma la orden y el servidor solo acepta firmas de los dispositivos registrados en él.")
            }
        }
    }

    private var scheduledBinding: Binding<Bool> {
        Binding<Bool>(
            get: { model.options.startAt != nil },
            set: { (scheduled: Bool) in model.options.startAt = scheduled ? Self.defaultStart() : nil }
        )
    }

    private var startBinding: Binding<Date> {
        Binding<Date>(
            get: { model.options.startAt ?? Self.defaultStart() },
            set: { (date: Date) in model.options.startAt = date }
        )
    }

    /// Dentro de una hora, en punto.
    private static func defaultStart(now: Date = Date()) -> Date {
        let next = now.addingTimeInterval(3600)
        return Date(timeIntervalSince1970: (next.timeIntervalSince1970 / 300).rounded(.up) * 300)
    }

    private static func allowedRange(now: Date = Date()) -> ClosedRange<Date> {
        now.addingTimeInterval(120)...now.addingTimeInterval(WorkLaunchOrder.maxAhead)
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
                Button(model.options.startAt == nil ? "Lanzar" : "Programar") {
                    Task { if await model.launch() { dismiss() } }
                }
            }
        }
    }
}

/// Ejecuciones de la tarea, de la más reciente a la más antigua.
struct WorkTaskRunsSection: View {
    let runs: [WorkRun]
    var onCancel: ((WorkRun) -> Void)? = nil

    var body: some View {
        if !runs.isEmpty {
            Section("Ejecuciones") {
                ForEach(runs.reversed()) { (run: WorkRun) in
                    WorkTaskRunRow(run: run, onCancel: onCancel)
                }
            }
        }
    }
}

private struct WorkTaskRunRow: View {
    let run: WorkRun
    let onCancel: ((WorkRun) -> Void)?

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
            if let onCancel, WorkRunStyle.isScheduled(run) {
                Button("Cancelar la ejecución programada", role: .destructive) { onCancel(run) }
                    .font(.caption)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Textos de una ejecución.
enum WorkRunStyle {

    /// Programada y aún sin lanzar: se puede cancelar.
    static func isScheduled(_ run: WorkRun) -> Bool {
        if case .at = run.launch { return run.phase == .requested && run.encargo.isEmpty }
        return false
    }

    static func status(_ run: WorkRun) -> String {
        switch run.phase {
        case .requested where run.encargo.isEmpty && run.launch != .now: return scheduled(run)
        case .requested: return run.node.isEmpty ? String(localized: "En cola") : String(localized: "En cola en \(run.node)")
        case .running: return run.node.isEmpty ? String(localized: "Trabajando") : String(localized: "Trabajando en \(run.node)")
        case .finished: return finished(run)
        }
    }

    private static func scheduled(_ run: WorkRun) -> String {
        guard case .at(let date) = run.launch else {
            return run.node.isEmpty ? String(localized: "Esperando al servidor") : String(localized: "Esperando a \(run.node)")
        }
        let when = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: WorkCalendar.zone))
        return run.node.isEmpty ? String(localized: "Programada para el \(when)") : String(localized: "Programada para el \(when) en \(run.node)")
    }

    /// Por qué el servidor no lanzó una orden firmada (`run.finished` «rejected»).
    static func rejection(_ code: String?) -> String {
        switch code {
        case "unsigned"?: return String(localized: "la firma no es válida")
        case "unknown-key"?: return String(localized: "este dispositivo no está registrado en el servidor")
        case "expired"?: return String(localized: "la orden caducó")
        case "bad-order"?: return String(localized: "la orden no es válida")
        case "no-template"?: return String(localized: "falta la plantilla del proyecto en el servidor")
        case "template-changed"?: return String(localized: "la plantilla del proyecto cambió")
        case "launch-failed"?: return String(localized: "el servidor no pudo crear el encargo")
        default: return code ?? String(localized: "motivo desconocido")
        }
    }

    /// El motivo de bloqueo tal cual o, si lo puso el servidor (`argos:<código>`), en palabras.
    static func blockedReason(_ raw: String) -> String {
        guard raw.hasPrefix("argos:") else { return raw }
        let reason: String = rejection(String(raw.dropFirst(6)))
        return String(localized: "No se lanzó: \(reason)")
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
        case .rejected?: return String(localized: "No se lanzó: \(rejection(run.reason))")
        case nil: return String(localized: "Terminada")
        }
    }

    static func symbol(_ run: WorkRun) -> String {
        switch run.phase {
        case .requested: return isScheduled(run) ? "calendar.badge.clock" : "clock"
        case .running: return "gearshape.2"
        case .finished:
            if run.outcome == .rejected { return "xmark.shield" }
            if run.outcome == .done && run.verdict == .complete { return "checkmark.seal" }
            return run.outcome == .done ? "eye" : "exclamationmark.triangle"
        }
    }

    static func color(_ run: WorkRun) -> Color {
        switch run.phase {
        case .requested, .running: return .blue
        case .finished:
            if run.outcome == .rejected { return .red }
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
        if let reason = run.reason, run.outcome != .done, run.outcome != .rejected { parts.append(reason) }
        return parts.joined(separator: " · ")
    }
}
