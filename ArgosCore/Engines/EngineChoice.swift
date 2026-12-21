//
//  EngineChoice.swift
//  ArgosCore
//
//  Con qué motor va un encargo en agente (Argos 3.0, fase 5, paso 3): uno concreto o
//  «Automático», que deja la elección al despachador del servidor en el momento de lanzarlo
//  (`pick_engine` en `ClaudeTaskScript`: el motor libre con menos cuota gastada). Las opciones
//  salen de los motores que permite el proyecto (`ProjectEngines`).
//

import Foundation

enum EngineChoice: Hashable, Sendable {
    case automatic
    case engine(AgentEngine)

    var title: String {
        switch self {
        case .automatic: return String(localized: "Automático")
        case .engine(let engine): return engine.title
        }
    }

    /// Lo que se ofrece: «Automático» si el proyecto permite más de un motor, y cada uno.
    static func options(allowed: [AgentEngine]) -> [EngineChoice] {
        let engines = ordered(allowed)
        return (engines.count > 1 ? [.automatic] : []) + engines.map(EngineChoice.engine)
    }

    /// La elección que vale con esos motores: la misma si sigue permitida; si no, la primera
    /// opción («Automático» o el único motor).
    func effective(allowed: [AgentEngine]) -> EngineChoice {
        let options = Self.options(allowed: allowed)
        return options.contains(self) ? self : options.first ?? .engine(.claude)
    }

    /// Motores entre los que puede ir el encargo, en orden de preferencia (el primero es el que
    /// usa un despachador anterior, que no sabe elegir).
    func candidates(allowed: [AgentEngine]) -> [AgentEngine] {
        switch effective(allowed: allowed) {
        case .automatic: return Self.ordered(allowed)
        case .engine(let engine): return [engine]
        }
    }

    /// Sin repetidos y en el orden de siempre (Claude primero); sin ninguno, Claude.
    private static func ordered(_ engines: [AgentEngine]) -> [AgentEngine] {
        let result = AgentEngine.allCases.filter(engines.contains)
        return result.isEmpty ? [.claude] : result
    }
}
