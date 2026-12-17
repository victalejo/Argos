//
//  OfficeReplyClient.swift
//  ArgosCore
//
//  Enviar la respuesta de una tarea (Argos 3.0, fase 4) desde el Mac o el iPhone/iPad: la app
//  entra en el central con el usuario que llega a WAHA y le pide a `argos-office-fetch reply`
//  que la envíe. El texto viaja por stdin; el destino (chat y mensaje al que se responde) lo
//  saca el script de su copia del log y de las fuentes de la oficina, nunca de la app. Si sale,
//  el script apunta `reply.sent` y lo devuelve, para que la app lo vea sin esperar al sondeo.
//

import Foundation

enum OfficeReplyError: LocalizedError, Equatable {
    /// El central aún no tiene la tarea como hecha (no ha llegado o se reabrió).
    case notDone
    case notWhatsApp
    /// El chat ya no está entre las fuentes del proyecto.
    case chatNotListened
    case alreadySent
    case dismissed
    /// Hay un borrador más nuevo que el que se quiso enviar.
    case staleDraft
    case badText
    case failed(String)

    init(code: String) {
        switch code {
        case "unknown-task", "not-done": self = .notDone
        case "not-whatsapp": self = .notWhatsApp
        case "chat-not-listened": self = .chatNotListened
        case "already-sent": self = .alreadySent
        case "dismissed": self = .dismissed
        case "stale-draft", "unknown-draft": self = .staleDraft
        case "bad-text": self = .badText
        default: self = .failed(code)
        }
    }

    var errorDescription: String? {
        switch self {
        case .notDone:
            return String(localized: "El central aún no tiene esta tarea como hecha. Espera un momento y vuelve a intentarlo.")
        case .notWhatsApp:
            return String(localized: "Esta tarea no llegó por un chat de WhatsApp.")
        case .chatNotListened:
            return String(localized: "Ese chat ya no está entre las fuentes del proyecto, y solo se responde a los chats que escucha.")
        case .alreadySent:
            return String(localized: "Esta respuesta ya se envió.")
        case .dismissed:
            return String(localized: "Se decidió no responder esta tarea.")
        case .staleDraft:
            return String(localized: "Hay un borrador más nuevo: revísalo antes de enviar.")
        case .badText:
            return String(localized: "El texto está vacío o es demasiado largo.")
        case .failed(let detail):
            return String(localized: "WhatsApp no pudo enviarla: \(detail)")
        }
    }
}

struct OfficeReplyClient: Sendable {
    let transport: any WorkTransport

    static func command(task: ULID) -> String {
        "python3 \"$HOME/\(OfficeFetchScript.installedRelativePath)\" reply \(ShellQuoting.singleQuoted(task.string))"
    }

    /// Lo que va por stdin: el borrador que se envía, el texto (editado o no) y quién lo pide.
    static func input(draft: ULID, text: String, device: String) throws -> Data {
        let object: [String: String] = ["draft": draft.string, "text": text, "device": device]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Envía y devuelve el `reply.sent` que apuntó el central.
    func send(task: ULID, draft: ULID, text: String, device: String) async throws -> WorkEvent {
        let line = try await transport.runWorkCommand(Self.command(task: task),
                                                      input: Self.input(draft: draft, text: text, device: device))
        return try Self.result(line, task: task)
    }

    static func result(_ line: String, task: ULID) throws -> WorkEvent {
        let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        switch fields.first {
        case "ARGOS_WORK_REPLY_SENT":
            guard fields.count == 3,
                  case .success(let event) = WorkEvent.decode(Data(fields[2].utf8), path: fields[1]),
                  event.kind == .replySent, event.task == task
            else { throw OfficeReplyError.failed(String(line.prefix(200))) }
            return event
        case "ARGOS_WORK_REPLY_REFUSED":
            throw OfficeReplyError(code: fields.count > 1 ? fields[1] : "")
        case "ARGOS_WORK_REPLY_FAILED":
            let detail = fields.dropFirst().joined(separator: " ")
            throw OfficeReplyError.failed(String(detail.prefix(200)))
        default:
            throw OfficeReplyError.failed(String(line.prefix(200)))
        }
    }
}
