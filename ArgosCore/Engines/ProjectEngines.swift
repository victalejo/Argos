//
//  ProjectEngines.swift
//  ArgosCore
//
//  Motores que puede usar un proyecto en sus encargos en agente (lógica pura): la clave
//  `engines` de su entrada de `projects.json`, una lista de nombres:
//      "engines": ["claude", "codex"]
//  Sin clave, todos (también los que lleguen en versiones futuras). Cambio ADITIVO sin subir
//  `version`, como la memoria (`ProjectMemory`): las versiones publicadas conservan las claves
//  que no conocen. Los nombres que esta versión no conoce se conservan al guardar; una lista sin
//  ningún motor conocido vale como «todos» (no deja al proyecto sin motor).
//

import Foundation

enum ProjectEnginesError: LocalizedError, Equatable {
    case unreadable
    case projectNotFound
    case noEngine

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return String(localized: "Los motores del proyecto tienen en el servidor un formato que esta versión de Argos no entiende; no se han cambiado. Actualiza Argos.")
        case .projectNotFound:
            return String(localized: "El proyecto ya no está en el servidor.")
        case .noEngine:
            return String(localized: "El proyecto necesita al menos un motor.")
        }
    }
}

struct ProjectEngines: Equatable, Sendable {
    /// En el orden de siempre (Claude primero).
    var allowed: [AgentEngine]
    /// Nombres guardados que esta versión no conoce: se conservan.
    var unknown: [String]
    /// La clave existe pero no es una lista: se lee como «todos» y no se reescribe.
    var isWritable: Bool

    static let key = "engines"
    static let all = ProjectEngines(allowed: AgentEngine.allCases, unknown: [], isWritable: true)
    static let maxUnknown = 20

    static func parse(_ value: JSONValue?) -> ProjectEngines {
        guard let value else { return .all }
        guard let items = value.arrayValue else {
            return ProjectEngines(allowed: AgentEngine.allCases, unknown: [], isWritable: false)
        }
        var known = Set<AgentEngine>()
        var unknown: [String] = []
        for name in items.compactMap(\.stringValue) {
            if let engine = AgentEngine(rawValue: name) {
                known.insert(engine)
            } else if !unknown.contains(name), unknown.count < maxUnknown, name.count <= 40 {
                unknown.append(name)
            }
        }
        let allowed = AgentEngine.allCases.filter(known.contains)
        return ProjectEngines(allowed: allowed.isEmpty ? AgentEngine.allCases : allowed, unknown: unknown, isWritable: true)
    }

    /// `nil` cuando vale lo mismo que no tener la clave (todos, sin nombres desconocidos).
    var json: JSONValue? {
        if Set(allowed) == Set(AgentEngine.allCases) && unknown.isEmpty { return nil }
        let names = AgentEngine.allCases.filter(allowed.contains).map(\.rawValue) + unknown
        return .array(names.map(JSONValue.string))
    }

    func allows(_ engine: AgentEngine) -> Bool { allowed.contains(engine) }

    /// Permite o quita un motor; nunca deja el proyecto sin ninguno.
    func setting(_ engine: AgentEngine, allowed isAllowed: Bool) throws -> ProjectEngines {
        var engines = Set(allowed)
        if isAllowed { engines.insert(engine) } else { engines.remove(engine) }
        guard !engines.isEmpty else { throw ProjectEnginesError.noEngine }
        var copy = self
        copy.allowed = AgentEngine.allCases.filter(engines.contains)
        return copy
    }
}

extension ProjectsDocument {

    /// Motores de cada proyecto que los limita (o que no se pueden leer).
    var allProjectEngines: [UUID: ProjectEngines] {
        var result: [UUID: ProjectEngines] = [:]
        for case .valid(let project, let raw) in entries where result[project.id] == nil && raw[ProjectEngines.key] != nil {
            result[project.id] = ProjectEngines.parse(raw[ProjectEngines.key])
        }
        return result
    }

    func updatingEngines(projectID: UUID, _ change: (ProjectEngines) throws -> ProjectEngines) throws -> ProjectsDocument {
        guard !isNewerThanSupported else { throw ProjectError.newerFormat(version) }
        guard let index = entries.firstIndex(where: { if case .valid(let project, _) = $0 { return project.id == projectID } else { return false } }),
              case .valid(let project, var raw) = entries[index]
        else { throw ProjectEnginesError.projectNotFound }
        let current = ProjectEngines.parse(raw[ProjectEngines.key])
        guard current.isWritable else { throw ProjectEnginesError.unreadable }
        raw[ProjectEngines.key] = try change(current).json
        var copy = self
        copy.entries[index] = .valid(project, raw: raw)
        return copy
    }
}
