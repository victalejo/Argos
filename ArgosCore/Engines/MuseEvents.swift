//
//  MuseEvents.swift
//  ArgosCore
//
//  Traduce los registros de Muse Code que deja en el log del agente `MuseAgentScript`
//  (`"type":"muse"` y su `payload_type`) a los mismos eventos que los de Claude. Solo llegan
//  los que se pintan:
//   - `tool.result`: la herramienta y su resultado a la vez (Muse no da la entrada aparte: la
//     orden de `bash` viene dentro de su resultado, que es JSON);
//   - `run.terminal.completed`: la respuesta del turno.
//  El principio y el final del turno los marcan las líneas `user` y `result` del script.
//
//  Formato: `muse` 1.5 (probado el 2026-12-21).
//

import Foundation

enum MuseEvents {

    static let type = "muse"

    static func event(_ object: [String: JSONValue]) -> AgentStreamEvent {
        let kind = object["payload_type"]?.stringValue
        let payload = object["payload"]?.objectValue ?? [:]
        switch kind {
        case "tool.result"?:
            return tool(payload)
        case "run.terminal.completed"?:
            if let text = payload["text"]?.stringValue, !text.isEmpty { return .assistant([.text(text)]) }
        default:
            break
        }
        return .ignored(type: type, subtype: kind)
    }

    private static func tool(_ payload: [String: JSONValue]) -> AgentStreamEvent {
        let id = payload["call_id"]?.stringValue ?? ""
        let facts = payload["correlation_facts"]
        let tool = facts?["tool_name"]?.stringValue ?? "tool"
        let failed = facts?["outcome"]?.stringValue.map { $0 != "success" } ?? false
        var text = payload["text"]?.stringValue ?? ""
        var input: [String: JSONValue] = [:]
        let name: String
        switch tool {
        case "bash":
            name = "Bash"
            // El resultado es JSON con la orden y su salida.
            if let data = text.data(using: .utf8),
               let result = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue {
                if let command = result["command"] { input["command"] = command }
                if let output = result["output"]?.stringValue { text = output }
            }
        case "read_file":
            name = "Read"
        case "write_file":
            name = "Write"
        case "edit_file", "apply_patch":
            name = "Edit"
        case "grep":
            name = "Grep"
        case "glob":
            name = "Glob"
        default:
            name = tool
        }
        return .assistant([.toolUse(id: id, name: name, input: .object(input)),
                           .toolResult(toolUseID: id, text: text, isError: failed)])
    }
}
