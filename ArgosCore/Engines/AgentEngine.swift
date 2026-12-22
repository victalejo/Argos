//
//  AgentEngine.swift
//  ArgosCore
//
//  El CLI de agente con el que corre un encargo o un agente persistente (Argos 3.0, fase 5:
//  «motores»). Claude Code es el de siempre; después llegaron Codex, OpenCode y Muse Code. Viaja como
//  texto en `meta` (encargo) y en `meta.json` (agente) solo cuando no es Claude, así que las
//  versiones anteriores, que no lo conocen, siguen viendo lo de siempre.
//

import Foundation

enum AgentEngine: String, CaseIterable, Sendable, Hashable {
    case claude
    case codex
    case opencode
    case muse

    /// Un valor guardado: sin él, Claude (todo lo anterior a los motores); con uno que esta
    /// versión no conoce, `nil` (no se lanza ni se reanuda con otro motor).
    init?(storedValue: String?) {
        guard let storedValue, !storedValue.isEmpty else { self = .claude; return }
        self.init(rawValue: storedValue)
    }

    /// Lo que se guarda: nada para Claude (formatos de siempre).
    var storedValue: String? { self == .claude ? nil : rawValue }

    /// Nombre del producto: no se traduce.
    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .opencode: return "OpenCode"
        case .muse: return "Muse Code"
        }
    }

    /// Nombre del binario en el servidor.
    var binary: String { rawValue }

    /// Se sabe cuánta cuota lleva gastada (y por eso tiene freno y cuenta en el reparto por
    /// uso). OpenCode no lo dice: en automático solo va cuando los demás están frenados.
    var measuresQuota: Bool { self != .opencode }

    /// Su CLI en Motores (`nil` para Claude, que tiene su propia sonda).
    var cli: EngineCLI? { EngineCLI(rawValue: rawValue) }

    /// El error de no encontrar su binario en el servidor.
    var missingError: PersistentAgentError {
        switch self {
        case .claude: return .claudeMissing
        case .codex: return .codexMissing
        case .opencode: return .opencodeMissing
        case .muse: return .museMissing
        }
    }
}
