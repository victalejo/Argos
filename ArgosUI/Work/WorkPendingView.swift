//
//  WorkPendingView.swift
//  ArgosUI
//
//  Pendientes: todo lo abierto en Vencidas · Hoy · Próximas · Sin fecha, con búsqueda y filtros
//  por proyecto, servidor, origen y quién. En el Mac, una tabla (doble clic o ↵ abre la tarea);
//  en el iPhone/iPad, una lista.
//

import SwiftUI

struct WorkPendingView: View {
    let store: WorkLogStore
    let projects: [WorkTask.ProjectRef]
    @Binding var filter: WorkPendingFilter
    let onOpen: (ULID) -> Void
    let onToggle: (WorkTask) -> Void

    #if os(macOS)
    @State private var selection: Set<ULID> = []
    #endif

    var body: some View {
        let sections = WorkPendingListing.sections(store.tasks, filter: filter)
        content(sections)
            .safeAreaInset(edge: .top, spacing: 0) {
                WorkPendingFilterBar(store: store, projects: projects, filter: $filter)
            }
    }

    @ViewBuilder
    private func content(_ sections: [WorkPendingSection]) -> some View {
        if sections.isEmpty {
            empty
        } else {
            #if os(macOS)
            table(sections)
            #else
            list(sections)
            #endif
        }
    }

    @ViewBuilder
    private var empty: some View {
        if filter.isEmpty {
            ContentUnavailableView("Sin tareas pendientes", systemImage: "checklist",
                                   description: Text("Crea una con el botón +. Se verá en todos tus dispositivos."))
        } else {
            ContentUnavailableView {
                Label("Nada coincide con los filtros", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("Quitar filtros") { filter = WorkPendingFilter() }
            }
        }
    }

    static func header(_ section: WorkPendingSection) -> String {
        let count = section.tasks.count
        switch section.kind {
        case .overdue: return String(localized: "Vencidas · \(count)")
        case .today: return String(localized: "Hoy · \(count)")
        case .upcoming: return String(localized: "Próximas · \(count)")
        case .undated: return String(localized: "Sin fecha · \(count)")
        }
    }

    #if os(macOS)
    private func table(_ sections: [WorkPendingSection]) -> some View {
        Table(of: WorkTask.self, selection: $selection) {
            TableColumn("Tarea") { (task: WorkTask) in
                WorkPendingTitleCell(task: task) { onToggle(task) }
            }
            .width(min: 220, ideal: 360)
            TableColumn("Proyecto") { (task: WorkTask) in
                Text(task.project?.name ?? "—").foregroundStyle(task.project == nil ? .secondary : .primary)
            }
            .width(min: 90, ideal: 140)
            TableColumn("Quién") { (task: WorkTask) in
                WorkAssigneeCell(task: task)
            }
            .width(min: 80, ideal: 100)
            TableColumn("Origen") { (task: WorkTask) in
                Text(WorkPendingStyle.origin(task)).foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 150)
            TableColumn("Fecha") { (task: WorkTask) in
                WorkDueCell(task: task)
            }
            .width(min: 70, ideal: 100)
        } rows: {
            ForEach(sections) { (section: WorkPendingSection) in
                Section(Self.header(section)) {
                    ForEach(section.tasks) { (task: WorkTask) in
                        TableRow(task)
                    }
                }
            }
        }
        .contextMenu(forSelectionType: ULID.self) { (ids: Set<ULID>) in
            if ids.count == 1, let id = ids.first {
                Button("Abrir") { onOpen(id) }
            }
        } primaryAction: { (ids: Set<ULID>) in
            if let id = ids.first { onOpen(id) }
        }
    }
    #else
    private func list(_ sections: [WorkPendingSection]) -> some View {
        List {
            ForEach(sections) { (section: WorkPendingSection) in
                Section(Self.header(section)) {
                    ForEach(section.tasks) { (task: WorkTask) in
                        NavigationLink(value: task.id) {
                            WorkTaskRow(task: task, showsProject: true) { onToggle(task) }
                        }
                    }
                }
            }
        }
    }
    #endif
}

/// Cuántas hay, la búsqueda y los filtros.
private struct WorkPendingFilterBar: View {
    let store: WorkLogStore
    let projects: [WorkTask.ProjectRef]
    @Binding var filter: WorkPendingFilter

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(scopeText)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                search
                #if os(macOS)
                menus
                #endif
            }
            #if !os(macOS)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { menus }
            }
            #endif
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        #if os(iOS)
        .background(.bar, ignoresSafeAreaEdges: [])
        #else
        .background(.bar)
        #endif
    }

    private var scopeText: String {
        let scope = WorkPendingListing.scope(store.tasks)
        return String(localized: "Abiertas: \(scope.tasks) · Proyectos: \(scope.projects) · Servidores: \(scope.nodes)")
    }

    private var search: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Buscar", text: $filter.text)
                .textFieldStyle(.plain)
            if !filter.text.isEmpty {
                Button { filter.text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Borrar búsqueda"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
        .frame(maxWidth: 260)
    }

    @ViewBuilder
    private var menus: some View {
        projectMenu
        nodeMenu
        originMenu
        assigneeMenu
        if !filter.isEmpty {
            Button("Quitar filtros") { filter = WorkPendingFilter() }
                .buttonStyle(.borderless)
        }
    }

    private var projectMenu: some View {
        Menu {
            Picker("Proyecto", selection: $filter.projectID) {
                Text("Todos").tag(UUID?.none)
                ForEach(projects, id: \.id) { (project: WorkTask.ProjectRef) in
                    Text(project.name).tag(UUID?.some(project.id))
                }
            }
            .pickerStyle(.inline)
        } label: {
            let name = projects.first { $0.id == filter.projectID }?.name ?? String(localized: "todos")
            Text("Proyecto: \(name)")
        }
        .fixedSize()
    }

    private var nodeMenu: some View {
        Menu {
            Picker("Servidor", selection: $filter.node) {
                Text("Todos").tag(String?.none)
                ForEach(WorkPendingListing.nodes(store.tasks), id: \.self) { (node: String) in
                    Text(node).tag(String?.some(node))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text("Servidor: \(filter.node ?? String(localized: "todos"))")
        }
        .fixedSize()
    }

    private var originMenu: some View {
        Menu {
            Picker("Origen", selection: $filter.origin) {
                Text("Todos").tag(WorkPendingFilter.Origin?.none)
                ForEach(WorkPendingFilter.Origin.allCases) { (origin: WorkPendingFilter.Origin) in
                    Text(WorkPendingStyle.originName(origin)).tag(WorkPendingFilter.Origin?.some(origin))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text("Origen: \(filter.origin.map(WorkPendingStyle.originName) ?? String(localized: "todos"))")
        }
        .fixedSize()
    }

    private var assigneeMenu: some View {
        Menu {
            Picker("Quién", selection: $filter.assignee) {
                Text("Cualquiera").tag(WorkTask.Assignee?.none)
                Text("Yo").tag(WorkTask.Assignee?.some(.me))
                Text("Un agente").tag(WorkTask.Assignee?.some(.agent))
            }
            .pickerStyle(.inline)
        } label: {
            Text("Quién: \(WorkPendingStyle.assigneeName(filter.assignee))")
        }
        .fixedSize()
    }
}

/// Textos de Pendientes.
enum WorkPendingStyle {

    static func originName(_ origin: WorkPendingFilter.Origin) -> String {
        switch origin {
        case .manual: return String(localized: "Manual")
        case .whatsapp: return "WhatsApp"
        case .gmail: return "Gmail"
        case .meet: return String(localized: "Reunión")
        case .agent: return String(localized: "Agente")
        case .recurrence: return String(localized: "Recurrente")
        }
    }

    static func assigneeName(_ assignee: WorkTask.Assignee?) -> String {
        switch assignee {
        case .me?: return String(localized: "yo")
        case .agent?: return String(localized: "un agente")
        case nil: return String(localized: "cualquiera")
        }
    }

    /// «WhatsApp · Laura», «Gmail · soporte», «Reunión · Seguimiento semanal», «Manual», «Recurrente».
    static func origin(_ task: WorkTask) -> String {
        let kind = WorkPendingFilter.originKind(of: task)
        let name = originName(kind)
        // De una reunión se dice cuál (su título), no quién la organizó.
        let detail = kind == .meet ? task.source?.chat ?? task.source?.from : task.source?.from ?? task.source?.chat
        guard kind == .whatsapp || kind == .gmail || kind == .meet, let detail else { return name }
        return "\(name) · \(detail)"
    }
}

#if os(macOS)
/// Marcar como hecha, el título y, si se repite, cada cuánto.
private struct WorkPendingTitleCell: View {
    let task: WorkTask
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggle) {
                Image(systemName: WorkTaskStyle.symbol(for: task.state))
                    .foregroundStyle(WorkTaskStyle.color(for: task.state))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Marcar como hecha"))
            Text(task.title).lineLimit(1)
            if let recurrence = task.recurrence {
                Text(WorkTaskStyle.repeatLabel(recurrence).lowercased())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// «Tú» o el agente que la hace.
private struct WorkAssigneeCell: View {
    let task: WorkTask

    var body: some View {
        HStack(spacing: 6) {
            switch task.assignee {
            case .me:
                Image(systemName: "person.crop.circle.fill").foregroundStyle(.secondary)
                Text("Tú")
            case .agent:
                let engine = task.runs.last?.engine ?? "claude"
                WorkEngineBadge(engine: engine).scaleEffect(0.75)
                Text(CodingAgent(rawValue: engine)?.displayName ?? engine)
            }
        }
        .lineLimit(1)
    }
}

/// La fecha, en rojo si venció.
private struct WorkDueCell: View {
    let task: WorkTask

    var body: some View {
        if let due = task.due, let label = WorkTaskStyle.dueLabel(due) {
            Text(label)
                .foregroundStyle(WorkTaskListing.isOverdue(task, now: Date()) ? Color.red : Color.primary)
                .lineLimit(1)
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }
}
#endif
