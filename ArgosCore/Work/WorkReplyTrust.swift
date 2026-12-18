//
//  WorkReplyTrust.swift
//  ArgosCore
//
//  Política `trust.reply` (Argos 3.0, fase 4b): en un chat de WhatsApp de un proyecto, la
//  oficina envía sola las respuestas que redacte Comunicación (`auto`) y, al aceptarse una
//  tarea de ese chat (también si la acepta sola una política `trust.source`), un acuse de
//  recibo con el texto fijo que escribe el dueño (`ack`). La firma este dispositivo (tras Face
//  ID, Touch ID o su código) y la verifica el usuario del central que habla con WAHA
//  (`argos-office-fetch auto`) con las claves de dispositivo registradas en SU carpeta: ni el
//  central ni la oficina pueden colar una.
//
//  El texto de las respuestas NO va firmado: lo redacta un modelo a partir de mensajes de
//  terceros. Quien escriba en ese chat, o quien controle el central o la oficina, puede influir
//  en lo que se le contesta a ese chat sin que nadie lo revise; la app lo dice antes de firmar
//  (riesgo aceptado por el usuario). Lo firmado acota el alcance: qué chat (por su id), qué
//  proyecto, si se envían las respuestas y el texto exacto del acuse. Solo cubre lo que llega
//  después de la política y de hace menos de 12 horas. Quitarla no necesita firma. Lógica pura.
//

import Foundation

struct WorkReplyTrust: Identifiable, Equatable, Sendable {

    static let type = "trust.reply"
    /// Largo máximo del acuse de recibo.
    static let ackLimit = 500

    let id: ULID
    let project: UUID
    /// Tipo de fuente (`whatsapp`).
    let source: String
    /// Id del chat (`chat_id` del origen de la tarea).
    let chat: String
    /// Nombre del chat cuando se firmó (solo para mostrarlo).
    let chatName: String
    /// Envía sola las respuestas que redacte Comunicación.
    let auto: Bool
    /// Acuse de recibo al aceptar una tarea de este chat; vacío si no hay.
    let ack: String
    let created: Date
    let device: String
    let keyID: String
    var removed = false

    /// Política nueva para el chat de ese origen en ese proyecto.
    static func make(source: WorkTask.Source?, project: UUID?, auto: Bool, ack: String, device: String,
                     keyID: String, now: Date = Date()) throws -> WorkReplyTrust {
        guard let project, let source, WorkSourceTrust.kinds.contains(source.kind), let chat = source.chatID
        else { throw WorkReplyTrustError.noChat }
        let ack = ack.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ack.isEmpty || WorkFold.isText(ack, limit: ackLimit) else { throw WorkReplyTrustError.badAck }
        guard auto || !ack.isEmpty else { throw WorkReplyTrustError.nothing }
        return WorkReplyTrust(id: ULID(date: now), project: project, source: source.kind, chat: chat,
                              chatName: source.chat ?? chat, auto: auto, ack: ack,
                              created: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
                              device: device, keyID: keyID)
    }

    /// ¿Lo de este origen y este proyecto entra en la política?
    func covers(_ source: WorkTask.Source?, project: UUID?) -> Bool {
        !removed && project == self.project && source?.kind == self.source && source?.chatID == chat
    }

    /// Lo que se firma: JSON con las claves ordenadas, como lo relee el central.
    func payload() throws -> Data {
        let object: [String: Any] = [
            "v": 1, "type": Self.type, "policy": id.string, "project": project.uuidString.lowercased(),
            "source": source, "chat": chat, "name": chatName, "auto": auto, "ack": ack,
            "created": WorkLaunchOrder.isoText(created), "device": device, "key": keyID,
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Relee lo firmado (para mostrarlo; la firma la comprueba el central).
    init?(payload: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              object["v"] as? Int == 1, object["type"] as? String == Self.type,
              let id = (object["policy"] as? String).flatMap(ULID.init),
              let project = (object["project"] as? String).flatMap(UUID.init(uuidString:)),
              let source = object["source"] as? String, WorkSourceTrust.kinds.contains(source),
              let chat = object["chat"] as? String, WorkFold.isLine(chat, limit: 256),
              let name = object["name"] as? String, WorkFold.isLine(name, limit: WorkFold.shortLimit),
              let auto = object["auto"] as? Bool, let ack = object["ack"] as? String,
              ack.isEmpty || WorkFold.isText(ack, limit: Self.ackLimit), auto || !ack.isEmpty,
              let created = (object["created"] as? String).flatMap(WorkLaunchOrder.isoDate),
              let device = object["device"] as? String, let keyID = object["key"] as? String,
              keyID.range(of: WorkSigning.keyIDPattern, options: .regularExpression) != nil
        else { return nil }
        self.init(id: id, project: project, source: source, chat: chat, chatName: name, auto: auto, ack: ack,
                  created: created, device: device, keyID: keyID)
    }

    private init(id: ULID, project: UUID, source: String, chat: String, chatName: String, auto: Bool, ack: String,
                 created: Date, device: String, keyID: String) {
        self.id = id
        self.project = project
        self.source = source
        self.chat = chat
        self.chatName = chatName
        self.auto = auto
        self.ack = ack
        self.created = created
        self.device = device
        self.keyID = keyID
    }
}

enum WorkReplyTrustError: LocalizedError, Equatable {
    case noChat
    case nothing
    case badAck
    case noOffice
    case officeOutdated
    case keyNotRegistered

    var errorDescription: String? {
        switch self {
        case .noChat:
            return String(localized: "Solo se puede responder solo en un chat de WhatsApp de un proyecto.")
        case .nothing:
            return String(localized: "Elige enviar las respuestas solas, escribir un acuse de recibo o ambas cosas.")
        case .badAck:
            return String(localized: "El acuse de recibo debe tener texto y como mucho 500 caracteres.")
        case .noOffice:
            return String(localized: "No hay conexión con el servidor que lee WhatsApp.")
        case .officeOutdated:
            return String(localized: "El servidor que lee WhatsApp aún no envía solo: actualiza la oficina.")
        case .keyNotRegistered:
            return String(localized: "No se pudo registrar este dispositivo en el servidor que lee WhatsApp.")
        }
    }
}

extension WorkTrustFold {

    /// Las `trust.reply` firmadas (`policy.set` con `sig`, en el hilo de la propia política),
    /// marcadas si alguien las quitó.
    static func replyPolicies(from events: [WorkEvent]) -> [WorkReplyTrust] {
        var found: [ULID: WorkReplyTrust] = [:]
        var removed: Set<ULID> = []
        for event in events.sorted(by: WorkEvent.precedes) {
            switch event.kind {
            case .policySet:
                guard event.sig != nil, event.data["type"]?.stringValue == WorkReplyTrust.type,
                      let body = event.data["body"]?.stringValue, let raw = Data(base64Encoded: body),
                      let policy = WorkReplyTrust(payload: raw),
                      event.data["policy"]?.stringValue == policy.id.string, event.task == policy.id, found[policy.id] == nil
                else { continue }
                found[policy.id] = policy
            case .policyRemoved:
                if let id = event.data["policy"]?.stringValue.flatMap(ULID.init) { removed.insert(id) }
            default:
                continue
            }
        }
        return found.values.map { (policy: WorkReplyTrust) -> WorkReplyTrust in
            var marked = policy
            marked.removed = removed.contains(policy.id)
            return marked
        }.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }

    /// La política activa que cubre ese origen en ese proyecto (la más reciente). Igual que el central.
    static func covering(_ source: WorkTask.Source?, project: UUID?, policies: [WorkReplyTrust]) -> WorkReplyTrust? {
        policies.filter { $0.covers(source, project: project) }.max { ($0.created, $0.id) < ($1.created, $1.id) }
    }
}

extension WorkTrustSigning {

    /// `policy.set` firmado, en el hilo de la propia política.
    static func event(_ policy: WorkReplyTrust, signer: any WorkSigner, by actor: WorkEvent.Actor,
                      now: Date = Date()) throws -> WorkEvent {
        let payload = try policy.payload()
        let signature = try signer.signature(for: payload)
        let data: [String: JSONValue] = [
            "policy": .string(policy.id.string), "type": .string(WorkReplyTrust.type),
            "body": .string(payload.base64EncodedString()),
        ]
        return WorkEvent(ts: now, task: policy.id, kind: .policySet, by: actor, data: data,
                         sig: WorkSigning.signatureField(keyID: signer.keyID, signature: signature))
    }

    /// Quita la política (sin firma).
    static func removal(_ policy: WorkReplyTrust, by actor: WorkEvent.Actor, now: Date = Date()) -> WorkEvent {
        WorkEvent(ts: now, task: policy.id, kind: .policyRemoved, by: actor, data: ["policy": .string(policy.id.string)])
    }
}

/// Registro de la clave de este dispositivo en el usuario del central que lee WhatsApp: ahí
/// se verifican las políticas `trust.reply` y `trust.notify`. Por stdin a `sh -s`, todo en
/// base64. Imprime `ARGOS_WORK_KEY_READY <clave> <1|0>` (1 si su `argos-office-fetch` ya tiene
/// `capability`: `cmd_auto` para enviar solo, `cmd_notify` para los avisos).
enum WorkReplyTrustKey {

    static func registerScript(signer: any WorkSigner, device: String, deviceName: String, now: Date = Date(),
                               capability: String = "cmd_auto") -> String {
        let keys = "$HOME/\(WorkLaunchTemplate.keysRelativePath)"
        func b64(_ text: String) -> String { ShellQuoting.singleQuoted(Data(text.utf8).base64EncodedString()) }
        let info = "device=\(clean(device))\nname=\(clean(deviceName))\nadded=\(ISO8601DateFormatter().string(from: now))\n"
        let key = signer.keyID
        return [
            "set -u",
            "umask 077",
            "k=\"\(keys)\"",
            "mkdir -p \"$k\" || exit 1",
            "printf '%s' \(b64(signer.publicKeyPEM)) | base64 -d > \"$k/\(key).pem.tmp\" && mv -f \"$k/\(key).pem.tmp\" \"$k/\(key).pem\" || exit 1",
            "[ -f \"$k/\(key).info\" ] || printf '%s' \(b64(info)) | base64 -d > \"$k/\(key).info\"",
            "a=0; grep -qs '^def \(capability.filter { $0.isLetter || $0 == "_" })' \"$HOME/\(OfficeFetchScript.installedRelativePath)\" && a=1",
            "echo \"ARGOS_WORK_KEY_READY \(key) $a\"",
        ].joined(separator: "\n") + "\n"
    }

    /// Comprueba la línea de `registerScript`.
    static func check(_ line: String, keyID: String) throws {
        switch line {
        case "ARGOS_WORK_KEY_READY \(keyID) 1": return
        case "ARGOS_WORK_KEY_READY \(keyID) 0": throw WorkReplyTrustError.officeOutdated
        default: throw WorkReplyTrustError.keyNotRegistered
        }
    }

    private static func clean(_ text: String) -> String {
        String(text.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7f ? " " : Character($0) }.prefix(120))
    }
}
