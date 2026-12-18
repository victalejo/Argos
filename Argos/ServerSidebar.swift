//
//  ServerSidebar.swift
//  Argos
//
//  Lo de cada servidor en la barra lateral: su menú (editar, enviar al iPhone, Doctor,
//  bóveda…), el estado de su conexión y los botones de añadir o importar servidores. Los
//  servidores ya no tienen columna propia: son las secciones de proyectos de la barra lateral.
//

import SwiftUI

/// Lo que se pide desde la barra lateral (lo resuelve `ContentView` con sus hojas).
enum ServerSidebarRequest {
    case add
    case importSSHConfig
    case edit(Server)
    case transfer(Server)
    case devices(Server)
    case claudeHooks(Server)
    case claudeLimits(Server)
    case sessionContext(Server)
    case doctor(Server)
    case vault(Server)
    case forgetHostKey(Server)
    case delete(Server)
}

/// Acciones de un servidor (en su menú y en el menú contextual de su cabecera).
struct ServerActionsMenu: View {
    let server: Server
    let isConnected: Bool
    let onRequest: (ServerSidebarRequest) -> Void

    var body: some View {
        Button("Editar servidor…", systemImage: "pencil") { onRequest(.edit(server)) }
        Divider()
        connectedActions
        Divider()
        Button("Olvidar host key…") { onRequest(.forgetHostKey(server)) }
        Divider()
        Button("Eliminar servidor…", role: .destructive) { onRequest(.delete(server)) }
    }

    @ViewBuilder
    private var connectedActions: some View {
        Button("Enviar al iPhone…", systemImage: "qrcode") { onRequest(.transfer(server)) }
            .disabled(!isConnected)
            .help("Muestra un QR para añadir este servidor en Argos para iPhone/iPad")
        Button("Dispositivos autorizados…", systemImage: "lock.iphone") { onRequest(.devices(server)) }
            .disabled(!isConnected)
            .help("Ver y revocar los iPhone/iPad con acceso a este servidor")
        Button("Activar indicador de Claude Code…") { onRequest(.claudeHooks(server)) }
            .disabled(!isConnected)
        Button("Consumo de Claude…", systemImage: "gauge.with.dots.needle.33percent") { onRequest(.claudeLimits(server)) }
            .disabled(!isConnected)
            .help("Tokens y coste por proyecto, presupuestos y cuánto llevas de la ventana de 5 h y de la semanal")
        Button("Contexto al arrancar Claude…", systemImage: "text.badge.plus") { onRequest(.sessionContext(server)) }
            .disabled(!isConnected)
            .help("Lo que Argos le cuenta a Claude al empezar una sesión en este servidor")
        Button("Doctor del servidor…", systemImage: "stethoscope") { onRequest(.doctor(server)) }
            .disabled(!isConnected)
            .help("Comprueba tmux, Claude Code, git y la conexión con este servidor")
        Button("Bóveda de secretos…", systemImage: "key") { onRequest(.vault(server)) }
            .disabled(!isConnected)
            .help("Contraseñas y tokens que Claude y otros agentes usan por nombre sin ver su valor")
    }
}

/// Punto de estado de la conexión de un servidor, con su texto para VoiceOver y la ayuda.
struct ServerStatusDot: View {
    let server: Server
    let connectionState: SessionsLoadState?

    var body: some View {
        indicator
            .frame(width: 10, height: 10)
            .help("\(server.username)@\(server.host):\(String(server.port)) · \(stateText)")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(stateText)
    }

    @ViewBuilder
    private var indicator: some View {
        switch connectionState {
        case .failed, .hostKeyChanged:
            Circle().fill(Color.red)
        case .tmuxMissing:
            Circle().fill(Color.orange)
        case .loaded:
            Circle().fill(Color.green)
        case .idle, nil:
            Circle().strokeBorder(Color.secondary, lineWidth: 1.2)
        case .some:
            ProgressView().controlSize(.mini)
        }
    }

    /// Estado de conexión en texto (refuerza el color del punto).
    private var stateText: String {
        switch connectionState {
        case .failed: return String(localized: "error de conexión")
        case .hostKeyChanged: return String(localized: "identidad del servidor cambiada")
        case .tmuxMissing: return String(localized: "tmux no instalado")
        case .loaded: return String(localized: "conectado")
        case .idle, nil: return String(localized: "sin conectar")
        case .some: return String(localized: "conectando")
        }
    }
}

/// Pie de la barra lateral: añadir un servidor o importarlos de ~/.ssh/config.
struct AddServerButtons: View {
    let onRequest: (ServerSidebarRequest) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button { onRequest(.add) } label: {
                Label("Añadir servidor", systemImage: "plus")
            }
            .help("Añadir un servidor por SSH")
            Spacer(minLength: 4)
            Button { onRequest(.importSSHConfig) } label: {
                Label("Importar de ~/.ssh/config", systemImage: "square.and.arrow.down")
                    .labelStyle(.iconOnly)
            }
            .help("Importar servidores de ~/.ssh/config")
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}
