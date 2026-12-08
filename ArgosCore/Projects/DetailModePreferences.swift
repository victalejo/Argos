//
//  DetailModePreferences.swift
//  Argos
//
//  Con qué pestaña (Terminal, Archivos, Cambios, Agente) se abre un proyecto: la que se
//  eligió en el propio proyecto y, si no, la de Ajustes (por defecto, la última que se usó
//  en él). Sin nada guardado, el terminal.
//  Si tocaría el agente pero ya se sabe que el servidor no tiene Claude listo, también el
//  terminal: no se abre un proyecto directamente en una tarjeta de error. Se guarda en
//  este dispositivo; nunca en `projects.json`, que comparten los demás clientes.
//

import Foundation

/// Dónde se abre un proyecto (Ajustes o el propio proyecto).
enum DetailModeOnOpen: String, CaseIterable, Sendable {
    case lastUsed
    case terminal
    case files
    case changes
    case agent

    var title: String {
        switch self {
        case .lastUsed: return String(localized: "La última que usaste")
        case .terminal: return String(localized: "Terminal")
        case .files: return String(localized: "Archivos")
        case .changes: return String(localized: "Cambios")
        case .agent: return String(localized: "Agente")
        }
    }
}

enum DetailModePreferences {

    /// Sin puntos: `UserDefaults` observa las claves como rutas KVO.
    static let onOpenKey = "detailModeOnOpen"
    /// Diccionario `[clave de sesión: nombre del modo]`.
    static let lastUsedKey = "lastDetailMode"
    /// Diccionario `[servidor:id del proyecto: DetailModeOnOpen]`; sin entrada, sigue Ajustes.
    static let projectChoicesKey = "detailModeOnOpenByProject"
    static let fallbackOnOpen = DetailModeOnOpen.lastUsed

    // MARK: - Nombres estables (lo que se guarda)

    static func name(of mode: DetailMode) -> String {
        switch mode {
        case .terminal: return "terminal"
        case .files: return "files"
        case .changes: return "changes"
        case .agent: return "agent"
        }
    }

    /// `nil` si el nombre no se reconoce (otra versión de la app, edición externa).
    static func mode(named name: String) -> DetailMode? {
        switch name {
        case "terminal": return .terminal
        case "files": return .files
        case "changes": return .changes
        case "agent": return .agent
        default: return nil
        }
    }

    // MARK: - Lógica pura

    /// La sesión en base64: los nombres de tmux pueden llevar caracteres raros.
    static func projectKey(serverID: UUID, sessionName: String) -> String {
        "\(serverID.uuidString):\(Data(sessionName.utf8).base64EncodedString())"
    }

    /// Por id: sobrevive a renombrar el proyecto (que cambia el nombre de su sesión).
    static func projectChoiceKey(serverID: UUID, projectID: UUID) -> String {
        "\(serverID.uuidString):\(projectID.uuidString)"
    }

    static func storedOnOpen(_ stored: String?) -> DetailModeOnOpen {
        stored.flatMap(DetailModeOnOpen.init(rawValue:)) ?? fallbackOnOpen
    }

    /// Modo con el que se abre un proyecto: lo del proyecto manda sobre Ajustes. Una
    /// elección de proyecto que no se reconoce se ignora (sigue Ajustes).
    static func resolve(
        projectChoice: String? = nil,
        onOpen: DetailModeOnOpen,
        lastUsed: String?,
        claudeUnavailable: Bool
    ) -> DetailMode {
        let choice = projectChoice.flatMap(DetailModeOnOpen.init(rawValue:)) ?? onOpen
        let wanted: DetailMode
        switch choice {
        case .terminal: wanted = .terminal
        case .files: wanted = .files
        case .changes: wanted = .changes
        case .agent: wanted = .agent
        case .lastUsed: wanted = lastUsed.flatMap(mode(named:)) ?? .terminal
        }
        if wanted == .agent && claudeUnavailable { return .terminal }
        return wanted
    }

    // MARK: - UserDefaults

    static func onOpen(defaults: UserDefaults = .standard) -> DetailModeOnOpen {
        storedOnOpen(defaults.string(forKey: onOpenKey))
    }

    /// `projectID`: el del proyecto de esa sesión (`nil` en una sesión suelta).
    static func initialMode(
        serverID: UUID,
        sessionName: String,
        projectID: UUID? = nil,
        claudeUnavailable: Bool = false,
        defaults: UserDefaults = .standard
    ) -> DetailMode {
        let stored = defaults.dictionary(forKey: lastUsedKey) as? [String: String]
        return resolve(
            projectChoice: projectID.flatMap { projectChoice(serverID: serverID, projectID: $0, defaults: defaults) }?.rawValue,
            onOpen: onOpen(defaults: defaults),
            lastUsed: stored?[projectKey(serverID: serverID, sessionName: sessionName)],
            claudeUnavailable: claudeUnavailable
        )
    }

    /// Lo llama la vista cuando el USUARIO cambia de pestaña (no los avisos ni los atajos).
    static func recordLastUsed(
        _ mode: DetailMode,
        serverID: UUID,
        sessionName: String,
        defaults: UserDefaults = .standard
    ) {
        var stored = defaults.dictionary(forKey: lastUsedKey) as? [String: String] ?? [:]
        let key = projectKey(serverID: serverID, sessionName: sessionName)
        let name = name(of: mode)
        guard stored[key] != name else { return }
        stored[key] = name
        defaults.set(stored, forKey: lastUsedKey)
    }

    /// Elección guardada en el proyecto; `nil` si sigue Ajustes (o no se reconoce).
    static func projectChoice(serverID: UUID, projectID: UUID, defaults: UserDefaults = .standard) -> DetailModeOnOpen? {
        let stored = defaults.dictionary(forKey: projectChoicesKey) as? [String: String]
        return stored?[projectChoiceKey(serverID: serverID, projectID: projectID)].flatMap(DetailModeOnOpen.init(rawValue:))
    }

    /// `nil`: el proyecto vuelve a seguir Ajustes.
    static func setProjectChoice(
        _ choice: DetailModeOnOpen?,
        serverID: UUID,
        projectID: UUID,
        defaults: UserDefaults = .standard
    ) {
        var stored = defaults.dictionary(forKey: projectChoicesKey) as? [String: String] ?? [:]
        let key = projectChoiceKey(serverID: serverID, projectID: projectID)
        guard stored[key] != choice?.rawValue else { return }
        stored[key] = choice?.rawValue
        defaults.set(stored, forKey: projectChoicesKey)
    }

    /// Olvida los proyectos de un servidor eliminado.
    static func forget(serverID: UUID, defaults: UserDefaults = .standard) {
        let prefix = "\(serverID.uuidString):"
        for key in [lastUsedKey, projectChoicesKey] {
            guard var stored = defaults.dictionary(forKey: key) as? [String: String] else { continue }
            let before = stored.count
            stored = stored.filter { !$0.key.hasPrefix(prefix) }
            if stored.count != before { defaults.set(stored, forKey: key) }
        }
    }
}
