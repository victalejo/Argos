//
//  AgentProtocol.swift
//  Argos
//
//  Codec puro del protocolo `stream-json` del CLI `claude`: decodifica líneas NDJSON
//  de stdout a `AgentStreamEvent` y construye los mensajes que se escriben en stdin
//  (prompt del usuario y respuestas de permiso). Sin estado ni dependencias de red/UI:
//  totalmente testeable. Ver memoria `argos-claude-agent-protocol`.
//

import Foundation

/// Decisión del usuario ante una solicitud de permiso de herramienta.
enum AgentPermissionDecision: Sendable, Equatable {
    /// Permite la herramienta, opcionalmente con el input (posiblemente ajustado).
    case allow(updatedInput: JSONValue)
    /// Deniega la herramienta con un mensaje para el modelo.
    case deny(message: String)
}

enum AgentProtocol {

    private static let decoder = JSONDecoder()
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        // Claves ordenadas → salida determinista (facilita tests). El orden de las
        // claves es irrelevante para el CLI.
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    // MARK: - Decodificación (stdout → eventos)

    /// Decodifica una línea NDJSON. Devuelve `nil` si la línea está vacía o no es
    /// JSON válido (p. ej. una línea parcial o ruido).
    static func decode(line: String) -> AgentStreamEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let value = try? decoder.decode(JSONValue.self, from: data),
              let object = value.objectValue,
              let type = object["type"]?.stringValue
        else { return nil }

        switch type {
        case "system":
            if object["subtype"]?.stringValue == "init" {
                return .initialized(AgentInit(
                    sessionID: object["session_id"]?.stringValue ?? "",
                    model: object["model"]?.stringValue
                ))
            }
            return .ignored(type: type, subtype: object["subtype"]?.stringValue)

        case "assistant":
            return .assistant(contentBlocks(from: object["message"]))

        case "user":
            let blocks = contentBlocks(from: object["message"])
            // Solo un prompt de PRIMER NIVEL escrito por el usuario conserva su texto (en
            // el agente persistente se pinta como burbuja suya). Los prompts que claude
            // pasa a sus subagentes (`parent_tool_use_id`) o los mensajes sintéticos/meta
            // no deben hacerse pasar por el usuario: de esos solo cuentan los resultados.
            let isSubagent = object["parent_tool_use_id"].map { $0 != .null } ?? false
            let isSynthetic = object["isMeta"]?.boolValue == true || object["isSynthetic"]?.boolValue == true
            guard isSubagent || isSynthetic else { return .user(blocks) }
            return .user(blocks.filter {
                if case .toolResult = $0 { return true }
                return false
            })

        case "control_request":
            return controlRequestEvent(object)

        case PersistentAgentScript.answeredEventType:
            // Marca que Argos anexa al log del agente persistente al responder un permiso:
            // al releer el log, ese permiso ya no está pendiente.
            if let requestID = object["request_id"]?.stringValue {
                return .permissionCancel(requestID: requestID)
            }
            return .ignored(type: type, subtype: nil)

        case "control_cancel_request":
            if let requestID = object["request_id"]?.stringValue {
                return .permissionCancel(requestID: requestID)
            }
            return .ignored(type: type, subtype: nil)

        case "result":
            return .result(AgentResult(
                subtype: object["subtype"]?.stringValue ?? "",
                isError: object["is_error"]?.boolValue ?? false,
                text: object["result"]?.stringValue,
                totalCostUSD: doubleValue(object["total_cost_usd"])
            ))

        case "rate_limit_event":
            return .rateLimit

        case "item.started", "item.completed":
            return CodexEvents.event(type: type, item: object["item"]?.objectValue)

        case MuseEvents.type:
            return MuseEvents.event(object)

        case _ where type.hasPrefix(OpenCodeEvents.typePrefix):
            return OpenCodeEvents.event(type: type, object: object)

        default:
            return .ignored(type: type, subtype: object["subtype"]?.stringValue)
        }
    }

    private static func controlRequestEvent(_ object: [String: JSONValue]) -> AgentStreamEvent {
        guard let request = object["request"]?.objectValue,
              request["subtype"]?.stringValue == "can_use_tool",
              let requestID = object["request_id"]?.stringValue,
              let toolName = request["tool_name"]?.stringValue
        else {
            return .ignored(type: "control_request", subtype: object["request"]?["subtype"]?.stringValue)
        }
        return .permissionRequest(AgentPermissionRequest(
            id: requestID,
            toolName: toolName,
            displayName: request["display_name"]?.stringValue,
            input: request["input"] ?? .object([:]),
            toolUseID: request["tool_use_id"]?.stringValue
        ))
    }

    /// Extrae los bloques de contenido de un `message` cuyo `content` puede ser una
    /// cadena (texto plano) o un array de bloques tipados.
    private static func contentBlocks(from message: JSONValue?) -> [AgentContentBlock] {
        guard let content = message?["content"] else { return [] }

        if let text = content.stringValue {
            return text.isEmpty ? [] : [.text(text)]
        }

        guard let items = content.arrayValue else { return [] }
        return items.compactMap(block(from:))
    }

    private static func block(from item: JSONValue) -> AgentContentBlock? {
        guard let object = item.objectValue,
              let type = object["type"]?.stringValue else { return nil }

        switch type {
        case "text":
            return .text(object["text"]?.stringValue ?? "")
        case "thinking":
            return .thinking(object["thinking"]?.stringValue ?? "")
        case "tool_use":
            guard let id = object["id"]?.stringValue,
                  let name = object["name"]?.stringValue else { return nil }
            return .toolUse(id: id, name: name, input: object["input"] ?? .object([:]))
        case "tool_result":
            guard let toolUseID = object["tool_use_id"]?.stringValue else { return nil }
            return .toolResult(
                toolUseID: toolUseID,
                text: flattenedText(object["content"]),
                isError: object["is_error"]?.boolValue ?? false
            )
        default:
            return nil
        }
    }

    /// Aplana el `content` de un tool_result (string o array de bloques de texto) a texto.
    private static func flattenedText(_ value: JSONValue?) -> String {
        guard let value else { return "" }
        if let text = value.stringValue { return text }
        guard let items = value.arrayValue else { return "" }
        return items.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    private static func doubleValue(_ value: JSONValue?) -> Double? {
        switch value {
        case .double(let number): return number
        case .int(let number): return Double(number)
        default: return nil
        }
    }

    // MARK: - Codificación (app → stdin)

    /// Construye la línea NDJSON de un mensaje de usuario (prompt).
    static func encodeUserMessage(text: String) -> String {
        encodeLine(.object([
            "type": .string("user"),
            "message": .object([
                "role": .string("user"),
                "content": .string(text)
            ])
        ]))
    }

    /// El mensaje de usuario para el agente de ese motor. Los que no son Claude lo recibe un
    /// script de shell (`CodexAgentScript`, `EngineAgentRunner`): el texto va además en base64
    /// (`argos_b64`) para que no tenga que interpretar JSON. Para Claude es la línea de siempre.
    static func encodeUserMessage(text: String, engine: AgentEngine) -> String {
        guard engine != .claude else { return encodeUserMessage(text: text) }
        return encodeLine(.object([
            "type": .string("user"),
            "message": .object([
                "role": .string("user"),
                "content": .string(text)
            ]),
            "argos_b64": .string(Data(text.utf8).base64EncodedString())
        ]))
    }

    /// Construye la línea NDJSON de la respuesta a una solicitud de permiso.
    static func encodePermissionResponse(
        requestID: String,
        decision: AgentPermissionDecision
    ) -> String {
        let inner: JSONValue
        switch decision {
        case .allow(let updatedInput):
            inner = .object(["behavior": .string("allow"), "updatedInput": updatedInput])
        case .deny(let message):
            inner = .object(["behavior": .string("deny"), "message": .string(message)])
        }
        return encodeLine(.object([
            "type": .string("control_response"),
            "response": .object([
                "subtype": .string("success"),
                "request_id": .string(requestID),
                "response": inner
            ])
        ]))
    }

    /// ¿Es `line` el `control_response` a la petición `requestID`?
    static func isControlResponse(_ line: String, to requestID: String) -> Bool {
        guard line.contains(requestID), line.contains("control_response"),
              let data = line.data(using: .utf8),
              let value = try? decoder.decode(JSONValue.self, from: data),
              value["type"]?.stringValue == "control_response"
        else { return false }
        return value["response"]?["request_id"]?.stringValue == requestID
    }

    /// Petición de control `interrupt` del protocolo stream-json (la que manda
    /// `interrupt()` del Agent SDK): corta el turno en curso sin cerrar la sesión; el CLI
    /// responde con un `control_response` y cierra el turno con un `result`.
    static func encodeInterrupt(requestID: String) -> String {
        encodeLine(.object([
            "type": .string("control_request"),
            "request_id": .string(requestID),
            "request": .object(["subtype": .string("interrupt")])
        ]))
    }

    private static func encodeLine(_ value: JSONValue) -> String {
        guard let data = try? encoder.encode(value),
              let string = String(data: data, encoding: .utf8) else { return "" }
        return string
    }
}

/// Acumula bytes de stdout y los parte en líneas completas (NDJSON). Mantiene el
/// resto incompleto entre llamadas. Puro y testeable.
struct NDJSONLineBuffer {
    private var buffer = Data()

    /// Añade un chunk de bytes y devuelve las líneas completas disponibles.
    mutating func append(_ bytes: [UInt8]) -> [String] {
        appendCountingBytes(bytes).compactMap(\.text)
    }

    /// Como `append`, pero cada línea completa trae los bytes que ocupaba (con su `\n`):
    /// así se sabe hasta qué byte se ha procesado, aunque una línea no sea UTF-8 válido.
    mutating func appendCountingBytes(_ bytes: [UInt8]) -> [(text: String?, byteCount: Int)] {
        buffer.append(contentsOf: bytes)
        var lines: [(text: String?, byteCount: Int)] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.subdata(in: buffer.startIndex..<newline)
            let count = buffer.distance(from: buffer.startIndex, to: newline) + 1
            buffer.removeSubrange(buffer.startIndex...newline)
            lines.append((String(data: lineData, encoding: .utf8), count))
        }
        return lines
    }
}
