//
//  WorkTaskEditor.swift
//  ArgosUI
//
//  Crear o editar una tarea (Mac e iPhone/iPad): qué hay que hacer, en qué proyecto, quién la
//  hace, cuándo (sin fecha, una vez o se repite, en hora de Colombia) y, si la hace Claude y es
//  nueva, lanzarla al crearla. El estado y su paso a borrador viven en `WorkTaskForm` (ArgosCore).
//

import SwiftUI

struct WorkTaskEditor: View {
    let isNew: Bool
    let projects: [WorkTask.ProjectRef]
    let onSave: (WorkTaskForm) -> Void
    /// Crear y abrir la hoja de lanzar (solo al crear, si la hace Claude y tiene proyecto).
    let onSaveAndLaunch: ((WorkTaskForm) -> Void)?
    @State private var form: WorkTaskForm
    @State private var launchNow = true
    @Environment(\.dismiss) private var dismiss

    init(form: WorkTaskForm, isNew: Bool, projects: [WorkTask.ProjectRef],
         onSaveAndLaunch: ((WorkTaskForm) -> Void)? = nil,
         onSave: @escaping (WorkTaskForm) -> Void) {
        _form = State(initialValue: form)
        self.isNew = isNew
        self.projects = projects
        self.onSaveAndLaunch = onSaveAndLaunch
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                what
                how
                WorkTaskScheduleSection(form: $form)
                if canLaunchNow {
                    Section {
                        Toggle("Lanzarla al crearla", isOn: $launchNow)
                    } footer: {
                        Text("Al crearla se abre la hoja de lanzar: eliges cómo y la firmas con este dispositivo.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? Text("Nueva tarea") : Text("Editar tarea"))
            .toolbar { toolbar }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 560, idealHeight: 640)
        #endif
    }

    private var what: some View {
        Section("Qué hay que hacer") {
            TextField("Título", text: $form.title)
                .font(.title3)
            TextField("Notas", text: $form.notes, axis: .vertical)
                .lineLimit(3...8)
        }
    }

    private var how: some View {
        Section {
            Picker("Proyecto", selection: $form.projectID) {
                Text("Sin proyecto").tag(UUID?.none)
                ForEach(projects, id: \.id) { (project: WorkTask.ProjectRef) in
                    Text("\(project.name) · \(project.node)").tag(UUID?.some(project.id))
                }
            }
            Picker("La hace", selection: $form.assignee) {
                Text("Yo").tag(WorkTask.Assignee.me)
                Text("Claude Code").tag(WorkTask.Assignee.agent)
            }
            .pickerStyle(.segmented)
            Picker("Prioridad", selection: $form.priority) {
                Text("Normal").tag(WorkTask.Priority?.none)
                Text("Alta").tag(WorkTask.Priority?.some(.high))
                Text("Baja").tag(WorkTask.Priority?.some(.low))
            }
        } footer: {
            if form.assignee == .agent && form.projectID == nil {
                Text("Para que la haga Claude, elige un proyecto: trabaja en su carpeta del servidor.")
            }
        }
    }

    /// Nueva, la hace Claude, con proyecto y sin repetición (las repeticiones se lanzan con su confianza).
    private var canLaunchNow: Bool {
        isNew && onSaveAndLaunch != nil && form.assignee == .agent && form.projectID != nil && form.when != .repeating
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancelar") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(isNew ? "Crear tarea" : "Guardar") {
                if canLaunchNow && launchNow, let onSaveAndLaunch {
                    onSaveAndLaunch(form)
                } else {
                    onSave(form)
                }
                dismiss()
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!form.canSave)
        }
    }
}

/// Cuándo: sin fecha, un día (y hora) o una repetición, siempre en hora de Colombia.
private struct WorkTaskScheduleSection: View {
    @Binding var form: WorkTaskForm

    var body: some View {
        Section {
            Picker("Cuándo", selection: $form.when) {
                Text("Sin fecha").tag(WorkTaskForm.When.anytime)
                Text("Una vez").tag(WorkTaskForm.When.once)
                Text("Se repite").tag(WorkTaskForm.When.repeating)
            }
            .pickerStyle(.segmented)
            switch form.when {
            case .anytime:
                EmptyView()
            case .once:
                day
            case .repeating:
                repeating
            }
        } header: {
            Text("Cuándo")
        } footer: {
            Text(footer)
        }
        // Las fechas de las tareas van en hora de Colombia (`WorkCalendar.zone`).
        .environment(\.timeZone, WorkCalendar.zone)
    }

    @ViewBuilder
    private var day: some View {
        DatePicker(form.when == .repeating ? "Primera vez" : "Día", selection: $form.dueDate, displayedComponents: .date)
        Toggle("A una hora", isOn: $form.hasTime)
        if form.hasTime {
            DatePicker("Hora", selection: $form.dueDate, displayedComponents: .hourAndMinute)
        }
    }

    @ViewBuilder
    private var repeating: some View {
        Picker("Repetir", selection: $form.repeatRule) {
            Text("Cada día").tag(WorkTaskForm.Repeat.daily)
            Text("Cada semana").tag(WorkTaskForm.Repeat.weekly)
            Text("Cada mes").tag(WorkTaskForm.Repeat.monthly)
        }
        switch form.repeatRule {
        case .weekly:
            WeekdayPicker(selection: $form.weekdays)
        case .monthly:
            Stepper(value: $form.monthDay, in: 1...31) {
                Text("El día \(form.monthDay) de cada mes")
            }
        case .none, .daily:
            EmptyView()
        }
        Toggle("Empieza un día concreto", isOn: $form.hasDue)
        if form.hasDue {
            day
        }
    }

    private var footer: LocalizedStringKey {
        switch form.when {
        case .anytime: return "Sin fecha: la haces o la lanzas cuando quieras. Hora de Colombia."
        case .once: return "Hora de Colombia."
        case .repeating: return "Al marcarla como hecha se crea la siguiente. Sin hora, cada vez es a las 9:00. Hora de Colombia."
        }
    }
}

/// Días de la semana como botones (lun–dom según el calendario del usuario).
private struct WeekdayPicker: View {
    @Binding var selection: Set<Int>

    private var ordered: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { ($0 + first - 1) % 7 + 1 }
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ordered, id: \.self) { day in
                dayButton(day)
            }
        }
    }

    private func dayButton(_ day: Int) -> some View {
        let symbols = Calendar.current.veryShortWeekdaySymbols
        let isOn = selection.contains(day)
        return Button {
            if isOn { selection.remove(day) } else { selection.insert(day) }
        } label: {
            Text(symbols[day - 1])
                .frame(width: 28, height: 28)
                .background(Circle().fill(isOn ? Color.accentColor : Color.secondary.opacity(0.15)))
                .foregroundStyle(isOn ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(Calendar.current.weekdaySymbols[day - 1]))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
