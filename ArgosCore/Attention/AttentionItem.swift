//
//  AttentionItem.swift
//  ArgosCore
//
//  Un elemento de la bandeja de atención: algo, en cualquier servidor, que espera al
//  usuario. Sabe qué es (por urgencia), a dónde lleva y si pide una respuesta (los que
//  la piden cuentan en la insignia del Dock; los informativos, no).
//

import Foundation

/// Qué espera al usuario, de más a menos urgente.
enum AttentionKind: Int, CaseIterable, Comparable, Sendable {
    /// Claude espera respuesta o permiso en una ventana de tmux.
    case claudeWaiting
    /// Claude hizo una pregunta con opciones (`argos ask`) y espera la respuesta con un plazo.
    case claudeQuestion
    /// Una conversación del panel Agente tiene un permiso pendiente.
    case agentPermission
    /// Claude avisó de algo urgente (`argos notify --urgent`).
    case claudeUrgentNotice
    /// Falló el CI de un push vigilado.
    case ciFailed
    /// El revisor automático bloqueó el push de un encargo.
    case reviewBlocked
    /// Claude pide abrir un puerto en este dispositivo.
    case portRequest
    /// Un envío («Enviar al Mac / al servidor») falló.
    case syncFailed
    /// La cola de encargos de un proyecto se frenó por su presupuesto.
    case budgetPaused
    /// Un envío terminó.
    case syncFinished
    /// Claude avisó de algo (`argos notify`).
    case claudeNotice
    /// Claude terminó y aún no se ha mirado.
    case claudeDone

    static func < (lhs: AttentionKind, rhs: AttentionKind) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Pide una respuesta del usuario (cuenta en la insignia del Dock).
    var needsResponse: Bool {
        switch self {
        case .claudeWaiting, .claudeQuestion, .agentPermission, .portRequest, .reviewBlocked: return true
        case .claudeUrgentNotice, .claudeNotice, .ciFailed, .syncFailed, .budgetPaused, .syncFinished, .claudeDone:
            return false
        }
    }

    /// Símbolo (siempre acompañado de texto: nada depende solo del color).
    var systemImage: String {
        switch self {
        case .claudeWaiting: return "hand.raised.fill"
        case .claudeQuestion: return "questionmark.bubble.fill"
        case .agentPermission: return "lock.shield"
        case .claudeUrgentNotice: return "exclamationmark.bubble.fill"
        case .claudeNotice: return "text.bubble"
        case .ciFailed: return "xmark.octagon"
        case .reviewBlocked: return "exclamationmark.shield"
        case .portRequest: return "network"
        case .syncFailed: return "exclamationmark.arrow.triangle.2.circlepath"
        case .budgetPaused: return "gauge.with.needle"
        case .syncFinished: return "checkmark.circle"
        case .claudeDone: return "checkmark.seal"
        }
    }

    /// Nombre del tipo para VoiceOver y para el resumen.
    var label: String {
        switch self {
        case .claudeWaiting: return String(localized: "Claude espera tu respuesta")
        case .claudeQuestion: return String(localized: "Claude te pregunta")
        case .agentPermission: return String(localized: "Permiso pendiente del agente")
        case .claudeUrgentNotice: return String(localized: "Aviso urgente de Claude")
        case .claudeNotice: return String(localized: "Aviso de Claude")
        case .ciFailed: return String(localized: "Falló el CI")
        case .reviewBlocked: return String(localized: "El revisor bloqueó el push")
        case .portRequest: return String(localized: "Claude quiere abrir un puerto")
        case .syncFailed: return String(localized: "Falló un envío")
        case .budgetPaused: return String(localized: "Encargos en pausa por presupuesto")
        case .syncFinished: return String(localized: "Envío terminado")
        case .claudeDone: return String(localized: "Claude terminó")
        }
    }
}

/// A dónde lleva elegir el elemento.
enum AttentionDestination: Equatable, Hashable, Sendable {
    /// Terminal de la sesión (y su ventana de tmux, si se sabe).
    case terminal(SessionHandle, window: Int?)
    /// Pestaña del panel Agente.
    case agent(SessionHandle, tabID: UUID)
    /// Un agente persistente del servidor (se abre en una pestaña del panel Agente).
    case persistentAgent(serverID: Server.ID, agentID: String)
    /// Un modo concreto del proyecto (p. ej. «Cambios» para el CI).
    case project(SessionHandle, mode: DetailMode)
    /// El servidor (sin proyecto concreto).
    case server(Server.ID)
    /// La hoja del envío de un proyecto.
    case sync(serverID: Server.ID, projectID: UUID)
    /// Un encargo que bloqueó el revisor (con su proyecto, si se conoce).
    case taskReview(serverID: Server.ID, block: ClaudeTaskReviewBlock, session: String?)
}

struct AttentionItem: Identifiable, Equatable, Hashable, Sendable {
    /// Estable mientras dure lo que representa (para recorrer la bandeja y descartar).
    let id: String
    let kind: AttentionKind
    let serverID: Server.ID
    /// Lo principal: el proyecto o la sesión («web», «api · ventana 2»).
    let title: String
    /// Lo secundario: qué pasa («Necesita permiso», «Puerto 3000 · La web»…).
    let detail: String
    let destination: AttentionDestination
    /// La pregunta, si es de Claude (`.claudeQuestion`): la fila muestra sus botones y el
    /// destino es su contexto («Ver contexto»).
    var question: ClaudeAsk? = nil
    /// El aviso, si es de Claude (`.claudeNotice`/`.claudeUrgentNotice`): abrirlo o
    /// marcarlo lo da por leído en el servidor.
    var note: ClaudeNote? = nil
    /// Respuesta a una pregunta de Claude que no salió de Argos (abrirla la da por vista).
    var forgedAnswer: ClaudeAskAnswerRecord? = nil

    var needsResponse: Bool { kind.needsResponse }

    /// Frase completa para VoiceOver.
    func accessibilityLabel(serverName: String) -> String {
        String(localized: "\(kind.label): \(title), \(detail), en \(serverName)")
    }
}
