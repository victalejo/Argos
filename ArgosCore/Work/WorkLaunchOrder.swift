//
//  WorkLaunchOrder.swift
//  ArgosCore
//
//  Orden firmada para que el nodo de un proyecto lance una tarea sin la app (Argos 3.0,
//  fase 3, lógica pura): `auto` (en cuanto la vea) o `at:<hora>`. Va en `run.requested` como
//  `data.order` (los bytes EXACTOS que se firmaron, en base64) con la firma en `sig`; el nodo
//  verifica la firma sobre esos bytes y solo usa lo que hay dentro (el resto del evento puede
//  haberlo tocado cualquiera por el camino). Dentro va el texto completo del encargo, la
//  variante de la plantilla, a qué tarea y ejecución corresponde y hasta cuándo vale.
//

import Foundation

struct WorkLaunchOrder: Equatable, Sendable {

    enum When: Equatable, Sendable {
        case auto
        case at(Date)

        var text: String {
            switch self {
            case .auto: return "auto"
            case .at(let date): return "at:" + WorkLaunchOrder.isoText(date)
            }
        }

        init?(text: String) {
            if text == "auto" { self = .auto; return }
            guard text.hasPrefix("at:"), let date = WorkLaunchOrder.isoDate(String(text.dropFirst(3))) else { return nil }
            self = .at(date)
        }
    }

    /// Una orden vale hasta 24 h después de su hora: con el nodo apagado, se recupera.
    static let validity: TimeInterval = 24 * 3600
    /// Lo más lejos que se puede programar (el nodo busca órdenes en el log de unos 2 meses).
    static let maxAhead: TimeInterval = 14 * 24 * 3600

    var task: ULID
    var run: ULID
    var project: UUID
    var node: String
    var variant: String
    var when: When
    var push: Bool
    var title: String
    var prompt: String
    var expires: Date
    var device: String
    var keyID: String

    /// JSON con claves ordenadas: lo que se firma.
    func payload() throws -> Data {
        let object: [String: Any] = [
            "v": 1, "type": "run", "task": task.string, "run": run.string,
            "project": project.uuidString.lowercased(), "node": node, "variant": variant,
            "launch": when.text, "push": push, "title": title, "prompt": prompt,
            "expires": Self.isoText(expires), "device": device, "key": keyID,
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func isoText(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func isoDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

enum WorkLaunchSigning {

    /// `run.requested` firmado (con la petición y la orden) y la tarea asignada a un agente. La
    /// tarea sigue pendiente: pasa a «en marcha» cuando el nodo lance el encargo.
    /// `engine`: el de la plantilla (en automático, el primero; el nodo dice luego con cuál arrancó).
    static func events(order: WorkLaunchOrder, signer: any WorkSigner, by actor: WorkEvent.Actor,
                       engine: AgentEngine = .claude, now: Date = Date()) throws -> [WorkEvent] {
        let payload = try order.payload()
        let signature = try signer.signature(for: payload)
        let data: [String: JSONValue] = [
            "run": .string(order.run.string), "node": .string(order.node), "push": .bool(order.push),
            "engine": .string(engine.rawValue), "launch": .string(order.when.text),
            "order": .string(payload.base64EncodedString()),
        ]
        return [
            WorkEvent(ts: now, task: order.task, kind: .runRequested, by: actor, data: data,
                      sig: WorkSigning.signatureField(keyID: signer.keyID, signature: signature)),
            WorkEvent(ts: now, task: order.task, kind: .taskUpdated, by: actor,
                      data: ["assignee": .string(WorkTask.Assignee.agent.rawValue)]),
        ]
    }

    /// Anula una ejecución programada que aún no empezó (el nodo no lanza una que ya acabó).
    static func cancel(run: ULID, of task: WorkTask, by actor: WorkEvent.Actor, now: Date = Date()) -> WorkEvent {
        WorkEvent(ts: now, task: task.id, kind: .runFinished, by: actor,
                  data: ["run": .string(run.string), "state": .string(WorkRun.Outcome.cancelled.rawValue)])
    }
}
