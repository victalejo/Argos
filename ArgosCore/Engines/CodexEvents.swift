//
//  CodexEvents.swift
//  ArgosCore
//
//  Traduce los eventos JSONL de `codex exec --json` (los que deja en el log del agente
//  `CodexAgentScript`) a los mismos eventos que los de Claude, para que la conversación,
//  los avisos y el resumen se pinten igual. Solo los elementos (`item.*`): el principio y
//  el final del turno los marcan las líneas `user` y `result` que escribe el script.
//
//  Formato: `codex-rs/exec/src/exec_events.rs` (consultado el 2026-12-21).
//

import Foundation

enum CodexEvents {

    static func event(type: String, item: [String: JSONValue]?) -> AgentStreamEvent {
        guard let item, let kind = item["type"]?.stringValue else { return .ignored(type: type, subtype: nil) }
        let id = item["id"]?.stringValue ?? ""
        let event = type == "item.started" ? started(kind, id: id, item: item) : completed(kind, id: id, item: item)
        return event ?? .ignored(type: type, subtype: kind)
    }

    /// Las herramientas aparecen al empezar (su resultado llega al completarse).
    private static func started(_ kind: String, id: String, item: [String: JSONValue]) -> AgentStreamEvent? {
        switch kind {
        case "command_execution":
            let command = item["command"]?.stringValue ?? ""
            return .assistant([.toolUse(id: id, name: "Bash", input: .object(["command": .string(command)]))])
        case "web_search":
            let query = item["query"]?.stringValue ?? ""
            return .assistant([.toolUse(id: id, name: "WebSearch", input: .object(["query": .string(query)]))])
        case "mcp_tool_call":
            let name = "mcp__\(item["server"]?.stringValue ?? "")__\(item["tool"]?.stringValue ?? "")"
            return .assistant([.toolUse(id: id, name: name, input: item["arguments"] ?? .object([:]))])
        default:
            return nil
        }
    }

    private static func completed(_ kind: String, id: String, item: [String: JSONValue]) -> AgentStreamEvent? {
        let status = item["status"]?.stringValue
        switch kind {
        case "agent_message":
            guard let text = item["text"]?.stringValue, !text.isEmpty else { return nil }
            return .assistant([.text(text)])
        case "reasoning":
            guard let text = item["text"]?.stringValue, !text.isEmpty else { return nil }
            return .assistant([.thinking(text)])
        case "command_execution":
            var exitCode = 0
            if case .int(let code)? = item["exit_code"] { exitCode = code }
            let failed = status != "completed" || exitCode != 0
            return .user([.toolResult(toolUseID: id, text: item["aggregated_output"]?.stringValue ?? "", isError: failed)])
        case "mcp_tool_call":
            let error = item["error"]?["message"]?.stringValue
            return .user([.toolResult(toolUseID: id, text: error ?? "", isError: status == "failed")])
        case "file_change":
            // Solo llega al completarse: cada archivo, como la herramienta de Claude que lo haría.
            let changes = item["changes"]?.arrayValue ?? []
            let blocks: [AgentContentBlock] = changes.enumerated().compactMap { index, change in
                guard let path = change["path"]?.stringValue else { return nil }
                let name = change["kind"]?.stringValue == "add" ? "Write" : "Edit"
                return .toolUse(id: "\(id)-\(index)", name: name, input: .object(["file_path": .string(path)]))
            }
            return blocks.isEmpty ? nil : .assistant(blocks)
        case "todo_list":
            let todos: [JSONValue] = (item["items"]?.arrayValue ?? []).map { entry in
                let done = entry["completed"]?.boolValue == true
                return .object([
                    "content": .string(entry["text"]?.stringValue ?? ""),
                    "status": .string(done ? "completed" : "pending"),
                ])
            }
            return .assistant([.toolUse(id: id, name: "TodoWrite", input: .object(["todos": .array(todos)]))])
        default:
            return nil
        }
    }
}
