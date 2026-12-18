//
//  OfficeReplyClient.swift
//  ArgosCore
//
//  Enviar la respuesta de una tarea (Argos 3.0, fase 4) desde el Mac o el iPhone/iPad: la app
//  entra en el central con el usuario que llega a WAHA y le pide a `argos-office-fetch reply`
//  que la envíe. El texto viaja por stdin; el destino (chat o hilo, mensaje al que se responde
//  y buzón) lo saca el script de su copia del log y de las fuentes de la oficina, nunca de la
//  app. Por WhatsApp la envía y apunta `reply.sent`; por correo la deja en la cola de la
//  oficina y apunta `reply.queued`. Devuelve ese evento, para que la app lo vea sin esperar al
//  sondeo.
//

import Foundation

enum OfficeReplyError: LocalizedError, Equatable {
    /// El central aún no tiene la tarea como hecha (no ha llegado o se reabrió).
    case notDone
    /// No llegó por WhatsApp ni por correo.
    case noChannel
    /// El chat ya no está entre las fuentes del proyecto.
    case chatNotListened
    /// El proyecto ya no lee correo (no tiene remitentes ni etiquetas).
    case mailNotListened
    /// No se sabe en qué buzón llegó el correo (o su id no vale).
    case noMailbox
    /// Ya está en la cola de la oficina.
    case alreadyQueued
    case alreadySent
    case dismissed
    /// Hay un borrador más nuevo que el que se quiso enviar.
    case staleDraft
    case badText
    /// La oficina está en pausa: no sale nada hasta reanudarla.
    case paused
    case failed(String)

    init(code: String) {
        switch code {
        case "unknown-task", "not-done": self = .notDone
        case "not-whatsapp", "no-channel": self = .noChannel
        case "chat-not-listened": self = .chatNotListened
        case "mail-not-listened": self = .mailNotListened
        case "no-mailbox": self = .noMailbox
        case "already-queued": self = .alreadyQueued
        case "already-sent": self = .alreadySent
        case "dismissed": self = .dismissed
        case "stale-draft", "unknown-draft": self = .staleDraft
        case "bad-text": self = .badText
        case "paused": self = .paused
        default: self = .failed(code)
        }
    }

    var errorDescription: String? {
        switch self {
        case .notDone:
            return String(localized: "El central aún no tiene esta tarea como hecha. Espera un momento y vuelve a intentarlo.")
        case .noChannel:
            return String(localized: "Esta tarea no llegó por WhatsApp ni por correo.")
        case .chatNotListened:
            return String(localized: "Ese chat ya no está entre las fuentes del proyecto, y solo se responde a los chats que escucha.")
        case .mailNotListened:
            return String(localized: "El proyecto ya no lee correo, y solo se responde a lo que lee.")
        case .noMailbox:
            return String(localized: "No se sabe en qué buzón llegó este correo: respóndelo desde Gmail.")
        case .alreadyQueued:
            return String(localized: "Ya está en cola: la oficina la envía en unos minutos.")
        case .alreadySent:
            return String(localized: "Esta respuesta ya se envió.")
        case .dismissed:
            return String(localized: "Se decidió no responder esta tarea.")
        case .staleDraft:
            return String(localized: "Hay un borrador más nuevo: revísalo antes de enviar.")
        case .badText:
            return String(localized: "El texto está vacío o es demasiado largo.")
        case .paused:
            return String(localized: "La oficina está en pausa: reanúdala en Oficina para enviar.")
        case .failed(let detail):
            return String(localized: "No se pudo enviar: \(detail)")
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

    /// Envía (o encola) y devuelve el `reply.sent` (o `reply.queued`) que apuntó el central.
    func send(task: ULID, draft: ULID, text: String, device: String) async throws -> WorkEvent {
        let line = try await transport.runWorkCommand(Self.command(task: task),
                                                      input: Self.input(draft: draft, text: text, device: device))
        return try Self.result(line, task: task)
    }

    static func result(_ line: String, task: ULID) throws -> WorkEvent {
        let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        switch fields.first {
        case "ARGOS_WORK_REPLY_SENT", "ARGOS_WORK_REPLY_QUEUED":
            let kind: WorkEvent.Kind = fields.first == "ARGOS_WORK_REPLY_SENT" ? .replySent : .replyQueued
            guard fields.count == 3,
                  case .success(let event) = WorkEvent.decode(Data(fields[2].utf8), path: fields[1]),
                  event.kind == kind, event.task == task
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
