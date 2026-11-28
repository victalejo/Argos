//
//  ClaudeOrigin.swift
//  ArgosCore
//
//  Desde dónde habló Claude con `argos ask` o `argos notify` (lógica pura): carpeta,
//  panel/sesión/ventana de tmux, agente persistente y encargo. Viene del servidor: se valida.
//

import Foundation

struct ClaudeOrigin: Equatable, Hashable, Sendable, Codable {
    /// Carpeta (absoluta).
    var directory: String?
    var pane: String?
    var session: String?
    var window: Int?
    var agentID: String?
    /// Encargo en curso (`<proyecto>/<seq>-<id>`).
    var taskRef: String?

    init(
        directory: String? = nil, pane: String? = nil, session: String? = nil,
        window: Int? = nil, agentID: String? = nil, taskRef: String? = nil
    ) {
        self.directory = directory
        self.pane = pane
        self.session = session
        self.window = window
        self.agentID = agentID
        self.taskRef = taskRef
    }

    /// Claves `dir`, `pane`, `session`, `window`, `agent` y `task` de un archivo clave=valor.
    init(_ fields: ClaudeAsk.Fields) {
        let dir = ClaudeAsk.clean(fields.first("dir"), max: 1000)
        directory = dir.hasPrefix("/") ? dir : nil
        pane = fields.first("pane").flatMap(Self.pane)
        session = Self.optional(ClaudeAsk.clean(fields.first("session"), max: 200))
        window = fields.first("window").flatMap(Int.init).flatMap { (0...9999).contains($0) ? $0 : nil }
        agentID = fields.first("agent").flatMap { PersistentAgentScript.isValidID($0) ? $0 : nil }
        taskRef = Self.optional(ClaudeAsk.clean(fields.first("task"), max: 300))
    }

    private static func optional(_ text: String) -> String? { text.isEmpty ? nil : text }

    private static func pane(_ raw: String) -> String? {
        guard raw.count > 1, raw.count <= 16, raw.hasPrefix("%"),
              raw.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return raw
    }
}
