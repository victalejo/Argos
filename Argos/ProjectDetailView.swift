//
//  ProjectDetailView.swift
//  Argos
//
//  Un proyecto o sesión: cabecera (nombre, servidor, pestañas y «Puertos») y el panel de la
//  pestaña elegida (Tareas · Agentes · Terminal · Archivos · Cambios · Secretos · Memoria;
//  una sesión suelta solo tiene las de siempre). Los paneles abiertos se conservan al
//  cambiar de pestaña (`DetailPanelStack`); las de la oficina van encima, sin cerrarlos.
//

import AppKit
import SwiftUI

struct ProjectDetailView: View {
    @Bindable var model: ArgosAppModel
    let handle: SessionHandle
    let vm: SessionsViewModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var session: TmuxSession? { vm.session(withID: handle.sessionID) }
    private var project: Project? { vm.project(forSession: handle.sessionID) }
    /// Biblioteca de encargos para la caja de mensaje del agente (solo en un proyecto).
    private var promptContext: SavedPromptContext? {
        project.map { SavedPromptContext.make(library: vm.promptLibrary, projectID: $0.id, service: vm.service, path: $0.path) }
    }
    private var serverName: String { model.store.server(withID: handle.serverID)?.name ?? String(localized: "el servidor") }
    private var mode: DetailMode { model.detailModes[handle] ?? .terminal }
    /// Tareas, Secretos o Memoria si están abiertas (solo en un proyecto).
    private var extraTab: ProjectTab? { project == nil ? nil : model.projectExtraTabs[handle] }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ZStack {
                DetailPanelStack(mode: mode) { panel($0) }
                    .id(handle)
                    .opacity(extraTab == nil ? 1 : 0)
                    .allowsHitTesting(extraTab == nil)
                    .disabled(extraTab != nil)
                    .accessibilityHidden(extraTab != nil)
                if let extraTab, let project {
                    officePanel(extraTab, project: project)
                        .id("\(handle.serverID)-\(handle.sessionID)-\(String(describing: extraTab))")
                }
            }
        }
    }

    // MARK: - Cabecera

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                identity
                Spacer(minLength: 12)
                modeControl
            }
            VStack(alignment: .leading, spacing: 12) {
                identity
                modeControl
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    private var identity: some View {
        HStack(spacing: 10) {
            WorkspaceIcon(symbol: project == nil ? "terminal" : "folder.fill", size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(project?.name ?? handle.sessionID)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .help(project?.name ?? handle.sessionID)
                Label(model.store.server(withID: handle.serverID)?.name ?? String(localized: "Servidor"), systemImage: "server.rack")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Pestañas + botón «Puertos» (reenvío de puertos del servidor).
    private var modeControl: some View {
        HStack(spacing: 10) {
            Picker("Pestaña", selection: tabBinding) {
                ForEach(ProjectTab.visible(hasProject: project != nil), id: \.self) { (tab: ProjectTab) in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Elige cómo trabajar en este proyecto")
            PortForwardsButton(service: vm.service, serverName: serverName)
                .id(handle.serverID)
        }
    }

    private var tabBinding: Binding<ProjectTab> {
        Binding<ProjectTab>(
            get: { extraTab ?? ProjectTab(mode) },
            set: { (tab: ProjectTab) in
                withAnimation(ArgosTheme.motion(reduceMotion: reduceMotion)) {
                    if let mode = tab.detailMode {
                        model.projectExtraTabs[handle] = nil
                        model.detailModes[handle] = mode
                    } else {
                        // El terminal oculto no debe seguir recibiendo el teclado.
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        model.projectExtraTabs[handle] = tab
                    }
                }
                // Solo lo que elige el usuario se recuerda (no los avisos ni los atajos).
                if let mode = tab.detailMode {
                    DetailModePreferences.recordLastUsed(mode, serverID: handle.serverID, sessionName: handle.sessionID)
                }
            }
        )
    }

    // MARK: - Pestañas de la oficina

    @ViewBuilder
    private func officePanel(_ tab: ProjectTab, project: Project) -> some View {
        switch tab {
        case .tasks:
            WorkListDetail(model: model, projectID: project.id)
        case .secrets:
            if let option = model.vaultServerOptions.first(where: { $0.id == handle.serverID }) {
                VaultServerPane(option: option, filter: VaultProjectFilter(name: project.name, path: project.path))
            } else {
                ContentUnavailableView("Sin conexión", systemImage: "key",
                                       description: Text("Conecta \(serverName) para ver su bóveda."))
            }
        case .memory:
            ProjectMemoryPanel(service: vm.service, project: project)
        case .agents, .terminal, .files, .changes:
            EmptyView()
        }
    }

    // MARK: - Paneles

    @ViewBuilder
    private func panel(_ mode: DetailMode) -> some View {
        switch mode {
        case .terminal:
            if let session {
                SessionTerminalView(
                    handle: handle,
                    session: session,
                    service: vm.service,
                    store: model.terminalStore,
                    claudeByWindow: vm.claudeActivity.windows(forSession: session.name),
                    projectPath: project?.path,
                    serverName: model.store.server(withID: handle.serverID)?.name ?? "",
                    onEnded: { Task { await vm.refreshSessionsQuietly() } },
                    onSessionMissing: { Task { await vm.sessionDidDisappear(named: session.name) } }
                )
                .id(handle)
            } else if let project {
                // Proyecto detenido: al abrirlo aparece su sesión y esta rama cede al terminal.
                ProjectStoppedView(project: project, vm: vm)
                    .id(project.id)
            }
        case .files:
            if let project {
                FilesPanelView(root: project.path, service: vm.service)
                    .id(handle)
            } else {
                LooseSessionFilesView(sessionName: handle.sessionID, service: vm.service)
                    .id(handle)
            }
        case .changes:
            if let project {
                GitChangesPanelView(path: project.path, viewModel: vm)
                    .id(handle)
            } else {
                LooseSessionRootView(sessionName: handle.sessionID, service: vm.service) { root in
                    GitChangesPanelView(path: root, viewModel: vm)
                }
                .id(handle)
            }
        case .agent:
            AgentPanelView(
                handle: handle,
                service: vm.service,
                store: model.agentStore,
                title: project?.name ?? handle.sessionID,
                serverName: serverName,
                projectPath: project?.path
            )
            .environment(\.savedPromptContext, promptContext)
            .id(handle)
        }
    }
}

/// La memoria del proyecto como pestaña: las mismas notas que en Encargos, a todo lo ancho.
private struct ProjectMemoryPanel: View {
    @State private var memory: ProjectMemoryModel

    init(service: any SSHServicing, project: Project) {
        _memory = State(initialValue: ProjectMemoryModel(service: service, project: project))
    }

    var body: some View {
        ScrollView {
            ProjectMemorySection(model: memory)
                .frame(maxWidth: 720, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
