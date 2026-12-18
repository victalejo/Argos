//
//  WorkSourceTrust.swift
//  ArgosCore
//
//  Política `trust.source` (Argos 3.0, fase 3): lo que la oficina proponga desde un chat de
//  WhatsApp para un proyecto se acepta y se lanza solo. La firma este dispositivo (tras Face ID,
//  Touch ID o su código) y la verifica el nodo del proyecto, que crea la tarea con el id de la
//  propuesta, la da por aceptada y lanza el encargo (`argos-work launch`).
//
//  A diferencia de `trust.task`, el texto NO va firmado: sale de la propuesta, que escribe la
//  oficina a partir de mensajes de terceros y que viaja por el central sin firma. Quien escriba
//  en ese chat, o quien controle el central, puede hacer que un agente trabaje en el proyecto
//  sin que nadie lo revise; la app lo dice antes de guardarla (riesgo aceptado por el usuario).
//  Lo firmado acota el alcance: qué chat (por su id, no por el nombre, que cambia cualquiera del
//  grupo), qué proyecto y nodo, qué plantilla y si sube a main. Solo propuestas de trabajo
//  nuevas (ni preguntas ni seguimientos), creadas después de la política y de hace menos de
//  12 horas. Quitarla no necesita firma. Lógica pura.
//

import Foundation

struct WorkSourceTrust: Identifiable, Equatable, Sendable {

    static let type = "trust.source"
    /// Fuentes en las que se puede confiar (las que nombran un chat por su id).
    static let kinds: Set<String> = ["whatsapp"]

    let id: ULID
    let project: UUID
    let node: String
    let variant: String
    let push: Bool
    /// Tipo de fuente (`whatsapp`).
    let source: String
    /// Id del chat (`chat_id` del origen de la propuesta).
    let chat: String
    /// Nombre del chat cuando se confió (solo para mostrarlo).
    let chatName: String
    let created: Date
    let device: String
    let keyID: String
    var removed = false

    /// Política nueva para el chat de ese origen en ese proyecto (de una fuente con id de chat).
    static func make(source: WorkTask.Source?, project: UUID?, node: String, variant: String, push: Bool, device: String,
                     keyID: String, now: Date = Date()) throws -> WorkSourceTrust {
        guard let project, let source, kinds.contains(source.kind), let chat = source.chatID
        else { throw WorkSourceTrustError.noChat }
        return WorkSourceTrust(id: ULID(date: now), project: project, node: node, variant: variant, push: push,
                               source: source.kind, chat: chat, chatName: source.chat ?? chat,
                               created: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
                               device: device, keyID: keyID)
    }

    /// ¿Lo de este origen y este proyecto entra en la política?
    func covers(_ source: WorkTask.Source?, project: UUID?) -> Bool {
        !removed && project == self.project && source?.kind == self.source && source?.chatID == chat
    }

    /// Lo que se firma: JSON con las claves ordenadas, como lo relee el nodo.
    func payload() throws -> Data {
        let object: [String: Any] = [
            "v": 1, "type": Self.type, "policy": id.string, "project": project.uuidString.lowercased(), "node": node,
            "variant": variant, "push": push, "source": source, "chat": chat, "name": chatName,
            "created": WorkLaunchOrder.isoText(created), "device": device, "key": keyID,
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Relee lo firmado (para mostrarlo; la firma la comprueba el nodo).
    init?(payload: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              object["v"] as? Int == 1, object["type"] as? String == Self.type,
              let id = (object["policy"] as? String).flatMap(ULID.init),
              let project = (object["project"] as? String).flatMap(UUID.init(uuidString:)),
              let node = object["node"] as? String, WorkFold.isLine(node, limit: 64),
              let variant = object["variant"] as? String, variant.range(of: WorkLaunchTemplate.variantPattern, options: .regularExpression) != nil,
              let push = object["push"] as? Bool,
              let source = object["source"] as? String, Self.kinds.contains(source),
              let chat = object["chat"] as? String, WorkFold.isLine(chat, limit: 256),
              let name = object["name"] as? String, WorkFold.isLine(name, limit: WorkFold.shortLimit),
              let created = (object["created"] as? String).flatMap(WorkLaunchOrder.isoDate),
              let device = object["device"] as? String, let keyID = object["key"] as? String,
              keyID.range(of: WorkSigning.keyIDPattern, options: .regularExpression) != nil
        else { return nil }
        self.init(id: id, project: project, node: node, variant: variant, push: push, source: source, chat: chat,
                  chatName: name, created: created, device: device, keyID: keyID)
    }

    private init(id: ULID, project: UUID, node: String, variant: String, push: Bool, source: String, chat: String,
                 chatName: String, created: Date, device: String, keyID: String) {
        self.id = id
        self.project = project
        self.node = node
        self.variant = variant
        self.push = push
        self.source = source
        self.chat = chat
        self.chatName = chatName
        self.created = created
        self.device = device
        self.keyID = keyID
    }
}

enum WorkSourceTrustError: LocalizedError, Equatable {
    case noChat

    var errorDescription: String? {
        switch self {
        case .noChat:
            return String(localized: "Solo se puede confiar en un chat de WhatsApp de un proyecto.")
        }
    }
}

extension WorkTrustFold {

    /// Las `trust.source` firmadas (`policy.set` con `sig`, en el hilo de la propia política),
    /// marcadas si alguien las quitó.
    static func sourcePolicies(from events: [WorkEvent]) -> [WorkSourceTrust] {
        var found: [ULID: WorkSourceTrust] = [:]
        var removed: Set<ULID> = []
        for event in events.sorted(by: WorkEvent.precedes) {
            switch event.kind {
            case .policySet:
                guard event.sig != nil, event.data["type"]?.stringValue == WorkSourceTrust.type,
                      let body = event.data["body"]?.stringValue, let raw = Data(base64Encoded: body),
                      let policy = WorkSourceTrust(payload: raw),
                      event.data["policy"]?.stringValue == policy.id.string, event.task == policy.id, found[policy.id] == nil
                else { continue }
                found[policy.id] = policy
            case .policyRemoved:
                if let id = event.data["policy"]?.stringValue.flatMap(ULID.init) { removed.insert(id) }
            default:
                continue
            }
        }
        return found.values.map { (policy: WorkSourceTrust) -> WorkSourceTrust in
            var marked = policy
            marked.removed = removed.contains(policy.id)
            return marked
        }.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }

    /// La política activa que cubre ese origen en ese proyecto (la más reciente). Igual que el nodo.
    static func covering(_ source: WorkTask.Source?, project: UUID?, policies: [WorkSourceTrust]) -> WorkSourceTrust? {
        policies.filter { $0.covers(source, project: project) }.max { ($0.created, $0.id) < ($1.created, $1.id) }
    }
}

extension WorkTrustSigning {

    /// `policy.set` firmado, en el hilo de la propia política.
    static func event(_ policy: WorkSourceTrust, signer: any WorkSigner, by actor: WorkEvent.Actor,
                      now: Date = Date()) throws -> WorkEvent {
        let payload = try policy.payload()
        let signature = try signer.signature(for: payload)
        let data: [String: JSONValue] = [
            "policy": .string(policy.id.string), "type": .string(WorkSourceTrust.type), "node": .string(policy.node),
            "body": .string(payload.base64EncodedString()),
        ]
        return WorkEvent(ts: now, task: policy.id, kind: .policySet, by: actor, data: data,
                         sig: WorkSigning.signatureField(keyID: signer.keyID, signature: signature))
    }

    /// Quita la política (sin firma).
    static func removal(_ policy: WorkSourceTrust, by actor: WorkEvent.Actor, now: Date = Date()) -> WorkEvent {
        WorkEvent(ts: now, task: policy.id, kind: .policyRemoved, by: actor, data: ["policy": .string(policy.id.string)])
    }
}
