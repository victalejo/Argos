//
//  ArgosAppModel+Window.swift
//  Argos
//
//  La ventana principal y lo que llega de fuera de ella: un aviso tocado, un elemento de
//  la barra de menús o un comando de menú con la ventana cerrada. Antes el destino de un
//  aviso lo recogía una vista, que con la ventana cerrada ya no existía: nadie abría la
//  ventana y el destino caducaba. Ahora lo recibe el modelo, que abre la ventana.
//

import AppKit

extension ArgosAppModel {

    /// Identificador de la escena `Window` principal.
    static let mainWindowID = "main"

    /// Trae la ventana principal al frente; si está cerrada, la vuelve a abrir.
    func showMainWindow() {
        NSApp.activate()
        if let window = AppActivityProbe.mainWindows.first {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let windowOpener {
            windowOpener()
        } else {
            Log.store.error("No se pudo abrir la ventana principal: aún no hay quien la abra.")
        }
    }

    /// Lleva la ventana a una vista de la oficina (Hoy, Bandeja, Pendientes…).
    func show(_ view: MainDestination) {
        showMainWindow()
        destination = view
    }

    /// Abre un proyecto en una de sus pestañas (Tareas, Secretos, Memoria o un modo de siempre).
    func open(_ project: Project, on serverID: Server.ID, tab: ProjectTab) {
        let handle = SessionHandle(serverID: serverID, sessionID: project.sessionName)
        showMainWindow()
        if let mode = tab.detailMode {
            open(handle, mode: mode)
        } else {
            selectedServerID = serverID
            projectExtraTabs[handle] = tab
            selectedSession = handle
            didSelect(handle)
        }
    }

    /// «Nueva tarea» (⌘N): la abre la lista de tareas a la vista; en un proyecto, su
    /// pestaña Tareas (con el proyecto ya puesto); en otra vista, Hoy.
    func requestNewTask() {
        showMainWindow()
        if let handle = destination.session, vms[handle.serverID]?.project(forSession: handle.sessionID) != nil {
            projectExtraTabs[handle] = .tasks
        } else if destination.taskFilter == nil {
            destination = .today
        }
        newTaskRequested = true
    }

    /// Cambiador rápido (⌘K): con la ventana delante.
    func presentQuickSwitcher() {
        showMainWindow()
        QuickSwitcher.shared.present()
    }

    // MARK: - Avisos tocados

    /// Los toques en avisos llegan aquí (también el que lanzó la app antes de arrancar).
    func connectNotificationRoutes() {
        let notifier = ClaudeActivityNotifier.shared
        notifier.routeHandler = { [weak self] route in self?.open(route) }
        if let pending = notifier.takePendingRoute() { open(pending) }
    }

    /// Lleva la ventana al servidor, la sesión en modo terminal y su ventana tmux.
    func open(_ route: NotificationRoute) {
        guard store.server(withID: route.serverID) != nil else {
            Log.store.notice("Aviso de un servidor que ya no existe: se ignora.")
            return
        }
        showMainWindow()
        selectedServerID = route.serverID
        loadSelectedIfNeeded()
        guard let name = route.session else { return }
        open(SessionHandle(serverID: route.serverID, sessionID: name), mode: .terminal)
        guard let window = route.window, let service = vms[route.serverID]?.service else { return }
        Task {
            do {
                try await service.selectWindow(session: name, index: window)
            } catch {
                Log.terminal.notice("No se pudo ir a la ventana del aviso: \(error.userMessage, privacy: .public)")
            }
        }
    }

    /// Selecciona un proyecto o sesión en el modo pedido.
    func open(_ handle: SessionHandle, mode: DetailMode) {
        selectedServerID = handle.serverID
        detailModes[handle] = mode
        projectExtraTabs[handle] = nil
        selectedSession = handle
        didSelect(handle)
    }
}
