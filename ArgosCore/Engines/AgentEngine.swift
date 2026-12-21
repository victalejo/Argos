//
//  AgentEngine.swift
//  ArgosCore
//
//  El CLI de agente con el que corre un encargo o un agente persistente (Argos 3.0, fase 5:
//  «motores»). Claude Code es el de siempre; Codex es el primero que se añade. Viaja como
//  texto en `meta` (encargo) y en `meta.json` (agente) solo cuando no es Claude, así que las
//  versiones anteriores, que no lo conocen, siguen viendo lo de siempre.
//

import Foundation

enum AgentEngine: String, CaseIterable, Sendable, Hashable {
    case claude
    case codex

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
        }
    }

    /// Nombre del binario en el servidor.
    var binary: String { rawValue }
}
