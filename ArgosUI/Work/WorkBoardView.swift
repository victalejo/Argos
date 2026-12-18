//
//  WorkBoardView.swift
//  ArgosUI
//
//  Las tareas de Argos 3.0 (Mac e iPhone/iPad): Hoy, Pendientes (por proyecto), un
//  proyecto y Hechas; crear, cerrar y abrir cada una. Las mismas tareas en todos los
//  dispositivos: vienen del log de trabajo de los servidores (`WorkLogStore`).
//

import SwiftUI

struct WorkBoardView: View {
    let store: WorkLogStore
    let projects: [WorkTask.ProjectRef]
    /// Servidores para el asistente del central (se leen al abrirlo).
    let hubCandidates: () -> [WorkHubCandidate]
    /// Vista pedida desde fuera (p. ej. «Tareas del proyecto» en el Mac); se aplica y se vacía.
    @Binding var filterRequest: WorkTaskFilter?
    @State private var filter: WorkTaskFilter
    @State private var creating = false
    @State private var settingUpHub: [WorkHubCandidate]?
    @State private var path: [ULID] = []

    init(store: WorkLogStore, projects: [WorkTask.ProjectRef], filter: WorkTaskFilter = .today,
         filterRequest: Binding<WorkTaskFilter?> = .constant(nil),
         hubCandidates: @escaping () -> [WorkHubCandidate]) {
        self.store = store
        self.projects = projects
        self.hubCandidates = hubCandidates
        _filterRequest = filterRequest
        _filter = State(initialValue: filter)
    }

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationTitle(Text("Tareas"))
                .navigationDestination(for: ULID.self) { id in
                    WorkTaskDetailView(store: store, taskID: id, projects: projects)
                }
                .toolbar { toolbar }
                .safeAreaInset(edge: .top, spacing: 0) { header }
        }
        .onChange(of: filterRequest, initial: true) { (_: WorkTaskFilter?, request: WorkTaskFilter?) in
            guard let request else { return }
            filter = request
            path = []
            filterRequest = nil
        }
        .sheet(isPresented: hubSheetBinding) {
            WorkHubSetupView(candidates: settingUpHub ?? [])
        }
        .sheet(isPresented: $creating) {
            WorkTaskEditor(form: WorkTaskForm(projectID: filterProjectID), isNew: true, projects: projects) { form in
                store.create(form.draft(projects: projects))
            }
        }
    }

    private var hubSheetBinding: Binding<Bool> {
        Binding<Bool>(get: { settingUpHub != nil }, set: { if !$0 { settingUpHub = nil } })
    }

    private func openHubSetup() {
        settingUpHub = hubCandidates()
    }

    private var filterProjectID: UUID? {
        if case .project(let id) = filter { return id }
        return nil
    }

    private var header: some View {
        VStack(spacing: 8) {
            WorkFilterBar(filter: $filter, projects: projects)
            WorkSyncNotice(store: store, onSetUpHub: openHubSetup)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button { creating = true } label: { Label("Nueva tarea", systemImage: "plus") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Configurar central…", action: openHubSetup)
        }
    }

    @ViewBuilder
    private var list: some View {
        let tasks = WorkTaskListing.tasks(store.tasks, filter: filter)
        if tasks.isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: "checklist", description: Text(emptyMessage))
        } else if filter == .open {
            List {
                ForEach(WorkTaskListing.groups(tasks)) { group in
                    Section(group.project?.name ?? String(localized: "Sin proyecto")) {
                        rows(group.tasks, showsProject: false)
                    }
                }
            }
        } else {
            List { rows(tasks, showsProject: filterProjectID == nil) }
        }
    }

    private func rows(_ tasks: [WorkTask], showsProject: Bool) -> some View {
        ForEach(tasks, id: \.id) { task in
            NavigationLink(value: task.id) {
                WorkTaskRow(task: task, showsProject: showsProject) { toggle(task) }
            }
        }
    }

    private func toggle(_ task: WorkTask) {
        store.setState(task.state.isOpen ? .done : .pending, of: task)
    }

    private var emptyTitle: LocalizedStringKey {
        switch filter {
        case .today: return "Nada para hoy"
        case .open, .project: return "Sin tareas pendientes"
        case .done: return "Aún no hay tareas hechas"
        }
    }

    private var emptyMessage: LocalizedStringKey {
        switch filter {
        case .today: return "Aquí aparecen las tareas que vencen hoy o ya vencieron, y las que están en marcha."
        case .open, .project: return "Crea una con el botón +. Se verá en todos tus dispositivos."
        case .done: return "Las tareas que cierres quedarán aquí."
        }
    }
}

/// Hoy · Pendientes · Hechas, y el menú de proyectos.
private struct WorkFilterBar: View {
    @Binding var filter: WorkTaskFilter
    let projects: [WorkTask.ProjectRef]

    var body: some View {
        HStack {
            Picker("Vista", selection: kindBinding) {
                Text("Hoy").tag(0)
                Text("Pendientes").tag(1)
                Text("Proyecto").tag(2)
                Text("Hechas").tag(3)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if case .project = filter { projectMenu }
        }
    }

    private var kindBinding: Binding<Int> {
        Binding<Int>(
            get: {
                switch filter {
                case .today: return 0
                case .open: return 1
                case .project: return 2
                case .done: return 3
                }
            },
            set: { kind in
                switch kind {
                case 0: filter = .today
                case 1: filter = .open
                case 2: filter = projects.first.map { .project($0.id) } ?? .open
                default: filter = .done
                }
            }
        )
    }

    private var projectMenu: some View {
        Picker("Proyecto", selection: projectBinding) {
            ForEach(projects, id: \.id) { project in
                Text(project.name).tag(project.id)
            }
        }
        .labelsHidden()
        .fixedSize()
    }

    private var projectBinding: Binding<UUID> {
        Binding<UUID>(
            get: {
                if case .project(let id) = filter { return id }
                return projects.first?.id ?? UUID()
            },
            set: { filter = .project($0) }
        )
    }
}

/// Avisos de sincronización: lo que falta por entregar, fallos y el central sin configurar.
private struct WorkSyncNotice: View {
    let store: WorkLogStore
    let onSetUpHub: () -> Void

    var body: some View {
        if let error = store.lastError {
            notice(Text(error), symbol: "exclamationmark.triangle.fill", color: .orange)
        } else if let failure = store.statuses.values.compactMap(\.syncError).first {
            notice(Text("El central no responde: \(failure)"), symbol: "icloud.slash", color: .orange)
        } else if store.unsentCount > 0 {
            notice(Text("\(store.unsentCount) cambios esperan a un servidor"), symbol: "clock.arrow.circlepath", color: .secondary)
        } else if !store.statuses.isEmpty && !store.hasHub {
            HStack {
                notice(Text("Sin central: cada servidor guarda solo lo que se escribió en él."), symbol: "info.circle", color: .secondary)
                Button("Configurar…", action: onSetUpHub).font(.caption)
            }
        }
    }

    private func notice(_ text: Text, symbol: String, color: Color) -> some View {
        Label { text.fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol) }
            .font(.caption)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
