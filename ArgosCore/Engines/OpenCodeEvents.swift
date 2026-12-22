//
//  OpenCodeEvents.swift
//  ArgosCore
//
//  Traduce los eventos de OpenCode que deja en el log del agente `OpenCodeAgentScript` (con el
//  tipo cambiado a `opencode.<tipo>`) a los mismos eventos que los de Claude, para que la
//  conversación, los avisos y el resumen se pinten igual. El principio y el final del turno
//  los marcan las líneas `user` y `result` que escribe el script.
//
//  OpenCode da cada herramienta en un solo evento, ya terminada (`tool_use` con `state.input`
//  y `state.output`): sale como su uso y su resultado a la vez. Las herramientas se llaman como
//  las de Claude que hacen lo mismo, para que se resuman igual (`AgentToolSummary`).
//
//  Formato: `opencode` 2.6 (probado el 2026-12-21).
//

import Foundation

enum OpenCodeEvents {

    static let typePrefix = "opencode."

    static func event(type: String, object: [String: JSONValue]) -> AgentStreamEvent {
        let kind = String(type.dropFirst(typePrefix.count))
        let part = object["part"]?.objectValue ?? [:]
        switch kind {
        case "text":
            if let text = part["text"]?.stringValue, !text.isEmpty { return .assistant([.text(text)]) }
        case "reasoning":
            if let text = part["text"]?.stringValue, !text.isEmpty { return .assistant([.thinking(text)]) }
        case "tool_use":
            if let event = tool(part) { return event }
        default:
            break
        }
        return .ignored(type: type, subtype: nil)
    }

    private static func tool(_ part: [String: JSONValue]) -> AgentStreamEvent? {
        guard let tool = part["tool"]?.stringValue, let state = part["state"]?.objectValue else { return nil }
        let id = part["callID"]?.stringValue ?? part["id"]?.stringValue ?? ""
        let named = claudeTool(tool, input: state["input"]?.objectValue ?? [:])
        var blocks: [AgentContentBlock] = [.toolUse(id: id, name: named.name, input: .object(named.input))]
        let status = state["status"]?.stringValue
        guard status == "completed" || status == "error" else { return .assistant(blocks) }
        var failed = status == "error"
        let metadata: JSONValue? = state["metadata"]
        let exit: JSONValue? = metadata?["metadata"]?["exit"] ?? metadata?["exit"]
        if case .int(let code)? = exit, code != 0 { failed = true }
        let text = state["output"]?.stringValue ?? state["error"]?.stringValue ?? ""
        blocks.append(.toolResult(toolUseID: id, text: text, isError: failed))
        return .assistant(blocks)
    }

    /// La herramienta de Claude que hace lo mismo, con sus nombres de parámetros; las demás, tal
    /// cual.
    static func claudeTool(_ tool: String, input: [String: JSONValue]) -> (name: String, input: [String: JSONValue]) {
        let path: JSONValue? = input["path"] ?? input["filePath"] ?? input["file_path"]
        func with(_ name: String, _ pairs: [(String, JSONValue?)]) -> (name: String, input: [String: JSONValue]) {
            var result: [String: JSONValue] = [:]
            for (key, value) in pairs { if let value { result[key] = value } }
            return (name, result)
        }
        switch tool {
        case "shell", "bash":
            return with("Bash", [("command", input["command"]), ("description", input["description"])])
        case "read":
            return with("Read", [("file_path", path)])
        case "write":
            return with("Write", [("file_path", path), ("content", input["content"])])
        case "edit":
            return with("Edit", [("file_path", path), ("old_string", input["oldString"]), ("new_string", input["newString"])])
        case "glob":
            return with("Glob", [("pattern", input["pattern"]), ("path", path)])
        case "grep":
            return with("Grep", [("pattern", input["pattern"]), ("path", path)])
        case "webfetch":
            return with("WebFetch", [("url", input["url"])])
        case "todowrite":
            return ("TodoWrite", input)
        default:
            return (tool, input)
        }
    }
}
