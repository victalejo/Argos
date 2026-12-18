//
//  WorkNotifyTrust.swift
//  ArgosCore
//
//  Política `trust.notify` (Argos 3.0, fase 6e): el chat de WhatsApp del dueño al que la oficina
//  manda sus avisos (lo que te necesita y el resumen de las 8:00 y las 19:00). La firma este
//  dispositivo tras Face ID, Touch ID o su código y la verifica el usuario del central que habla
//  con WAHA (`argos-office-fetch notify`) con las claves de dispositivo de SU carpeta, igual que
//  `trust.reply`: ni el central ni la oficina pueden cambiar a dónde van los avisos. El destino
//  es siempre una persona (`<número>@c.us`), nunca un grupo. Quitarla no necesita firma.
//  Lógica pura.
//

import Foundation

struct WorkNotifyTrust: Identifiable, Equatable, Sendable {

    static let type = "trust.notify"
    /// Lo que entiende WhatsApp: el número internacional sin `+` (E.164 sin el prefijo).
    static let digitRange = 8...15

    let id: ULID
    /// `<número>@c.us`.
    let chat: String
    /// Manda también el resumen de las 8:00 y las 19:00.
    let summary: Bool
    let created: Date
    let device: String
    let keyID: String
    var removed = false

    /// El número tal como se escribe (`+57 300 123 4567`): solo cifras, con el indicativo del país.
    var phone: String { "+" + chat.dropLast(Self.chatSuffix.count) }

    private static let chatSuffix = "@c.us"

    /// El chat de un número escrito a mano: admite `+`, espacios, guiones, puntos y paréntesis;
    /// `nil` si no queda un número internacional válido.
    static func chat(forPhone text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "0123456789+ -.()")
        guard !trimmed.isEmpty, trimmed.unicodeScalars.allSatisfy(allowed.contains),
              trimmed.filter({ $0 == "+" }).count <= 1, !trimmed.contains("+") || trimmed.hasPrefix("+")
        else { return nil }
        let digits = trimmed.filter(\.isNumber)
        guard digitRange.contains(digits.count), digits.first != "0" else { return nil }
        return digits + chatSuffix
    }

    static func isOwnerChat(_ chat: String) -> Bool {
        guard chat.hasSuffix(chatSuffix) else { return false }
        let digits = chat.dropLast(chatSuffix.count)
        return digitRange.contains(digits.count) && digits.first != "0" && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func make(phone: String, summary: Bool, device: String, keyID: String,
                     now: Date = Date()) throws -> WorkNotifyTrust {
        guard let chat = chat(forPhone: phone) else { throw WorkNotifyError.badPhone }
        return WorkNotifyTrust(id: ULID(date: now), chat: chat, summary: summary,
                               created: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)),
                               device: device, keyID: keyID)
    }

    /// Lo que se firma: JSON con las claves ordenadas, como lo relee el central.
    func payload() throws -> Data {
        let object: [String: Any] = [
            "v": 1, "type": Self.type, "policy": id.string, "chat": chat, "summary": summary,
            "created": WorkLaunchOrder.isoText(created), "device": device, "key": keyID,
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Relee lo firmado (para mostrarlo; la firma la comprueba el central).
    init?(payload: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              object["v"] as? Int == 1, object["type"] as? String == Self.type,
              let id = (object["policy"] as? String).flatMap(ULID.init),
              let chat = object["chat"] as? String, Self.isOwnerChat(chat),
              let summary = object["summary"] as? Bool,
              let created = (object["created"] as? String).flatMap(WorkLaunchOrder.isoDate),
              let device = object["device"] as? String, let keyID = object["key"] as? String,
              keyID.range(of: WorkSigning.keyIDPattern, options: .regularExpression) != nil
        else { return nil }
        self.init(id: id, chat: chat, summary: summary, created: created, device: device, keyID: keyID)
    }

    private init(id: ULID, chat: String, summary: Bool, created: Date, device: String, keyID: String) {
        self.id = id
        self.chat = chat
        self.summary = summary
        self.created = created
        self.device = device
        self.keyID = keyID
    }
}

enum WorkNotifyError: LocalizedError, Equatable {
    case badPhone
    case noOffice
    case officeOutdated
    case keyNotRegistered
    case notDelivered
    case noPolicy
    case sendFailed

    var errorDescription: String? {
        switch self {
        case .badPhone:
            return String(localized: "Escribe el número con el indicativo del país, por ejemplo +57 300 123 4567.")
        case .noOffice:
            return String(localized: "No hay conexión con el servidor que lee WhatsApp.")
        case .officeOutdated:
            return String(localized: "El servidor que lee WhatsApp aún no envía avisos: actualiza la oficina.")
        case .keyNotRegistered:
            return String(localized: "No se pudo registrar este dispositivo en el servidor que lee WhatsApp.")
        case .notDelivered:
            return String(localized: "El destino aún no llegó al servidor. Prueba otra vez en un momento.")
        case .noPolicy:
            return String(localized: "El servidor aún no tiene el destino de los avisos. Prueba otra vez en un minuto.")
        case .sendFailed:
            return String(localized: "WhatsApp no aceptó el mensaje de prueba. Revisa la sesión de WAHA.")
        }
    }
}

extension WorkTrustFold {

    /// Las `trust.notify` firmadas (`policy.set` con `sig`, en el hilo de la propia política),
    /// marcadas si alguien las quitó.
    static func notifyPolicies(from events: [WorkEvent]) -> [WorkNotifyTrust] {
        var found: [ULID: WorkNotifyTrust] = [:]
        var removed: Set<ULID> = []
        for event in events.sorted(by: WorkEvent.precedes) {
            switch event.kind {
            case .policySet:
                guard event.sig != nil, event.data["type"]?.stringValue == WorkNotifyTrust.type,
                      let body = event.data["body"]?.stringValue, let raw = Data(base64Encoded: body),
                      let policy = WorkNotifyTrust(payload: raw),
                      event.data["policy"]?.stringValue == policy.id.string, event.task == policy.id, found[policy.id] == nil
                else { continue }
                found[policy.id] = policy
            case .policyRemoved:
                if let id = event.data["policy"]?.stringValue.flatMap(ULID.init) { removed.insert(id) }
            default:
                continue
            }
        }
        return found.values.map { (policy: WorkNotifyTrust) -> WorkNotifyTrust in
            var marked = policy
            marked.removed = removed.contains(policy.id)
            return marked
        }.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }

    /// La que manda: la más reciente sin quitar. Igual que el central.
    static func activeNotify(_ policies: [WorkNotifyTrust]) -> WorkNotifyTrust? {
        policies.filter { !$0.removed }.max { ($0.created, $0.id) < ($1.created, $1.id) }
    }
}

extension WorkTrustSigning {

    /// `policy.set` firmado, en el hilo de la propia política.
    static func event(_ policy: WorkNotifyTrust, signer: any WorkSigner, by actor: WorkEvent.Actor,
                      now: Date = Date()) throws -> WorkEvent {
        let payload = try policy.payload()
        let signature = try signer.signature(for: payload)
        let data: [String: JSONValue] = [
            "policy": .string(policy.id.string), "type": .string(WorkNotifyTrust.type),
            "body": .string(payload.base64EncodedString()),
        ]
        return WorkEvent(ts: now, task: policy.id, kind: .policySet, by: actor, data: data,
                         sig: WorkSigning.signatureField(keyID: signer.keyID, signature: signature))
    }

    /// Deja de enviar avisos (sin firma).
    static func removal(_ policy: WorkNotifyTrust, by actor: WorkEvent.Actor, now: Date = Date()) -> WorkEvent {
        WorkEvent(ts: now, task: policy.id, kind: .policyRemoved, by: actor, data: ["policy": .string(policy.id.string)])
    }
}

/// Lo que se ejecuta en el central para la prueba y cómo se lee lo que contesta.
enum OfficeNotifyCommand {

    static var test: String { "python3 \"$HOME/\(OfficeFetchScript.installedRelativePath)\" notify-test" }

    static func checkTest(_ output: String) throws {
        let line = output.split(whereSeparator: \.isNewline).last { $0.hasPrefix("ARGOS_OFFICE_NOTIFY_TEST ") }
        switch line.map(String.init) {
        case "ARGOS_OFFICE_NOTIFY_TEST ok": return
        case "ARGOS_OFFICE_NOTIFY_TEST none": throw WorkNotifyError.noPolicy
        case "ARGOS_OFFICE_NOTIFY_TEST failed": throw WorkNotifyError.sendFailed
        default: throw WorkNotifyError.officeOutdated
        }
    }
}
