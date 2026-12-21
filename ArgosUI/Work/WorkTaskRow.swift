//
//  WorkTaskRow.swift
//  ArgosUI
//
//  Una tarea en una lista (Mac e iPhone/iPad): marcar como hecha, título, proyecto, fecha
//  (en rojo si venció), prioridad, repetición y, si está bloqueada, el motivo.
//

import SwiftUI

struct WorkTaskRow: View {
    let task: WorkTask
    var showsProject = true
    let onToggle: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            toggle
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .strikethrough(!task.state.isOpen)
                    .foregroundStyle(task.state.isOpen ? .primary : .secondary)
                    .lineLimit(2)
                details
                if let reason = task.blockedReason {
                    Label(WorkRunStyle.blockedReason(reason), systemImage: "hand.raised.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private var toggle: some View {
        Button(action: onToggle) {
            Image(systemName: WorkTaskStyle.symbol(for: task.state))
                .font(.title3)
                .foregroundStyle(WorkTaskStyle.color(for: task.state))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(task.state.isOpen ? Text("Marcar como hecha") : Text("Reabrir"))
    }

    @ViewBuilder
    private var details: some View {
        let parts = WorkTaskStyle.detailParts(task, showsProject: showsProject)
        if !parts.isEmpty {
            HStack(spacing: 8) {
                ForEach(parts) { part in
                    Label(part.text, systemImage: part.symbol)
                        .foregroundStyle(part.isAlert ? Color.red : Color.secondary)
                }
            }
            .font(.caption)
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
        }
    }
}

/// Textos y colores de las tareas, comunes a las vistas.
enum WorkTaskStyle {

    struct Part: Identifiable {
        let id: String
        let text: String
        let symbol: String
        var isAlert = false
    }

    static func symbol(for state: WorkTask.State) -> String {
        switch state {
        case .pending: return "circle"
        case .running: return "circle.dotted.circle"
        case .blocked: return "exclamationmark.circle"
        case .review: return "eye.circle"
        case .done: return "checkmark.circle.fill"
        case .dropped: return "xmark.circle"
        }
    }

    static func color(for state: WorkTask.State) -> Color {
        switch state {
        case .pending: return .secondary
        case .running: return .blue
        case .blocked: return .orange
        case .review: return .purple
        case .done: return .green
        case .dropped: return .secondary
        }
    }

    static func stateName(_ state: WorkTask.State) -> String {
        switch state {
        case .pending: return String(localized: "Pendiente")
        case .running: return String(localized: "En marcha")
        case .blocked: return String(localized: "Bloqueada")
        case .review: return String(localized: "Por revisar")
        case .done: return String(localized: "Hecha")
        case .dropped: return String(localized: "Descartada")
        }
    }

    static func priorityName(_ priority: WorkTask.Priority) -> String {
        switch priority {
        case .high: return String(localized: "Alta")
        case .normal: return String(localized: "Normal")
        case .low: return String(localized: "Baja")
        }
    }

    static func detailParts(_ task: WorkTask, showsProject: Bool, now: Date = Date()) -> [Part] {
        var parts: [Part] = []
        if showsProject, let project = task.project {
            parts.append(Part(id: "project", text: project.name, symbol: "folder"))
        }
        if let due = task.due, let label = dueLabel(due, now: now) {
            parts.append(Part(id: "due", text: label, symbol: "calendar", isAlert: WorkTaskListing.isOverdue(task, now: now)))
        }
        if task.priority == .high {
            parts.append(Part(id: "priority", text: priorityName(.high), symbol: "flag.fill", isAlert: true))
        }
        if let recurrence = task.recurrence {
            parts.append(Part(id: "repeat", text: repeatLabel(recurrence), symbol: "repeat"))
        }
        if !task.comments.isEmpty {
            parts.append(Part(id: "comments", text: String(task.comments.count), symbol: "text.bubble"))
        }
        return parts
    }

    /// «Hoy 17:00», «Mañana», «20 dic», en hora de Colombia (`WorkCalendar.zone`).
    static func dueLabel(_ due: WorkTask.Due, now: Date = Date()) -> String? {
        guard let deadline = WorkCalendar.deadline(of: due) else { return nil }
        let calendar = WorkCalendar.calendar
        let time = due.time == nil ? nil : deadline.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: WorkCalendar.zone))
        let day: String
        if calendar.isDate(deadline, inSameDayAs: now) {
            day = String(localized: "Hoy")
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(deadline, inSameDayAs: tomorrow) {
            day = String(localized: "Mañana")
        } else {
            day = deadline.formatted(Date.FormatStyle(timeZone: WorkCalendar.zone).day().month(.abbreviated))
        }
        guard let time else { return day }
        return String(localized: "\(day), \(time)")
    }

    /// «WhatsApp», «Gmail», «Repetición»: el nombre del origen de una tarea o propuesta.
    static func channelName(_ kind: String) -> String {
        switch kind {
        case "whatsapp": return "WhatsApp"
        case "gmail": return "Gmail"
        case "meet": return String(localized: "Reunión")
        case "recurrence": return String(localized: "Repetición")
        case "agent": return String(localized: "Agente")
        default: return kind
        }
    }

    /// «WhatsApp · Equipo, de Lina», «Gmail», «Repetición».
    static func sourceLabel(_ source: WorkTask.Source) -> String {
        let kind = channelName(source.kind)
        let base = source.chat.map { "\(kind) · \($0)" } ?? kind
        guard let from = source.from else { return base }
        return String(localized: "\(base), de \(from)")
    }

    /// «Cada día», «Cada semana: lun, jue», «Cada mes, el 15».
    static func repeatLabel(_ recurrence: WorkRecurrence) -> String {
        switch recurrence.rule {
        case .daily:
            return String(localized: "Cada día")
        case .weekly(let days):
            let symbols = Calendar.current.shortWeekdaySymbols
            let names = days.sorted().compactMap { $0 >= 1 && $0 <= symbols.count ? symbols[$0 - 1] : nil }
            return String(localized: "Cada semana: \(names.joined(separator: ", "))")
        case .monthly(let day):
            return String(localized: "Cada mes, el \(day)")
        }
    }
}
