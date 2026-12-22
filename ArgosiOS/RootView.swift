//
//  RootView.swift
//  ArgosiOS
//
//  Raíz de la escena: pestañas Hoy · Bandeja · Proyectos · Oficina. Proyectos es la
//  navegación de siempre (servidores → proyectos → detalle, `ProjectsRootView`). Aquí
//  viven también los enlaces (`argos://add-server`), Spotlight y los avisos: llevan a la
//  pestaña Proyectos, que puede no estar montada todavía.
//

import CoreSpotlight
import SwiftUI

/// Pestaña raíz (se recuerda con `@SceneStorage`).
enum RootTab: String {
    case today
    case inbox
    case projects
    case office

    /// La pestaña de una vista de la oficina (lo que no tiene pestaña propia vive en Hoy).
    init(_ view: MainDestination) {
        switch view {
        case .inbox: self = .inbox
        case .office, .sources, .engines, .notices, .trust: self = .office
        case .today, .pending, .session: self = .today
        }
    }
}

/// Detalle pedido por un enlace, con la pestaña cuya lista debe abrirlo.
private struct LinkOpen: Equatable {
    let tab: RootTab
    let request: WorkBoardOpen
}

struct RootView: View {
    /// Argumento de lanzamiento de los tests de interfaz: arranca sin la navegación
    /// restaurada de una ejecución anterior (`@SceneStorage` sobrevive entre lanzamientos
    /// en el mismo simulador).
    static let resetStateArgument = "-ArgosResetNavigation"
    /// Tests de interfaz: `-ArgosOpenURL <enlace>` entrega el enlace al arrancar por el
    /// mismo camino que `onOpenURL`. Algunos simuladores de la CI (iOS 18.5 recién
    /// arrancado) no entregan `XCUIApplication.open(_:)`: mandan la app a segundo plano y
    /// SpringBoard se queda en la pantalla de inicio.
    static let openURLArgument = "-ArgosOpenURL"

    @Environment(ServerHub.self) private var hub
    @Environment(AppLock.self) private var lock
    @SceneStorage("argos.tab") private var savedTab = ""
    @State private var tab: RootTab = .projects
    @State private var restored = false
    /// Enlace `argos://add-server` recibido (QR escaneado con la cámara del sistema).
    @State private var linkImport: ImportRequest?
    @State private var linkError: String?
    /// Enlace recibido con la app bloqueada: se atiende al desbloquear.
    @State private var deferredLink: URL?
    /// Detalle que pidió un enlace de los avisos, para la lista de tareas de su pestaña.
    @State private var linkOpen: LinkOpen?
    /// Bóveda abierta por un enlace de un secreto que espera aprobación.
    @State private var linkVault: Server?

    var body: some View {
        routed
            .sheet(item: $linkImport) { (request: ImportRequest) in
                ImportServerSheet(transfer: request.transfer)
            }
            .sheet(item: $linkVault) { (server: Server) in
                linkVaultSheet(server)
            }
            .alert(
                "No se pudo añadir el servidor",
                isPresented: Binding<Bool>(get: { linkError != nil }, set: { if !$0 { linkError = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(linkError ?? "")
            }
    }

    private var routed: some View {
        tabs
            .onAppear(perform: restoreOnce)
            .onChange(of: tab) { (_: RootTab, newTab: RootTab) in savedTab = newTab.rawValue }
            // Un aviso o un elemento de «Te necesita» abre su proyecto: en la pestaña Proyectos.
            .onChange(of: hub.pendingRoute, initial: true) { (_: NotificationRoute?, route: NotificationRoute?) in
                if route != nil { tab = .projects }
            }
            .onOpenURL(perform: handleLink)
            // Proyecto tocado en Spotlight: mismo camino que un aviso (respeta Face ID).
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                      let route = ProjectShortcutIndex.route(forSpotlightIdentifier: id) else { return }
                hub.follow(route)
            }
            .onChange(of: lock.isLocked) { (_: Bool, locked: Bool) in
                guard !locked, let url = deferredLink else { return }
                deferredLink = nil
                handleLink(url)
            }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Hoy", systemImage: "sun.max", value: RootTab.today) {
                workList(.today, choices: [.today, .open, .done])
            }
            Tab("Bandeja", systemImage: "tray", value: RootTab.inbox) {
                workList(.inbox, choices: [])
            }
            .badge(inboxCount)
            Tab("Proyectos", systemImage: "folder", value: RootTab.projects) {
                ProjectsRootView()
            }
            Tab("Oficina", systemImage: "building.2", value: RootTab.office) {
                officeTab
            }
        }
    }

    private func workList(_ filter: WorkTaskFilter, choices: [WorkTaskFilter]) -> some View {
        WorkBoardView(
            store: hub.workLog,
            projects: hub.workProjects,
            filter: filter,
            openRequest: linkOpenBinding(for: filter == .inbox ? .inbox : .today),
            showsFilterBar: false,
            choices: choices,
            onOpenInbox: { tab = .inbox },
            attention: filter == .today || filter == .inbox ? hub.attentionItems() : [],
            onOpenAttention: { (item: AttentionItem) in hub.openAttention(item) },
            onOpenOffice: { tab = .office },
            hubCandidates: { hub.workHubCandidates() },
            launcher: { (task: WorkTask) in hub.workLaunchTarget(for: task) },
            replier: { () -> (any WorkTransport)? in hub.officeReplyTransport() }
        )
    }

    /// «Abrir bóveda» del aviso de la oficina: la del servidor que la tiene.
    private var openOfficeVault: (@MainActor () -> Void)? {
        guard let id = hub.workLog.officeServerID, let server = hub.store.server(withID: id) else { return nil }
        return { () -> Void in linkVault = server }
    }

    /// «Conectar servidores» de Oficina, Fuentes y Avisos.
    private var officeConnector: OfficeServerConnector {
        OfficeServerConnector(
            reach: { () -> OfficeServerReach in hub.officeServerReach },
            connect: { () -> Void in hub.connectIdleServers() }
        )
    }

    private var officeTab: some View {
        NavigationStack {
            OfficeOverviewView(
                store: hub.workLog,
                projects: hub.workProjects,
                officeServerName: hub.workLog.officeServerID.flatMap { hub.store.server(withID: $0)?.name },
                office: { hub.officeReplyTransport() },
                hubCandidates: { hub.workHubCandidates() },
                limits: { hub.workLog.officeServerID.flatMap { hub.claudeLimits(for: $0) } },
                onOpenInbox: { tab = .inbox }
            )
        }
        .environment(\.connectServers, officeConnector)
        .environment(\.openOfficeVault, openOfficeVault)
    }

    /// Propuestas y respuestas por revisar.
    /// Lo de la pestaña «Todo» de la Bandeja.
    private var inboxCount: Int {
        WorkInboxEntry.counts(store: hub.workLog, attention: hub.attentionItems())[.all] ?? 0
    }

    /// Un enlace nuevo no sustituye una confirmación ya abierta (se podría cambiar el
    /// servidor que el usuario está revisando sin que lo note). El servidor añadido se ve
    /// en la pestaña Proyectos.
    private func handleLink(_ url: URL) {
        if let deferred = AppLockPolicy.deferring(url, enabled: lock.isEnabled, isLocked: lock.isLocked) {
            deferredLink = deferred
            return
        }
        if let link = ArgosLink(url: url) {
            open(link)
            return
        }
        guard linkImport == nil else {
            Log.store.notice("Se ignora un enlace de alta: ya hay una confirmación abierta")
            return
        }
        tab = .projects
        do {
            linkImport = ImportRequest(transfer: try ServerTransfer.decode(url.absoluteString))
        } catch {
            linkError = error.userMessage
        }
    }

    /// Un enlace de los avisos (enlace universal de argos.victalejo.dev o `argos://`): su
    /// pestaña y, dentro, su detalle; un secreto abre la bóveda de su servidor.
    private func open(_ link: ArgosLink) {
        if let view = link.view {
            let target = RootTab(view)
            tab = target
            linkOpen = link.boardOpen.map { LinkOpen(tab: target, request: $0) }
        }
        if case .secret(let node, _) = link {
            let id = ArgosLink.serverID(forNode: node, in: hub.store.servers)
            if let server = hub.store.server(withID: id) {
                linkVault = server
            } else {
                Log.store.notice("Enlace de un secreto de un nodo que no está en este dispositivo")
                tab = .office
            }
        }
    }

    /// Solo la lista de la pestaña del enlace ve la petición (Hoy y Bandeja viven a la vez).
    private func linkOpenBinding(for target: RootTab) -> Binding<WorkBoardOpen?> {
        Binding<WorkBoardOpen?>(
            get: { linkOpen?.tab == target ? linkOpen?.request : nil },
            set: { (value: WorkBoardOpen?) in if value == nil, linkOpen?.tab == target { linkOpen = nil } }
        )
    }

    private func linkVaultSheet(_ server: Server) -> some View {
        VaultScreen(
            model: VaultSheetModel(serverID: server.id, transport: hub.viewModel(for: server).service as? any VaultTransport),
            serverName: server.name,
            projects: VaultProjectChoice.choices(from: hub.viewModel(for: server).projects)
        )
    }

    /// Arranque en frío o escena nueva: vuelve a la pestaña de antes; la primera vez, a Hoy
    /// si ya hay servidores (si no, a Proyectos, donde se añaden).
    private func restoreOnce() {
        guard !restored else { return }
        restored = true
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains(Self.resetStateArgument) { savedTab = "" }
        tab = RootTab(rawValue: savedTab) ?? (hub.store.servers.isEmpty ? .projects : .today)
        if let index = arguments.firstIndex(of: Self.openURLArgument), index + 1 < arguments.count,
           let url = URL(string: arguments[index + 1]) {
            handleLink(url)
        }
    }
}
