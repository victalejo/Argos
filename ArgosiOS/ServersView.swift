//
//  ServersView.swift
//  ArgosiOS
//
//  Pestaña «Proyectos»: servidores | proyectos | terminal/archivos/agentes. Un único
//  `NavigationSplitView` para iPhone e iPad: en ancho compacto se colapsa en una pila
//  (servidores → proyectos → detalle), así que girar o redimensionar no reconstruye la
//  navegación. La selección vive en `AppNavigation` y se restaura con `@SceneStorage`.
//  Deslizar un servidor permite editarlo o borrarlo; mantenerlo pulsado, además, ver sus
//  recursos, activar el indicador de Claude, pasar a una clave del iPhone u olvidar su
//  host key (`ServerActions`).
//

import SwiftUI

/// Alta desde el QR del Mac (con el código ya leído si llegó por enlace).
struct ImportRequest: Identifiable {
    let id = UUID()
    let transfer: ServerTransfer?
}

struct ProjectsRootView: View {
    @Environment(ServerHub.self) private var hub
    @SceneStorage("argos.navigation") private var savedNavigation = ""
    @State private var navigation = AppNavigation()
    @State private var restored = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var server: Server? { navigation.serverID.flatMap { hub.store.server(withID: $0) } }

    /// Proyecto abierto; al cambiarlo se busca su id para su pestaña inicial.
    private func projectSelection(on server: Server) -> Binding<ProjectTarget?> {
        Binding(
            get: { navigation.target },
            set: { (newTarget: ProjectTarget?) in
                let project = newTarget.flatMap { hub.viewModel(for: server).project(forSession: $0.sessionName) }
                navigation.open(newTarget, projectID: project?.id)
            }
        )
    }

    /// Pestaña del detalle: lo que elige el usuario se recuerda para ese proyecto (los
    /// avisos y atajos cambian `navigation.mode` directamente y no cuentan).
    private var userModeBinding: Binding<DetailMode> {
        Binding(
            get: { navigation.mode },
            set: { (newMode: DetailMode) in navigation.userDidChooseMode(newMode) }
        )
    }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $navigation.compactColumn) {
            ServerList(selection: Binding(
                get: { navigation.serverID },
                set: { navigation.selectServer($0) }
            ))
        } content: {
            if let server {
                ProjectsView(server: server, selection: projectSelection(on: server), mode: $navigation.mode)
                .id(server.id)
            } else {
                ContentUnavailableView("Elige un servidor", systemImage: "server.rack")
            }
        } detail: {
            NavigationStack {
                if let server, let target = navigation.target {
                    ProjectScreen(server: server, target: target, mode: userModeBinding)
                        .id("\(server.id)/\(target.id)")
                        .onDisappear {
                            navigation.detailDidDisappear(targetID: target.id, isCompact: horizontalSizeClass == .compact)
                        }
                } else {
                    ContentUnavailableView("Elige un proyecto", systemImage: "folder")
                }
            }
        }
        .onAppear(perform: restoreOnce)
        .onChange(of: navigation.encoded) { _, encoded in savedNavigation = encoded }
        // Abrir una sesión deja vistos sus «terminó» de la bandeja.
        .onChange(of: navigation.target, initial: true) { _, target in
            guard let serverID = navigation.serverID, let target else { return }
            hub.attention.markSeen(serverID: serverID, session: target.sessionName)
        }
        .onChange(of: hub.store.servers) { _, _ in
            navigation.dropMissingServer { hub.store.server(withID: $0) != nil }
        }
        // Tocar una notificación: elige su servidor; `ProjectsView` abre la sesión.
        .onChange(of: hub.pendingRoute, initial: true) { _, route in
            guard let route, hub.store.server(withID: route.serverID) != nil else { return }
            if navigation.serverID != route.serverID { navigation.selectServer(route.serverID) }
        }
    }

    /// Arranque en frío o escena nueva: vuelve a donde se estaba.
    private func restoreOnce() {
        guard !restored else { return }
        restored = true
        if ProcessInfo.processInfo.arguments.contains(RootView.resetStateArgument) { savedNavigation = "" }
        navigation.restore(from: savedNavigation)
        navigation.dropMissingServer { hub.store.server(withID: $0) != nil }
    }
}

/// Lista de servidores con alta (manual o por QR del Mac), edición y borrado. Con
/// `selection` marca el servidor elegido (y en compacto lo abre); sin ella cada fila navega.
struct ServerList: View {
    var selection: Binding<Server.ID?>?
    @Environment(ServerHub.self) private var hub
    @State private var editing: ServerFormView.Mode?
    @State private var pendingDeletion: Server?
    @State private var serverAction: ServerAction?
    @State private var showingSettings = false
    /// Alta escaneando el QR del Mac con la cámara de la app (el enlace del QR leído con
    /// la cámara del sistema lo atiende `RootView`).
    @State private var importing: ImportRequest?
    @State private var showingAttention = false

    var body: some View {
        List(selection: selection) {
            attentionSection
            ForEach(hub.store.servers) { server in
                row(server)
                .swipeActions(edge: .trailing) {
                    Button("Borrar", systemImage: "trash", role: .destructive) { pendingDeletion = server }
                    Button("Editar", systemImage: "pencil") { editing = .edit(server) }
                        .tint(.indigo)
                }
                .contextMenu {
                    Button("Editar", systemImage: "pencil") { editing = .edit(server) }
                    ServerActionItems(server: server) { serverAction = $0 }
                    Divider()
                    Button("Borrar", systemImage: "trash", role: .destructive) { pendingDeletion = server }
                }
            }
        }
        .overlay {
            if hub.store.servers.isEmpty {
                ContentUnavailableView {
                    Label("Sin servidores", systemImage: "server.rack")
                } description: {
                    Text("Añade un servidor con SSH y tmux para ver sus proyectos y sesiones.")
                } actions: {
                    Button("Añadir servidor") { editing = .create }
                        .buttonStyle(.borderedProminent)
                    Button("Escanear QR del Mac", systemImage: "qrcode.viewfinder") {
                        importing = ImportRequest(transfer: nil)
                    }
                }
            }
        }
        .navigationTitle("Servidores")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Añadir servidor", systemImage: "plus") { editing = .create }
            }
            ToolbarItem(placement: .topBarLeading) {
                Button("Escanear QR del Mac", systemImage: "qrcode.viewfinder") {
                    importing = ImportRequest(transfer: nil)
                }
            }
            ToolbarItem(placement: .topBarLeading) {
                Button("Ajustes", systemImage: "gearshape") { showingSettings = true }
            }
        }
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .sheet(isPresented: $showingAttention) { AttentionInboxView() }
        .serverActions($serverAction)
        .sheet(item: $editing) { mode in
            ServerFormView(mode: mode)
        }
        .sheet(item: $importing) { request in
            ImportServerSheet(transfer: request.transfer)
        }
        .confirmationDialog(
            "¿Borrar «\(pendingDeletion?.name ?? "")»?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible
        ) {
            Button("Borrar servidor", role: .destructive) {
                if let server = pendingDeletion { hub.remove(server) }
                pendingDeletion = nil
            }
        } message: {
            Text("Se borran sus datos de acceso y su huella de host key de este dispositivo. Las sesiones y proyectos del servidor no se tocan.")
        }
}

    @ViewBuilder
    private var attentionSection: some View {
        let items = hub.attentionItems()
        if !items.isEmpty {
            Section {
                AttentionInboxRow(items: items) { showingAttention = true }
            }
        }
    }

    @ViewBuilder
    private func row(_ server: Server) -> some View {
        if selection != nil {
            ServerRowView(server: server).tag(server.id)
        } else {
            NavigationLink(value: server) { ServerRowView(server: server) }
        }
    }
}

struct ServerRowView: View {
    let server: Server

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 40, height: 40)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(server.name).font(.headline)
                Text(verbatim: "\(server.username)@\(server.host)\(server.port == 22 ? "" : ":\(server.port)")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if ImportedKeyStore.needsImport(server) {
                    Label("Falta la clave en este dispositivo", systemImage: "key.slash")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
