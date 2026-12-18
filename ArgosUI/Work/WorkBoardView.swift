//
//  WorkBoardView.swift
//  ArgosUI
//
//  Las tareas de Argos 3.0 (Mac e iPhone/iPad): la Bandeja de propuestas y respuestas, Hoy, Pendientes
//  (por proyecto), un proyecto y Hechas; crear, cerrar y abrir cada una. Las mismas tareas
//  en todos los dispositivos: vienen del log de trabajo de los servidores (`WorkLogStore`).
//

import SwiftUI

struct WorkBoardView: View {
    let store: WorkLogStore
    let projects: [WorkTask.ProjectRef]
    /// Servidores para el asistente del central (se leen al abrirlo).
    let hubCandidates: () -> [WorkHubCandidate]
    /// Servidor y conexión para lanzar una tarea con un agente (nil si no está en este dispositivo).
    let launcher: (WorkTask) -> WorkTaskLaunchTarget?
    /// Conexión con el central de la oficina, para enviar respuestas (nil si no está en este dispositivo).
    let replier: () -> (any WorkTransport)?
    /// Vista pedida desde fuera (p. ej. un aviso); se aplica y se vacía.
    @Binding var filterRequest: WorkTaskFilter?
    /// Detalle pedido desde fuera (un enlace de los avisos); se abre y se vacía.
    @Binding var openRequest: WorkBoardOpen?
    /// Con false la vista es fija (la elige la barra lateral o la pestaña): sin selector arriba.
    let showsFilterBar: Bool
    /// Con la vista fija, vistas entre las que se puede pasar con un selector corto
    /// (Pendientes · Hechas en el Mac; Hoy · Pendientes · Hechas en la pestaña Hoy del iPhone).
    let choices: [WorkTaskFilter]
    /// «Nueva tarea» pedida desde fuera (⌘N en el Mac); se abre el formulario y se vacía.
    @Binding var createRequest: Bool
    /// Ir a la Bandeja desde los avisos de arriba cuando la vista es fija (la Bandeja es otra vista).
    let onOpenInbox: (() -> Void)?
    /// Avisos de los servidores que salen en «Te necesita» de Hoy.
    let attention: [AttentionItem]
    let onOpenAttention: (AttentionItem) -> Void
    let onOpenOffice: (() -> Void)?
    @State private var filter: WorkTaskFilter
    @State private var creating = false
    @State private var settingUpHub: [WorkHubCandidate]?
    @State private var trustedDevices: [WorkHubCandidate]?
    @State private var path = NavigationPath()
    @State private var inboxFilter: WorkInboxFilter = .all
    @State private var pendingFilter = WorkPendingFilter()
    /// Mac: lo elegido en la Bandeja, que se ve al lado.
    @State private var inboxSelection: String?

    init(store: WorkLogStore, projects: [WorkTask.ProjectRef], filter: WorkTaskFilter = .today,
         filterRequest: Binding<WorkTaskFilter?> = .constant(nil),
         openRequest: Binding<WorkBoardOpen?> = .constant(nil),
         showsFilterBar: Bool = true,
         choices: [WorkTaskFilter] = [],
         createRequest: Binding<Bool> = .constant(false),
         onOpenInbox: (() -> Void)? = nil,
         attention: [AttentionItem] = [],
         onOpenAttention: @escaping (AttentionItem) -> Void = { _ in },
         onOpenOffice: (() -> Void)? = nil,
         hubCandidates: @escaping () -> [WorkHubCandidate],
         launcher: @escaping (WorkTask) -> WorkTaskLaunchTarget? = { _ in nil },
         replier: @escaping () -> (any WorkTransport)? = { nil }) {
        self.store = store
        self.projects = projects
        self.hubCandidates = hubCandidates
        self.launcher = launcher
        self.replier = replier
        _filterRequest = filterRequest
        _openRequest = openRequest
        self.showsFilterBar = showsFilterBar
        self.choices = choices
        _createRequest = createRequest
        self.onOpenInbox = onOpenInbox
        self.attention = attention
        self.onOpenAttention = onOpenAttention
        self.onOpenOffice = onOpenOffice
        _filter = State(initialValue: filter)
    }

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationTitle(title)
                .navigationDestination(for: ULID.self) { (id: ULID) in
                    taskDetail(id)
                }
                .navigationDestination(for: WorkLaunchRoute.self) { (route: WorkLaunchRoute) in
                    taskDetail(route.id, launch: true)
                }
                .navigationDestination(for: WorkProposalRoute.self) { (route: WorkProposalRoute) in
                    proposalDetail(route.id)
                }
                .navigationDestination(for: WorkReplyRoute.self) { (route: WorkReplyRoute) in
                    replyDetail(route.id)
                }
                .toolbar { toolbar }
                .safeAreaInset(edge: .top, spacing: 0) { if showsHeader { header } }
        }
        .onChange(of: createRequest, initial: true) { (_: Bool, requested: Bool) in
            guard requested else { return }
            creating = true
            createRequest = false
        }
        .onChange(of: filterRequest, initial: true) { (_: WorkTaskFilter?, request: WorkTaskFilter?) in
            guard let request else { return }
            filter = request
            path = NavigationPath()
            filterRequest = nil
        }
        .onChange(of: openRequest, initial: true) { (_: WorkBoardOpen?, request: WorkBoardOpen?) in
            guard let request else { return }
            open(request)
            openRequest = nil
        }
        .sheet(isPresented: hubSheetBinding) {
            WorkHubSetupView(candidates: settingUpHub ?? [])
        }
        .sheet(isPresented: trustedSheetBinding) {
            WorkTrustedDevicesView(candidates: trustedDevices ?? [])
        }
        .sheet(isPresented: $creating) {
            WorkTaskEditor(form: WorkTaskForm(projectID: filterProjectID), isNew: true, projects: projects,
                           onSaveAndLaunch: { (form: WorkTaskForm) in
                               if let id = store.create(form.draft(projects: projects)) { path.append(WorkLaunchRoute(id: id)) }
                           }) { form in
                store.create(form.draft(projects: projects))
            }
        }
    }

    /// Un enlace de los avisos: en la Bandeja del Mac se elige su fila (si sigue ahí); si no,
    /// se navega a su detalle.
    private func open(_ request: WorkBoardOpen) {
        path = NavigationPath()
        #if os(macOS)
        if filter == .inbox {
            inboxFilter = .all
            let ids = Set(WorkInboxEntry.open(store: store, attention: attention, filter: .all).map(\.id))
            if let match = request.inboxEntryIDs.first(where: { ids.contains($0) }) {
                inboxSelection = match
                return
            }
        }
        #endif
        switch request {
        case .proposal(let id): path.append(WorkProposalRoute(id: id))
        case .reply(let id): path.append(WorkReplyRoute(id: id))
        case .task(let id): path.append(id)
        }
    }

    /// Tras aceptar una propuesta: su detalle deja paso a la tarea.
    private func openTask(_ id: ULID, launch: Bool = false) {
        if !path.isEmpty { path.removeLast() }
        if launch { path.append(WorkLaunchRoute(id: id)) } else { path.append(id) }
    }

    // MARK: - Detalles (al navegar y, en el Mac, al lado de la Bandeja)

    private func taskDetail(_ id: ULID, launch: Bool = false) -> some View {
        WorkTaskDetailView(store: store, taskID: id, projects: projects, launcher: launcher,
                           launchOnAppear: launch, replier: replier)
    }

    private func proposalDetail(_ id: ULID) -> some View {
        WorkProposalDetailView(store: store, proposalID: id, projects: projects,
                               onAccepted: { (taskID: ULID) in openTask(taskID) },
                               onAcceptedLaunch: { (taskID: ULID) in openTask(taskID, launch: true) },
                               launcher: launcher)
    }

    private func replyDetail(_ id: ULID) -> some View {
        WorkReplyDetailView(store: store, taskID: id, replier: replier,
                            onOpenTask: { (taskID: ULID) in path.append(taskID) })
    }

    @ViewBuilder
    private var inbox: some View {
        #if os(macOS)
        WorkInboxSplit(store: store, attention: attention, filter: $inboxFilter, selection: $inboxSelection) { (entry: WorkInboxEntry) in
            inboxDetail(entry)
        }
        #else
        WorkInboxList(store: store, attention: attention, onOpenAttention: onOpenAttention, filter: $inboxFilter)
        #endif
    }

    @ViewBuilder
    private func inboxDetail(_ entry: WorkInboxEntry) -> some View {
        switch entry {
        case .attention(let item):
            WorkAttentionDetail(item: item) { onOpenAttention(item) }
        case .need(.proposal(let item)):
            proposalDetail(item.id)
        case .need(.reply(let item)), .drafting(let item):
            replyDetail(item.id)
        case .need(.blocked(let task)), .need(.review(let task)):
            taskDetail(task.id)
        case .resolved(let proposal):
            proposalDetail(proposal.id)
        }
    }

    private var hubSheetBinding: Binding<Bool> {
        Binding<Bool>(get: { settingUpHub != nil }, set: { if !$0 { settingUpHub = nil } })
    }

    private var trustedSheetBinding: Binding<Bool> {
        Binding<Bool>(get: { trustedDevices != nil }, set: { if !$0 { trustedDevices = nil } })
    }

    private func openHubSetup() {
        settingUpHub = hubCandidates()
    }

    private var filterProjectID: UUID? {
        if case .project(let id) = filter { return id }
        return nil
    }

    private var title: Text {
        guard !showsFilterBar else { return Text("Tareas") }
        switch filter {
        case .inbox: return Text("Bandeja")
        case .today: return Text("Hoy")
        case .open: return Text("Pendientes")
        case .done: return Text("Hechas")
        case .project(let id): return Text(projects.first { $0.id == id }?.name ?? String(localized: "Tareas"))
        }
    }

    /// Con la vista fija, la cabecera solo aparece si tiene algo que decir.
    private var showsHeader: Bool {
        showsFilterBar || showsChoices || showsInboxBanners || WorkSyncNotice.isVisible(store)
    }

    private var showsChoices: Bool {
        !showsFilterBar && choices.count > 1
    }

    /// Hoy ya enseña lo de la Bandeja en «Te necesita».
    private var showsInboxBanners: Bool {
        filter != .inbox && filter != .today && (!store.inbox.isEmpty || readyReplies > 0)
    }

    private func openInbox() {
        if let onOpenInbox { onOpenInbox() } else { filter = .inbox }
    }

    private var header: some View {
        VStack(spacing: 8) {
            if showsFilterBar {
                WorkFilterBar(filter: $filter, projects: projects)
            } else if showsChoices {
                WorkChoicePicker(filter: $filter, choices: choices)
            }
            if showsInboxBanners && !store.inbox.isEmpty {
                WorkInboxBanner(text: Text("\(store.inbox.count) propuestas esperan en la Bandeja"), symbol: "tray.full",
                                onOpen: openInbox)
            }
            if showsInboxBanners && readyReplies > 0 {
                WorkInboxBanner(text: Text("\(readyReplies) respuestas por enviar en la Bandeja"), symbol: "arrowshape.turn.up.left",
                                onOpen: openInbox)
            }
            WorkSyncNotice(store: store, onSetUpHub: openHubSetup)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        #if os(iOS)
        // Sin extenderse bajo la barra: taparía el título grande.
        .background(.bar, ignoresSafeAreaEdges: [])
        #else
        .background(.bar)
        #endif
    }

    /// Borradores que esperan al usuario (no los que Comunicación aún redacta).
    private var readyReplies: Int {
        store.replies.filter { (item: WorkReplyItem) -> Bool in item.reply.status == .drafted }.count
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            #if os(macOS)
            // En el Mac, ⌘N es del menú (abre la lista de tareas que toque y llega por `createRequest`).
            Button { creating = true } label: { Label("Nueva tarea", systemImage: "plus") }
                .help("Nueva tarea (⌘N)")
            #else
            Button { creating = true } label: { Label("Nueva tarea", systemImage: "plus") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            #endif
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Configurar central…", action: openHubSetup)
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Dispositivos que pueden lanzar…") { trustedDevices = hubCandidates() }
        }
    }

    @ViewBuilder
    private var list: some View {
        let tasks = WorkTaskListing.tasks(store.tasks, filter: filter)
        if filter == .inbox {
            inbox
        } else if filter == .today {
            WorkTodayView(store: store, attention: attention, onOpenAttention: onOpenAttention,
                          onOpenInbox: openInbox, onOpenOffice: onOpenOffice, onToggle: toggle)
        } else if filter == .open {
            WorkPendingView(store: store, projects: projects, filter: $pendingFilter,
                            onOpen: { (id: ULID) in path.append(id) }, onToggle: toggle)
        } else if tasks.isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: "checklist", description: Text(emptyMessage))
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
        case .inbox: return "La Bandeja está vacía"
        case .today: return "Nada para hoy"
        case .open, .project: return "Sin tareas pendientes"
        case .done: return "Aún no hay tareas hechas"
        }
    }

    private var emptyMessage: LocalizedStringKey {
        switch filter {
        case .inbox: return "Aquí llega lo que la oficina saca de tus chats y correos, y las respuestas por enviar. Nada se convierte en tarea ni se envía hasta que lo apruebas."
        case .today: return "Aquí aparecen las tareas que vencen hoy o ya vencieron, y las que están en marcha."
        case .open, .project: return "Crea una con el botón +. Se verá en todos tus dispositivos."
        case .done: return "Las tareas que cierres quedarán aquí."
        }
    }
}

/// Aviso de propuestas o respuestas por revisar, fuera de la Bandeja.
private struct WorkInboxBanner: View {
    let text: Text
    let symbol: String
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            Label { text } icon: { Image(systemName: symbol) }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.borderless)
    }
}

/// Bandeja · Hoy · Pendientes · Proyecto · Hechas, y el menú de proyectos.
private struct WorkFilterBar: View {
    @Binding var filter: WorkTaskFilter
    let projects: [WorkTask.ProjectRef]

    var body: some View {
        HStack {
            Picker("Vista", selection: kindBinding) {
                Text("Bandeja").tag(4)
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
                case .inbox: return 4
                }
            },
            set: { kind in
                switch kind {
                case 0: filter = .today
                case 1: filter = .open
                case 2: filter = projects.first.map { .project($0.id) } ?? .open
                case 4: filter = .inbox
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

/// Selector corto entre vistas fijas (p. ej. Pendientes · Hechas).
private struct WorkChoicePicker: View {
    @Binding var filter: WorkTaskFilter
    let choices: [WorkTaskFilter]

    var body: some View {
        Picker("Vista", selection: $filter) {
            ForEach(choices, id: \.self) { (choice: WorkTaskFilter) in
                Text(Self.title(choice)).tag(choice)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func title(_ filter: WorkTaskFilter) -> String {
        switch filter {
        case .inbox: return String(localized: "Bandeja")
        case .today: return String(localized: "Hoy")
        case .open: return String(localized: "Pendientes")
        case .done: return String(localized: "Hechas")
        case .project: return String(localized: "Proyecto")
        }
    }
}

/// Avisos de sincronización: lo que falta por entregar, fallos y el central sin configurar.
struct WorkSyncNotice: View {
    let store: WorkLogStore
    let onSetUpHub: () -> Void

    /// ¿Hay algo que avisar? (para no dejar una barra vacía).
    static func isVisible(_ store: WorkLogStore) -> Bool {
        store.lastError != nil || store.statuses.values.contains { $0.syncError != nil }
            || store.unsentCount > 0 || (!store.statuses.isEmpty && !store.hasHub)
    }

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
