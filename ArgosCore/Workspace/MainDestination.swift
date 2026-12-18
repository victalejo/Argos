//
//  MainDestination.swift
//  ArgosCore
//
//  Adónde mira la ventana de Argos: las vistas de la oficina (Hoy, Bandeja, Pendientes,
//  Oficina —con Fuentes y Motores debajo— y Confianza) o un proyecto o sesión. En el Mac es la
//  selección de la barra lateral; en el iPhone/iPad, la pestaña raíz (los proyectos viven en
//  «Proyectos»; Fuentes y Motores se abren desde Oficina).
//

import Foundation

enum MainDestination: Hashable, Sendable {
    case today
    case inbox
    case pending
    case office
    case sources
    case engines
    case notices
    case trust
    case session(SessionHandle)

    /// Las vistas fijas de primer nivel, en el orden de la barra lateral.
    static let views: [MainDestination] = [.today, .inbox, .pending, .office, .trust]
    /// Las que cuelgan de Oficina en la barra lateral del Mac.
    static let officeViews: [MainDestination] = [.sources, .engines, .notices]

    var title: String {
        switch self {
        case .today: return String(localized: "Hoy")
        case .inbox: return String(localized: "Bandeja")
        case .pending: return String(localized: "Pendientes")
        case .office: return String(localized: "Oficina")
        case .sources: return String(localized: "Fuentes")
        case .engines: return String(localized: "Motores")
        case .notices: return String(localized: "Avisos")
        case .trust: return String(localized: "Confianza")
        case .session(let handle): return handle.sessionID
        }
    }

    var symbol: String {
        switch self {
        case .today: return "sun.max"
        case .inbox: return "tray"
        case .pending: return "checklist"
        case .office: return "building.2"
        case .sources: return "antenna.radiowaves.left.and.right"
        case .engines: return "cpu"
        case .notices: return "bell.badge"
        case .trust: return "checkmark.shield"
        case .session: return "folder"
        }
    }

    /// El filtro de tareas de las vistas que son listas de tareas.
    var taskFilter: WorkTaskFilter? {
        switch self {
        case .today: return .today
        case .inbox: return .inbox
        case .pending: return .open
        case .office, .sources, .engines, .notices, .trust, .session: return nil
        }
    }

    var session: SessionHandle? {
        if case .session(let handle) = self { return handle }
        return nil
    }

    // MARK: - Lo que se recuerda entre arranques (solo las vistas fijas)

    /// Nombre estable de una vista fija; un proyecto se recuerda aparte (servidor y sesión).
    var storageName: String? {
        switch self {
        case .today: return "today"
        case .inbox: return "inbox"
        case .pending: return "pending"
        case .office: return "office"
        case .sources: return "sources"
        case .engines: return "engines"
        case .notices: return "notices"
        case .trust: return "trust"
        case .session: return nil
        }
    }

    init?(storageName: String) {
        guard let view = (Self.views + Self.officeViews).first(where: { $0.storageName == storageName }) else { return nil }
        self = view
    }
}

/// Pestañas de un proyecto en el Mac: las del trabajo de la oficina (Tareas, Secretos,
/// Memoria) junto a los modos de siempre (`DetailMode`), que siguen siendo lo que se
/// recuerda y lo que piden los avisos.
enum ProjectTab: Hashable, Sendable, CaseIterable {
    case tasks
    case agents
    case terminal
    case files
    case changes
    case secrets
    case memory

    init(_ mode: DetailMode) {
        switch mode {
        case .terminal: self = .terminal
        case .files: self = .files
        case .changes: self = .changes
        case .agent: self = .agents
        }
    }

    /// El modo de siempre que muestra esta pestaña (nil en las de la oficina).
    var detailMode: DetailMode? {
        switch self {
        case .terminal: return .terminal
        case .files: return .files
        case .changes: return .changes
        case .agents: return .agent
        case .tasks, .secrets, .memory: return nil
        }
    }

    /// Las pestañas de la oficina solo tienen sentido en un proyecto (no en una sesión suelta).
    var needsProject: Bool { detailMode == nil }

    var title: String {
        switch self {
        case .tasks: return String(localized: "Tareas")
        case .agents: return String(localized: "Agentes")
        case .terminal: return String(localized: "Terminal")
        case .files: return String(localized: "Archivos")
        case .changes: return String(localized: "Cambios")
        case .secrets: return String(localized: "Secretos")
        case .memory: return String(localized: "Memoria")
        }
    }

    var symbol: String {
        switch self {
        case .tasks: return "checklist"
        case .agents: return "sparkles"
        case .terminal: return "terminal"
        case .files: return "folder"
        case .changes: return "arrow.triangle.branch"
        case .secrets: return "key"
        case .memory: return "brain"
        }
    }

    /// Las pestañas que se ven, en orden: sin proyecto, solo las de siempre.
    static func visible(hasProject: Bool) -> [ProjectTab] {
        allCases.filter { hasProject || !$0.needsProject }
    }
}
