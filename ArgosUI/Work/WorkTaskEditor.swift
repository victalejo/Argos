//
//  WorkTaskEditor.swift
//  ArgosUI
//
//  Formulario para crear o editar una tarea (Mac e iPhone/iPad). El estado y su paso a
//  borrador viven en `WorkTaskForm` (ArgosCore); aquí solo está la presentación.
//

import SwiftUI

struct WorkTaskEditor: View {
    let isNew: Bool
    let projects: [WorkTask.ProjectRef]
    let onSave: (WorkTaskForm) -> Void
    @State private var form: WorkTaskForm
    @Environment(\.dismiss) private var dismiss

    init(form: WorkTaskForm, isNew: Bool, projects: [WorkTask.ProjectRef], onSave: @escaping (WorkTaskForm) -> Void) {
        _form = State(initialValue: form)
        self.isNew = isNew
        self.projects = projects
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                basics
                WorkTaskScheduleSection(form: $form)
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? Text("Nueva tarea") : Text("Editar tarea"))
            .toolbar { toolbar }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    private var basics: some View {
        Section {
            TextField("Título", text: $form.title)
            TextField("Notas", text: $form.notes, axis: .vertical)
                .lineLimit(3...8)
            Picker("Proyecto", selection: $form.projectID) {
                Text("Sin proyecto").tag(UUID?.none)
                ForEach(projects, id: \.id) { project in
                    Text(project.name).tag(UUID?.some(project.id))
                }
            }
            Picker("Prioridad", selection: $form.priority) {
                Text("Normal").tag(WorkTask.Priority?.none)
                Text("Alta").tag(WorkTask.Priority?.some(.high))
                Text("Baja").tag(WorkTask.Priority?.some(.low))
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancelar") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(isNew ? "Crear" : "Guardar") {
                onSave(form)
                dismiss()
            }
            .disabled(!form.canSave)
        }
    }
}

/// Fecha, hora y repetición.
private struct WorkTaskScheduleSection: View {
    @Binding var form: WorkTaskForm

    var body: some View {
        Section {
            Toggle("Fecha límite", isOn: $form.hasDue)
            if form.hasDue {
                DatePicker("Día", selection: $form.dueDate, displayedComponents: .date)
                Toggle("A una hora", isOn: $form.hasTime)
                if form.hasTime {
                    DatePicker("Hora", selection: $form.dueDate, displayedComponents: .hourAndMinute)
                }
            }
            Picker("Repetir", selection: $form.repeatRule) {
                Text("No se repite").tag(WorkTaskForm.Repeat.none)
                Text("Cada día").tag(WorkTaskForm.Repeat.daily)
                Text("Cada semana").tag(WorkTaskForm.Repeat.weekly)
                Text("Cada mes").tag(WorkTaskForm.Repeat.monthly)
            }
            repeatDetails
        } footer: {
            if form.repeatRule != .none {
                Text("Al marcarla como hecha se crea la siguiente.")
            }
        }
        // Las fechas de las tareas van en hora de Colombia (`WorkCalendar.zone`).
        .environment(\.timeZone, WorkCalendar.zone)
    }

    @ViewBuilder
    private var repeatDetails: some View {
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
