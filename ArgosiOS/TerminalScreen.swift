//
//  TerminalScreen.swift
//  ArgosiOS
//
//  Terminal en vivo de una sesión tmux. Arriba, las ventanas de la sesión como
//  pestañas (`TerminalWindowBar`: terminal o agente, menú «+»); debajo, una cabecera
//  con lo que corre y la carpeta, y el `TerminalView` de SwiftTerm con la barra de
//  teclas de Argos sobre el teclado (`TerminalKeyBar`). En el iPad, además, una
//  barra inferior (servidor · rama · agentes) y atajos de teclado físico (⌘T, ⌘W,
//  ⌘1…⌘9, ⌘⇧[ / ⌘⇧]).
//

import SwiftTerm
import SwiftUI

struct TerminalScreen: View {
    let server: Server
    let sessionName: String
    /// Carpeta del proyecto (`nil` en una sesión suelta): agentes, cabecera y rama.
    var projectPath: String?

    @Environment(ServerHub.self) private var hub
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage(TerminalAppearance.fontSizeKey) private var fontSize = Double(TerminalAppearance.defaultFontSize)
    @AppStorage(TerminalAppearance.optionAsMetaKey) private var optionAsMeta = false
    @State private var windows: [TmuxWindow] = []
    /// Lo crea `onAppear` (nunca `body`): crear el terminal abre una conexión, y hacerlo
    /// durante el render podría resucitar uno ya cerrado al salir de la pantalla.
    @State private var controller: TouchTerminalController?
    /// Agentes instalados en el servidor (`nil` mientras no se sabe).
    @State private var installedAgents: Set<CodingAgent>?
    /// Ventana pendiente de confirmar su cierre (corre algo en ella).
    @State private var closingWindow: TmuxWindow?
    @State private var workingPath: String?
    @State private var gitBranch: String?
    @State private var isPickingPhotos = false
    @State private var isPickingFiles = false
    @State private var isShowingText = false
    /// Ventana que se está renombrando y el nombre tecleado.
    @State private var renamingWindow: TmuxWindow?
    @State private var windowName = ""
    @State private var confirmingPaneClose = false
    /// Identifica esta vista como dueña del foco (ver `ServerHub.focusTerminal`).
    @State private var focusOwner = UUID()
    /// Buscar en el historial y copiar la última salida (se crea al aparecer).
    @State private var tools: TerminalTools?
    /// «Avísame cuando termine» (se crea al aparecer, como `tools`).
    @State private var watches: CommandWatchModel?

    /// Cada cuánto se releen las ventanas mientras el terminal está a la vista (para
    /// ver qué corre en cada una: agentes, shell ocioso…).
    private static let pollInterval: Duration = .seconds(4)
    /// Tope del espaciado de reintentos cuando el servidor no responde.
    private static let maxPollInterval: Duration = .seconds(60)

    private var service: any SSHServicing { hub.viewModel(for: server).service }

    // El cuerpo va en piezas pequeñas: con todo encadenado en una sola expresión, el
    // compilador de la CI (Swift 6.1) no llegaba a comprobar sus tipos a tiempo.
    var body: some View {
        lifecycle(navigationChrome(dialogs(styledContent)))
    }

    // MARK: - Piezas del cuerpo

    /// Pestañas de ventanas, cabecera, terminal y barra inferior (iPad).
    private var content: some View {
        VStack(spacing: 0) {
            if !windows.isEmpty {
                windowBar
                header
            }
            terminalArea
            if sizeClass == .regular && !windows.isEmpty {
                bottomBar
            }
        }
    }

    private var windowBar: some View {
        TerminalWindowBar(
            windows: windows,
            claudeActivity: claudeActivityByWindow,
            installedAgents: installedAgents,
            onSelect: select,
            onNew: newWindow,
            onNewAgent: newAgentWindow,
            onClose: { (window: TmuxWindow) in requestClose(index: window.index) },
            onRename: { (window: TmuxWindow) in
                windowName = window.name
                renamingWindow = window
            },
            onColor: setColor,
            isWatching: { (window: TmuxWindow) in watches?.isWatching(session: sessionName, window: window.index) ?? false },
            onWatch: toggleWatch,
            onWatchSettings: { watches?.isShowingSettings = true }
        )
    }

    @ViewBuilder
    private var terminalArea: some View {
        if let controller {
            TerminalHost(view: controller.terminalView)
                .id(ObjectIdentifier(controller))
                .overlay { statusOverlay(controller) }
                .overlay { toolsOverlay }
        } else {
            Color(white: 0.07)
        }
    }

    /// Fondo, atajos de teclado y acciones de entrada (fotos, archivos, texto).
    private var styledContent: some View {
        content
            .background(Color(white: 0.07))
            .background { keyboardShortcuts }
            .modifier(TerminalInputActions(
                controller: controller,
                isPickingPhotos: $isPickingPhotos,
                isPickingFiles: $isPickingFiles,
                isShowingText: $isShowingText
            ))
    }

    private var isClosingWindow: Binding<Bool> {
        Binding<Bool>(
            get: { closingWindow != nil },
            set: { (shown: Bool) in if !shown { closingWindow = nil } }
        )
    }

    private var isRenamingWindow: Binding<Bool> {
        Binding<Bool>(
            get: { renamingWindow != nil },
            set: { (shown: Bool) in if !shown { renamingWindow = nil } }
        )
    }

    /// Diálogos de cerrar ventana o panel y la alerta de renombrar.
    private func dialogs<Content: View>(_ content: Content) -> some View {
        content
            .confirmationDialog(
                "¿Cerrar la ventana \(closingWindow?.index ?? 0)?",
                isPresented: isClosingWindow,
                titleVisibility: .visible,
                presenting: closingWindow
            ) { (window: TmuxWindow) in
                Button("Cerrar ventana", role: .destructive) { close(window) }
                Button("Cancelar", role: .cancel) {}
            } message: { (_: TmuxWindow) in
                Text("Se cerrarán sus paneles y se perderá lo que corra en ellos.")
            }
            .alert("Renombrar ventana", isPresented: isRenamingWindow) {
                renameFields
            } message: {
                Text("Ventana \(renamingWindow?.index ?? 0) de «\(sessionName)».")
            }
            .confirmationDialog("¿Cerrar el panel activo?", isPresented: $confirmingPaneClose, titleVisibility: .visible) {
                Button("Cerrar panel", role: .destructive) { closeActivePane() }
            } message: {
                Text("Se perderá lo que corra en él.")
            }
    }

    @ViewBuilder
    private var renameFields: some View {
        TextField("Nuevo nombre", text: $windowName)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        Button("Cancelar", role: .cancel) {}
        Button("Renombrar") { if let window = renamingWindow { rename(window, to: windowName) } }
    }

    private func closeActivePane() {
        paneAction(String(localized: "No se pudo cerrar el panel")) { (service: any SSHServicing, session: String) in
            try await service.killPane(session: session)
        }
    }

    /// Título y barra de navegación oscura a juego con el terminal (si no, el título no se lee).
    private func navigationChrome<Content: View>(_ content: Content) -> some View {
        content
            .navigationTitle(sessionName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(white: 0.11), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar { toolbar }
    }

    /// Sondeo de ventanas, carga de agentes/rama, ajustes que cambian y aparición.
    private func lifecycle<Content: View>(_ content: Content) -> some View {
        content
            // Solo sondea con la app activa: al pasar a segundo plano la tarea se cancela y
            // al volver arranca de nuevo (relee al instante).
            .task(id: PollKey(session: sessionName, active: scenePhase == .active)) {
                guard scenePhase == .active else { return }
                await pollWindows()
            }
            .task(id: sessionName) { await loadAgentsAndBranch() }
            .onChange(of: sessionName) { renewTools() }
            .onChange(of: windows) { windowsDidChange() }
            .onChange(of: controller?.isSessionMissing) { (_: Bool?, missing: Bool?) in
                guard missing == true else { return }
                let viewModel = hub.viewModel(for: server)
                Task { await viewModel.sessionDidDisappear(named: sessionName) }
            }
            .onChange(of: fontSize) { (_: Double, size: Double) in applyFontSize(size) }
            .onChange(of: optionAsMeta) { (_: Bool, enabled: Bool) in controller?.terminalView.optionAsMetaKey = enabled }
            .onAppear(perform: didAppear)
            .onDisappear(perform: didDisappear)
            .modifier(OptionalCommandWatchPresentation(model: watches))
    }

    private func windowsDidChange() {
        updateFocus()
        if sizeClass == .regular { Task { await refreshBranch() } }
    }

    private func applyFontSize(_ size: Double) {
        let font = TerminalAppearance.font(size: CGFloat(size))
        if controller?.terminalView.font != font { controller?.terminalView.font = font }
    }

    @ViewBuilder
    private var toolsOverlay: some View {
        if let tools {
            TerminalToolsOverlay(tools: tools) { _ = controller?.terminalView.becomeFirstResponder() }
        }
    }

    private var activeWindowIndex: Int? { windows.first { $0.isActive }?.index }

    private func didAppear() {
        if controller == nil { controller = hub.terminal(for: server, sessionName: sessionName) }
        if tools == nil { renewTools() }
        if watches == nil { watches = CommandWatchModel(viewModel: hub.viewModel(for: server)) }
        updateFocus()
    }

    /// Herramientas de la sesión a la vista (la anterior sale del modo copia).
    private func renewTools() {
        tools?.search.dismiss()
        let created = TerminalTools(service: service, sessionName: sessionName)
        tools = created
        Task { await created.marks.load() }
    }

    private func didDisappear() {
        // Que el panel no se quede en modo copia al salir de la pantalla.
        tools?.search.dismiss()
        hub.unfocusTerminal(owner: focusOwner)
        // Aparcado, no cerrado: volver desde Archivos/Cambios/Agentes, o tras girar o
        // redimensionar, reutiliza la conexión.
        hub.parkTerminal(server: server.id, sessionName: sessionName)
        controller = nil
    }

    // MARK: - Cabecera y barra inferior

    private var claudeActivityByWindow: [Int: ClaudeActivity] {
        hub.viewModel(for: server).claudeActivity.windows(forSession: sessionName)
    }

    private var claudeWindows: Set<Int> { Set(claudeActivityByWindow.keys) }

    /// Avisa al hub de qué ventana está a la vista (sus avisos de Claude se callan).
    private func updateFocus() {
        let focus = TerminalFocus(serverID: server.id, session: sessionName, window: windows.first { $0.isActive }?.index)
        hub.focusTerminal(focus, owner: focusOwner)
    }

    private var activeAgent: CodingAgent? {
        windows.first { $0.isActive }.flatMap {
            WindowTabs.agent(for: $0, claudeReported: claudeWindows.contains($0.index))
        }
    }

    /// Cabecera fina: icono y nombre de lo que corre en la ventana activa + carpeta.
    private var header: some View {
        let agent = activeAgent
        let title = agent?.displayName
            ?? windows.first { $0.isActive }.flatMap { WindowTabs.title(for: $0, agent: nil) }
            ?? String(localized: "Terminal")
        return HStack(spacing: 7) {
            if let agent {
                CodingAgentIcon(agent: agent, size: 11)
            } else {
                Image(systemName: "terminal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
            }
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
            if let workingPath {
                Text(PathDisplay.short(workingPath))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(white: 0.07))
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }

    /// Barra inferior del iPad: servidor · rama git · agentes activos.
    private var bottomBar: some View {
        let agents = windows.filter {
            WindowTabs.agent(for: $0, claudeReported: claudeWindows.contains($0.index)) != nil
        }.count
        return HStack(spacing: 14) {
            Label(server.name, systemImage: "server.rack")
            if let gitBranch {
                Label(gitBranch, systemImage: "arrow.triangle.branch")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if agents > 0 {
                HStack(spacing: 5) {
                    Circle().fill(Color.teal).frame(width: 6, height: 6)
                    Text("\(agents) agentes")
                }
            }
            Spacer(minLength: 8)
            Text("⌘T nueva · ⌘W cerrar · ⌘1…9")
                .font(.caption2)
        }
        .font(.caption)
        .labelStyle(.titleAndIcon)
        .foregroundStyle(.white.opacity(0.55))
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color(white: 0.11))
    }

    /// Atajos de teclado físico (iPad): botones invisibles con `.keyboardShortcut`.
    private var keyboardShortcuts: some View {
        ZStack {
            Button("Nueva ventana", action: newWindow)
                .keyboardShortcut("t", modifiers: .command)
            Button("Cerrar ventana") { requestClose(index: nil) }
                .keyboardShortcut("w", modifiers: .command)
            Button("Pestaña anterior") { selectAdjacent(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Pestaña siguiente") { selectAdjacent(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Buscar en el historial") { tools?.openSearch(window: activeWindowIndex) }
                .keyboardShortcut("f", modifiers: .command)
            Button("Buscar siguiente") { tools?.findNext(window: activeWindowIndex) }
                .keyboardShortcut("g", modifiers: .command)
            Button("Buscar anterior") { tools?.findPrevious(window: activeWindowIndex) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            ForEach(1...9, id: \.self) { number in
                Button(number == 9 ? "Última pestaña" : "Pestaña \(number)") {
                    if let target = WindowTabs.window(atShortcut: number, in: windows) { select(target) }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
            ForEach(CodingAgent.allCases) { agent in
                Button("Iniciar \(agent.displayName)") { newAgentWindow(agent) }
                    .keyboardShortcut(KeyEquivalent(agent.menuKey), modifiers: [.command, .option])
                    .disabled(!(installedAgents?.contains(agent) ?? true))
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Ventanas de tmux

    /// Relee las ventanas mientras el terminal está a la vista y la app activa. Si el
    /// servidor no responde, espacia los intentos (4→8→…→60 s) para no gastar batería
    /// ni competir con la reconexión del propio terminal.
    private func pollWindows() async {
        var interval = Self.pollInterval
        while !Task.isCancelled {
            let ok = await ConnectionPriority.background { await refreshWindows() }
            if ok { await deliverServerReadings() }
            interval = ok ? Self.pollInterval : min(interval * 2, Self.maxPollInterval)
            do { try await Task.sleep(for: interval) } catch { break }
        }
    }

    @discardableResult
    private func refreshWindows() async -> Bool {
        do {
            let fresh = try await service.listWindows(session: sessionName)
            if fresh != windows { windows = fresh }
            return true
        } catch {
            Log.terminal.notice("No se pudieron leer las ventanas: \(error.userMessage, privacy: .public)")
            return false
        }
    }

    private func select(_ window: TmuxWindow) {
        Task {
            do {
                try await service.selectWindow(session: sessionName, index: window.index)
            } catch {
                report(String(localized: "No se pudo cambiar a la ventana \(window.index)"), error)
            }
            await refreshWindows()
        }
    }

    /// Fallo de una acción de ventanas: al registro y al aviso sobre el terminal.
    private func report(_ action: String, _ error: Error) {
        Log.terminal.error("\(action, privacy: .public): \(error.userMessage, privacy: .public)")
        controller?.show(.failed("\(action): \(error.userMessage)"))
    }

    private func selectAdjacent(_ offset: Int) {
        if let target = WindowTabs.adjacent(to: windows, offset: offset) { select(target) }
    }

    private func newWindow() {
        Task {
            do {
                try await service.newWindow(session: sessionName)
            } catch {
                report(String(localized: "No se pudo abrir una ventana"), error)
            }
            await refreshWindows()
        }
    }

    /// Abre una ventana con `agent` en la carpeta del proyecto (o la del panel activo).
    private func newAgentWindow(_ agent: CodingAgent) {
        Task {
            do {
                try await service.newAgentWindow(session: sessionName, agent: agent, directory: projectPath)
            } catch {
                report(String(localized: "No se pudo lanzar \(agent.displayName)"), error)
            }
            await refreshWindows()
        }
    }

    /// Cerrar (⌘W con `index == nil`: la activa; o la pestaña): directo si es un shell
    /// ocioso, con confirmación si corre algo y nunca la última ventana (mataría la
    /// sesión). Decide con la lista recién leída de tmux, no con la del sondeo.
    private func requestClose(index: Int?) {
        Task {
            let fresh: [TmuxWindow]
            do {
                fresh = try await service.listWindows(session: sessionName)
            } catch {
                report(String(localized: "No se pudieron leer las ventanas para cerrar"), error)
                return
            }
            windows = fresh
            let target = index.map { wanted in fresh.first { $0.index == wanted } } ?? fresh.first { $0.isActive }
            guard let target else { return }
            switch WindowTabs.closeDecision(for: target, totalWindows: fresh.count) {
            case .blocked: break
            case .immediate: close(target)
            case .confirm: closingWindow = target
            }
        }
    }

    private func rename(_ window: TmuxWindow, to name: String) {
        Task {
            do {
                try await service.renameWindow(session: sessionName, index: window.index, to: name)
            } catch {
                report(String(localized: "No se pudo renombrar la ventana \(window.index)"), error)
            }
            await refreshWindows()
        }
    }

    private func setColor(_ window: TmuxWindow, _ color: WindowColor?) {
        Task {
            do {
                try await service.setWindowColor(session: sessionName, index: window.index, color: color)
            } catch {
                report(String(localized: "No se pudo cambiar el color de la ventana \(window.index)"), error)
            }
            await refreshWindows()
        }
    }

    /// Acción sobre el panel activo de la ventana actual.
    private func paneAction(_ failure: String, _ action: @escaping @Sendable (any SSHServicing, String) async throws -> Void) {
        let service = service
        let session = sessionName
        Task {
            do {
                try await action(service, session)
            } catch {
                report(failure, error)
            }
            await refreshWindows()
        }
    }

    private func close(_ window: TmuxWindow) {
        Task {
            do {
                try await service.killWindow(session: sessionName, index: window.index)
            } catch {
                report(String(localized: "No se pudo cerrar la ventana \(window.index)"), error)
            }
            await refreshWindows()
        }
    }

    /// Agentes instalados (con caché por servidor), carpeta de trabajo y rama git.
    private func loadAgentsAndBranch() async {
        installedAgents = InstalledAgentsCache.agents[server.id]
        do {
            let fresh = try await service.installedCodingAgents()
            InstalledAgentsCache.agents[server.id] = fresh
            installedAgents = fresh
        } catch {
            Log.terminal.notice("No se pudo detectar qué agentes hay instalados: \(error.userMessage, privacy: .public)")
        }
        if let projectPath {
            workingPath = projectPath
        } else {
            workingPath = try? await service.sessionFirstPanePaths()[sessionName]
        }
        await refreshBranch()
    }

    /// Rama git de la carpeta (solo se muestra en el iPad; se relee al cambiar las
    /// ventanas, p. ej. tras un `checkout`).
    private func refreshBranch() async {
        guard let workingPath else { return }
        do {
            gitBranch = try await service.gitBranch(at: workingPath)
        } catch {
            Log.terminal.notice("No se pudo leer la rama git: \(error.userMessage, privacy: .public)")
        }
    }

    // MARK: - Estado y barra

    @ViewBuilder
    private func statusOverlay(_ controller: TouchTerminalController) -> some View {
        switch controller.status {
        case .connecting:
            ProgressView("Conectando…")
                .tint(.white)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.07))
        case .connected:
            EmptyView()
        case .ended:
            reconnectPanel(controller, title: String(localized: "Desconectado"), message: String(localized: "La conexión con la sesión se cerró. La sesión sigue en el servidor."))
        case .failed(let message):
            if controller.isSessionMissing {
                TerminalSessionMissingPanel(
                    message: message,
                    controller: controller,
                    viewModel: hub.viewModel(for: server),
                    sessionName: sessionName
                )
            } else if let retry = controller.pendingRetry {
                retryPanel(controller, retry: retry, message: message)
            } else {
                reconnectPanel(controller, title: String(localized: "Error de conexión"), message: message)
            }
        }
    }

    /// Caída con reintento automático en marcha: cuenta atrás y «Reconectar ahora».
    private func retryPanel(
        _ controller: TouchTerminalController, retry: TouchTerminalController.PendingRetry, message: String
    ) -> some View {
        ContentUnavailableView {
            Label("Reconectando…", systemImage: "arrow.triangle.2.circlepath")
        } description: {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = max(0, Int(retry.fireDate.timeIntervalSince(context.date).rounded(.up)))
                Text("Reintento \(retry.attempt) de \(retry.maxAttempts) en \(seconds) s.\n\(message)")
            }
        } actions: {
            Button("Reconectar ahora") { controller.reconnectManually() }
                .buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.07))
    }

    private func reconnectPanel(_ controller: TouchTerminalController, title: String, message: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "bolt.horizontal.circle")
        } description: {
            Text(message)
        } actions: {
            Button("Reconectar") { controller.reconnectManually() }
                .buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.07))
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            // Con el ratón de tmux activo, tocar el terminal no abre el teclado: este botón sí.
            Button("Teclado", systemImage: "keyboard") { controller?.toggleKeyboard() }
                .disabled(controller == nil)
            Button("Buscar en el historial", systemImage: "magnifyingglass") { tools?.openSearch(window: activeWindowIndex) }
                .disabled(controller == nil || tools == nil)
            Button("Pegar", systemImage: "doc.on.clipboard") { controller?.pasteFromClipboard() }
                .disabled(controller == nil)
            Menu("Adjuntar", systemImage: "paperclip") {
                Button("Fotos", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
                Button("Archivos", systemImage: "folder") { isPickingFiles = true }
            }
            .disabled(controller == nil)
            Menu("Opciones", systemImage: "ellipsis.circle") {
                Button("Seleccionar texto", systemImage: "text.cursor") { isShowingText = true }
                    .disabled(controller == nil)
                if let tools {
                    TerminalToolsMenuItems(tools: tools, window: activeWindowIndex, agent: activeAgent)
                }
                Button("Reconectar", systemImage: "arrow.clockwise") { controller?.reconnectManually() }
                paneMenu
                Divider()
                Button("Texto más grande", systemImage: "textformat.size.larger") {
                    fontSize = TerminalFontSizing.clamped(fontSize + 1)
                }
                Button("Texto más pequeño", systemImage: "textformat.size.smaller") {
                    fontSize = TerminalFontSizing.clamped(fontSize - 1)
                }
                Text("También pellizcando el terminal")
                Divider()
                Toggle("Opción como Meta", systemImage: "option", isOn: $optionAsMeta)
                Text("Con un teclado físico: ⌥ envía Meta (ESC + tecla). Desactívalo para escribir @ # [ ] { } \\ | ~ con ⌥.")
            }
        }
    }
}

extension TerminalScreen {
    /// «Avísame cuando termine» en esa ventana (o cancelar el aviso que ya tiene).
    fileprivate func toggleWatch(_ window: TmuxWindow) {
        guard let watches else { return }
        AgentNotifier.shared.didArmCommandWatch(on: server)
        Task {
            _ = await AgentNotifier.shared.requestAuthorizationFromUserAction()
            await watches.toggle(session: sessionName, window: window.index)
        }
    }

    /// Lectura agrupada del servidor (memoria, límites, presupuesto y comandos vigilados;
    /// espaciada por el view model): con el terminal delante también llegan los avisos.
    fileprivate func deliverServerReadings() async {
        let viewModel = hub.viewModel(for: server)
        let alerts = await viewModel.refreshServerReadings()
        AgentNotifier.shared.postCommandWatches(alerts.commandWatches, server: server)
        AgentNotifier.shared.postBudget(alerts.budget, server: server, projects: viewModel.projects)
    }
}

extension TerminalScreen {
    /// Paneles de tmux de la ventana activa: dividir, moverse, zoom y cerrar.
    @ViewBuilder
    fileprivate var paneMenu: some View {
        let panes = windows.first { $0.isActive }?.paneCount ?? 1
        Menu("Paneles", systemImage: "rectangle.split.2x1") {
            Button("Dividir a la derecha", systemImage: "rectangle.split.2x1") {
                paneAction(String(localized: "No se pudo dividir el panel")) { try await $0.splitPane(session: $1, vertical: false) }
            }
            Button("Dividir hacia abajo", systemImage: "rectangle.split.1x2") {
                paneAction(String(localized: "No se pudo dividir el panel")) { try await $0.splitPane(session: $1, vertical: true) }
            }
            if panes > 1 {
                Section("Ir al panel") {
                    ForEach(TmuxPaneDirection.allCases, id: \.self) { direction in
                        Button(direction.title, systemImage: direction.symbolName) {
                            paneAction(String(localized: "No se pudo cambiar de panel")) { try await $0.selectPane(session: $1, direction: direction) }
                        }
                    }
                }
                Button("Ampliar / restaurar panel", systemImage: "arrow.up.left.and.arrow.down.right") {
                    paneAction(String(localized: "No se pudo ampliar el panel")) { try await $0.zoomPane(session: $1) }
                }
                Button("Cerrar panel…", systemImage: "xmark.square", role: .destructive) { confirmingPaneClose = true }
            }
        }
    }
}

private extension TmuxPaneDirection {
    var title: String {
        switch self {
        case .up: return String(localized: "Arriba")
        case .down: return String(localized: "Abajo")
        case .left: return String(localized: "Izquierda")
        case .right: return String(localized: "Derecha")
        }
    }

    var symbolName: String {
        switch self {
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        }
    }
}

/// Incrusta el `TerminalView` (UIKit) del controlador en SwiftUI.
private struct TerminalHost: UIViewRepresentable {
    let view: TerminalView

    func makeUIView(context: Context) -> TerminalView {
        DispatchQueue.main.async { _ = view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {}
}

/// Identidad de la tarea de sondeo: se reinicia al cambiar de sesión o de estado de la
/// app (activa / segundo plano).
private struct PollKey: Hashable {
    let session: String
    let active: Bool
}
