//
//  WorkTaskTrust.swift
//  ArgosCore
//
//  Política `trust.task` (Argos 3.0, fase 3): una tarea recurrente se lanza sola en cada
//  repetición. La firma este dispositivo (tras Face ID, Touch ID o su código) y la verifica el
//  nodo del proyecto, que a la hora de cada repetición lanza el texto FIRMADO, nunca el que diga
//  el log en ese momento: así el central no puede colar instrucciones. Si el título o las notas
//  cambian, el nodo deja de lanzarla (la repetición queda bloqueada con el motivo) hasta que se
//  confíe de nuevo. Quitarla no necesita firma: solo deja de ampliar lo que se hace sin
//  preguntar. Lógica pura; el nodo hace lo mismo en `argos-work launch`.
//

import CryptoKit
import Foundation

struct WorkTaskTrust: Identifiable, Equatable, Sendable {

    static let type = "trust.task"

    let id: ULID
    /// La tarea en la que se confió: cubre sus repeticiones (las que salen de ella por `source`).
    let task: ULID
    let project: UUID
    let node: String
    let variant: String
    let push: Bool
    let title: String
    let prompt: String
    /// Huella del título y las notas de cuando se firmó (`content(of:)`).
    let content: String
    let recurrence: WorkRecurrence
    let created: Date
    let device: String
    let keyID: String
    var removed = false

    /// Huella del título y las notas de la tarea (SHA-256 en hexadecimal).
    static func content(of task: WorkTask) -> String {
        SHA256.hash(data: Data((task.title + "\u{0}" + task.notes).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Lo que lanzará el nodo: título y notas, sin origen ni comentarios (el log podría
    /// cambiarlos sin firma).
    static func prompt(for task: WorkTask) -> String {
        var bare = task
        bare.source = nil
        bare.comments = []
        return WorkTaskLaunch.prompt(for: bare)
    }

    /// Política nueva para la tarea (recurrente y con proyecto).
    static func make(task: WorkTask, project: UUID, node: String, variant: String, push: Bool,
                     device: String, keyID: String, now: Date = Date()) throws -> WorkTaskTrust {
        guard let recurrence = task.recurrence else { throw WorkTaskTrustError.notRecurring }
        let prompt = Self.prompt(for: task)
        guard prompt.utf8.count <= ClaudeTaskAgentScripts.maxPromptBytes else { throw ClaudeTaskAgentError.promptTooLong }
        return WorkTaskTrust(id: ULID(date: now), task: task.id, project: project, node: node, variant: variant, push: push,
                             title: WorkTaskLaunch.agentTitle(task), prompt: prompt, content: Self.content(of: task),
                             recurrence: recurrence, created: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
                             device: device, keyID: keyID)
    }

    /// ¿Sigue valiendo para la tarea? (mismo título, mismas notas, mismo proyecto)
    func matches(_ task: WorkTask) -> Bool {
        Self.content(of: task) == content && task.project?.id == project
    }

    /// Lo que se firma: JSON con las claves ordenadas, como lo relee el nodo.
    func payload() throws -> Data {
        let object: [String: Any] = [
            "v": 1, "type": Self.type, "policy": id.string, "task": task.string,
            "project": project.uuidString.lowercased(), "node": node, "variant": variant, "push": push,
            "title": title, "prompt": prompt, "content": content, "rule": recurrence.ruleText,
            "time": recurrence.timeText, "tz": recurrence.zone.identifier,
            "created": WorkLaunchOrder.isoText(created), "device": device, "key": keyID,
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Relee lo firmado (para mostrarlo; la firma la comprueba el nodo).
    init?(payload: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              object["v"] as? Int == 1, object["type"] as? String == Self.type,
              let id = (object["policy"] as? String).flatMap(ULID.init),
              let task = (object["task"] as? String).flatMap(ULID.init),
              let project = (object["project"] as? String).flatMap(UUID.init(uuidString:)),
              let node = object["node"] as? String, WorkFold.isLine(node, limit: 64),
              let variant = object["variant"] as? String, variant.range(of: WorkLaunchTemplate.variantPattern, options: .regularExpression) != nil,
              let push = object["push"] as? Bool, let title = object["title"] as? String,
              let prompt = object["prompt"] as? String, !prompt.isEmpty,
              let content = object["content"] as? String, content.count == 64,
              let rule = object["rule"] as? String, let time = object["time"] as? String, let zone = object["tz"] as? String,
              let recurrence = WorkRecurrence(rule: rule, time: time, zone: zone),
              let created = (object["created"] as? String).flatMap(WorkLaunchOrder.isoDate),
              let device = object["device"] as? String, let keyID = object["key"] as? String,
              keyID.range(of: WorkSigning.keyIDPattern, options: .regularExpression) != nil
        else { return nil }
        self.init(id: id, task: task, project: project, node: node, variant: variant, push: push, title: title,
                  prompt: prompt, content: content, recurrence: recurrence, created: created, device: device, keyID: keyID)
    }

    private init(id: ULID, task: ULID, project: UUID, node: String, variant: String, push: Bool, title: String,
                 prompt: String, content: String, recurrence: WorkRecurrence, created: Date, device: String, keyID: String) {
        self.id = id
        self.task = task
        self.project = project
        self.node = node
        self.variant = variant
        self.push = push
        self.title = title
        self.prompt = prompt
        self.content = content
        self.recurrence = recurrence
        self.created = created
        self.device = device
        self.keyID = keyID
    }
}

enum WorkTaskTrustError: LocalizedError, Equatable {
    case notRecurring
    case unconfirmed

    var errorDescription: String? {
        switch self {
        case .notRecurring:
            return String(localized: "Solo se puede confiar en una tarea que se repite.")
        case .unconfirmed:
            return String(localized: "Hace falta confirmar con Face ID, Touch ID o el código de este dispositivo.")
        }
    }
}

/// Políticas del log y cuál cubre cada tarea.
enum WorkTrustFold {

    /// Las firmadas (`policy.set` con `sig`), marcadas si alguien las quitó.
    static func policies(from events: [WorkEvent]) -> [WorkTaskTrust] {
        var found: [ULID: WorkTaskTrust] = [:]
        var removed: Set<ULID> = []
        for event in events.sorted(by: WorkEvent.precedes) {
            switch event.kind {
            case .policySet:
                guard event.sig != nil, let body = event.data["body"]?.stringValue,
                      let raw = Data(base64Encoded: body), let policy = WorkTaskTrust(payload: raw),
                      event.data["policy"]?.stringValue == policy.id.string, event.task == policy.task,
                      found[policy.id] == nil
                else { continue }
                found[policy.id] = policy
            case .policyRemoved:
                if let id = event.data["policy"]?.stringValue.flatMap(ULID.init) { removed.insert(id) }
            default:
                continue
            }
        }
        return found.values.map { (policy: WorkTaskTrust) -> WorkTaskTrust in
            var marked = policy
            marked.removed = removed.contains(policy.id)
            return marked
        }.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }

    /// La política activa que cubre la tarea: la suya o la de la repetición de la que sale, la
    /// más cercana (y, en la misma tarea, la más reciente). Igual que el nodo.
    static func covering(_ task: WorkTask, tasks: [WorkTask], policies: [WorkTaskTrust]) -> WorkTaskTrust? {
        let active = Dictionary(grouping: policies.filter { !$0.removed }, by: \.task)
        guard !active.isEmpty else { return nil }
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { (first: WorkTask, _: WorkTask) in first })
        var seen: Set<ULID> = []
        var next: ULID? = task.id
        while let current = next, seen.count < 400, seen.insert(current).inserted {
            if let found = active[current]?.max(by: { ($0.created, $0.id) < ($1.created, $1.id) }) { return found }
            let item = current == task.id ? task : byID[current]
            guard let source = item?.source, source.kind == "recurrence", let ref = source.ref else { return nil }
            next = ULID(ref)
        }
        return nil
    }
}

enum WorkTrustSigning {

    /// `policy.set` firmado, en el hilo de la tarea en la que se confía.
    static func event(_ policy: WorkTaskTrust, signer: any WorkSigner, by actor: WorkEvent.Actor,
                      now: Date = Date()) throws -> WorkEvent {
        let payload = try policy.payload()
        let signature = try signer.signature(for: payload)
        let data: [String: JSONValue] = [
            "policy": .string(policy.id.string), "type": .string(WorkTaskTrust.type), "node": .string(policy.node),
            "body": .string(payload.base64EncodedString()),
        ]
        return WorkEvent(ts: now, task: policy.task, kind: .policySet, by: actor, data: data,
                         sig: WorkSigning.signatureField(keyID: signer.keyID, signature: signature))
    }

    /// Quita la política (sin firma).
    static func removal(_ policy: WorkTaskTrust, by actor: WorkEvent.Actor, now: Date = Date()) -> WorkEvent {
        WorkEvent(ts: now, task: policy.task, kind: .policyRemoved, by: actor, data: ["policy": .string(policy.id.string)])
    }
}
