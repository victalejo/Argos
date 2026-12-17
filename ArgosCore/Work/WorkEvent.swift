//
//  WorkEvent.swift
//  ArgosCore
//
//  Un evento del log de trabajo de Argos 3.0: inmutable, un archivo por evento en
//  `~/.config/argos/work/events/<aaaa-mm>/<ulid>.json`. El estado de las tareas sale de
//  plegar todos los eventos (`WorkFold`); sincronizar es unir conjuntos de archivos.
//  Lo escriben Mac, iPhone/iPad, la oficina y los servidores, así que todo lo leído se valida
//  aquí como cualquier dato del servidor y lo desconocido se ignora sin romper nada.
//

import Foundation

struct WorkEvent: Identifiable, Equatable, Sendable {

    /// Versión del formato que este código entiende y escribe.
    static let version = 1

    enum Kind: Hashable, Sendable {
        case taskCreated
        case taskUpdated
        case taskComment
        case proposalCreated
        case proposalAccepted
        case proposalRejected
        /// Coordinación: una propuesta es la misma que otra (o que una tarea abierta).
        case proposalMerged
        /// Recepción: el dueño dijo en el chat que ya está hecha (sale de la Bandeja).
        case proposalResolved
        /// El usuario devuelve a la Bandeja una propuesta que la oficina dio por resuelta.
        case proposalReopened
        /// Coordinación: resumen del día de la oficina (sin tarea).
        case officeSummary
        /// Un dispositivo lanza la tarea con un agente (encoló el encargo).
        case runRequested
        /// El nodo del proyecto: el encargo de la tarea arrancó.
        case runStarted
        /// El nodo del proyecto: el encargo terminó (estado, resumen y veredicto del agente).
        case runFinished
        /// Un dispositivo firma una política (`trust.task`: la tarea se lanza sola).
        case policySet
        /// Alguien quita una política (sin firma: quitarla solo deja de ampliar permisos).
        case policyRemoved
        /// Comunicación: borrador de la respuesta a quien pidió una tarea ya hecha.
        case replyDrafted
        /// Un dispositivo pide (otra) respuesta, con una indicación opcional.
        case replyRequested
        /// Un dispositivo decide no responder.
        case replyDismissed
        /// El central: la respuesta salió por el canal de origen (lo escribe quien la envía).
        case replySent
        /// El central: acuse de recibo enviado al chat de origen por una política `trust.reply`.
        case replyAcked
        /// El central: la respuesta por correo quedó en la cola de la oficina, que la envía.
        case replyQueued
        /// La oficina: la respuesta en cola no se pudo enviar (o no se sabe si salió).
        case replyFailed
        /// Tipos de versiones más nuevas: se conservan para la línea de tiempo pero el plegado
        /// de esta versión los ignora.
        case other(String)

        init(rawValue: String) {
            switch rawValue {
            case "task.created": self = .taskCreated
            case "task.updated": self = .taskUpdated
            case "task.comment": self = .taskComment
            case "proposal.created": self = .proposalCreated
            case "proposal.accepted": self = .proposalAccepted
            case "proposal.rejected": self = .proposalRejected
            case "proposal.merged": self = .proposalMerged
            case "proposal.resolved": self = .proposalResolved
            case "proposal.reopened": self = .proposalReopened
            case "office.summary": self = .officeSummary
            case "run.requested": self = .runRequested
            case "run.started": self = .runStarted
            case "run.finished": self = .runFinished
            case "policy.set": self = .policySet
            case "policy.removed": self = .policyRemoved
            case "reply.drafted": self = .replyDrafted
            case "reply.requested": self = .replyRequested
            case "reply.dismissed": self = .replyDismissed
            case "reply.sent": self = .replySent
            case "reply.acked": self = .replyAcked
            case "reply.queued": self = .replyQueued
            case "reply.failed": self = .replyFailed
            default: self = .other(rawValue)
            }
        }

        var rawValue: String {
            switch self {
            case .taskCreated: return "task.created"
            case .taskUpdated: return "task.updated"
            case .taskComment: return "task.comment"
            case .proposalCreated: return "proposal.created"
            case .proposalAccepted: return "proposal.accepted"
            case .proposalRejected: return "proposal.rejected"
            case .proposalMerged: return "proposal.merged"
            case .proposalResolved: return "proposal.resolved"
            case .proposalReopened: return "proposal.reopened"
            case .officeSummary: return "office.summary"
            case .runRequested: return "run.requested"
            case .runStarted: return "run.started"
            case .runFinished: return "run.finished"
            case .policySet: return "policy.set"
            case .policyRemoved: return "policy.removed"
            case .replyDrafted: return "reply.drafted"
            case .replyRequested: return "reply.requested"
            case .replyDismissed: return "reply.dismissed"
            case .replySent: return "reply.sent"
            case .replyAcked: return "reply.acked"
            case .replyQueued: return "reply.queued"
            case .replyFailed: return "reply.failed"
            case .other(let value): return value
            }
        }
    }

    /// Quién escribió el evento.
    struct Actor: Hashable, Codable, Sendable {
        /// `device`, `office`, `worker` o `script` (otros valores se aceptan como texto).
        var kind: String
        var id: String
    }

    let id: ULID
    let ts: Date
    let task: ULID?
    let kind: Kind
    let by: Actor
    let data: [String: JSONValue]
    /// Firma del dispositivo (fase 3); se conserva tal cual.
    let sig: String?

    /// Sin `id`, uno creciente con la hora del evento (`ULID.monotonic`).
    init(id: ULID? = nil, ts: Date = Date(), task: ULID?, kind: Kind, by: Actor,
         data: [String: JSONValue] = [:], sig: String? = nil) {
        self.id = id ?? ULID.monotonic(date: ts)
        // La hora se guarda con milisegundos: se normaliza ya para que el evento recién creado
        // sea idéntico al que leerán los demás dispositivos (y el plegado ordene igual).
        self.ts = WorkEventRules.date(milliseconds: WorkEventRules.milliseconds(ts))
        self.task = task
        self.kind = kind
        self.by = by
        self.data = data
        self.sig = sig
    }

    /// Ruta relativa a `events/`: `<aaaa-mm>/<ulid>` (sin `.json`), con el mes del ULID en
    /// UTC. Es también la que se manda a `argos-hub push`.
    var relativePath: String { "\(WorkEventRules.month(of: id))/\(id.string)" }

    /// Orden del plegado: por hora y, a igualdad, por id.
    static func precedes(_ lhs: WorkEvent, _ rhs: WorkEvent) -> Bool {
        lhs.ts != rhs.ts ? lhs.ts < rhs.ts : lhs.id < rhs.id
    }
}

// MARK: - Formato en disco

extension WorkEvent {

    private struct Wire: Codable {
        var v: Int
        var id: String
        var ts: String
        var task: String?
        var kind: String
        var by: Actor
        var data: [String: JSONValue]?
        var sig: String?
    }

    /// Una línea JSON (sin salto final), con claves ordenadas para que el mismo evento dé
    /// siempre los mismos bytes.
    func encodedLine() throws -> String {
        let wire = Wire(v: Self.version, id: id.string, ts: WorkEventRules.format(ts), task: task?.string,
                        kind: kind.rawValue, by: by, data: data.isEmpty ? nil : data, sig: sig)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(wire), as: UTF8.self)
    }

    /// Lee un evento del servidor. `nil` si no es válido; `path` (relativa a `events/`, sin
    /// `.json`), si se da, debe coincidir con el id para que nadie suplante otro evento.
    static func decode(_ data: Data, path: String? = nil) -> Result<WorkEvent, WorkEventRules.Rejection> {
        guard data.count <= WorkEventRules.maxBytes else { return .failure(.tooLarge) }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return .failure(.malformed) }
        guard wire.v == version else { return .failure(.unsupportedVersion(wire.v)) }
        guard let id = ULID(wire.id) else { return .failure(.badID) }
        if let path, path != "\(WorkEventRules.month(of: id))/\(id.string)" { return .failure(.pathMismatch) }
        guard let ts = WorkEventRules.parse(wire.ts) else { return .failure(.badTimestamp) }
        var task: ULID?
        if let raw = wire.task {
            guard let value = ULID(raw) else { return .failure(.badTask) }
            task = value
        }
        guard WorkEventRules.isValidKind(wire.kind) else { return .failure(.badKind) }
        guard WorkEventRules.isClean(wire.by.kind, limit: 32), WorkEventRules.isClean(wire.by.id, limit: 128)
        else { return .failure(.badActor) }
        if let sig = wire.sig, !WorkEventRules.isClean(sig, limit: 1024) { return .failure(.badSignature) }
        return .success(WorkEvent(id: id, ts: ts, task: task, kind: Kind(rawValue: wire.kind), by: wire.by,
                                  data: wire.data ?? [:], sig: wire.sig))
    }
}

// MARK: - Reglas

enum WorkEventRules {

    /// Igual que el tope por línea de `argos-hub`.
    static let maxBytes = 65_536

    enum Rejection: Error, Equatable, Sendable {
        case tooLarge, malformed, unsupportedVersion(Int), badID, pathMismatch, badTimestamp, badTask
        case badKind, badActor, badSignature
    }

    /// `[a-z][a-z._]*`, hasta 64: los tipos son `familia.accion`.
    static func isValidKind(_ kind: String) -> Bool {
        guard (1...64).contains(kind.utf8.count), let first = kind.utf8.first, (97...122).contains(first) else { return false }
        return kind.utf8.allSatisfy { (97...122).contains($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_") }
    }

    /// Texto de una línea, sin controles y con tope de caracteres.
    static func isClean(_ text: String, limit: Int) -> Bool {
        !text.isEmpty && text.count <= limit && !text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }

    static func month(of id: ULID) -> String {
        let parts = utcCalendar.dateComponents([.year, .month], from: id.date)
        return String(format: "%04d-%02d", parts.year ?? 1970, parts.month ?? 1)
    }

    /// La hora viaja en UTC con milisegundos (`2026-12-16T18:00:00.250Z`). Se calcula con
    /// milisegundos enteros para que escribir y leer den exactamente la misma `Date`.
    static func format(_ date: Date) -> String {
        let ms = milliseconds(date)
        let (seconds, fraction) = ms.quotientAndRemainder(dividingBy: 1000)
        let (whole, rest) = fraction < 0 ? (seconds - 1, fraction + 1000) : (seconds, fraction)
        let base = Date(timeIntervalSince1970: TimeInterval(whole)).formatted(Date.ISO8601FormatStyle())
        return String(base.dropLast()) + String(format: ".%03dZ", Int(rest))
    }

    /// Acepta `…Z` con o sin fracción (hasta 9 cifras; cuentan las 3 primeras).
    static func parse(_ text: String) -> Date? {
        guard text.count <= 40, text.hasSuffix("Z") else { return nil }
        var body = Substring(text.dropLast())
        var fraction: Int64 = 0
        if let dot = body.lastIndex(of: ".") {
            let digits = body[body.index(after: dot)...]
            guard (1...9).contains(digits.count), digits.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
            fraction = Int64(String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0
            body = body[..<dot]
        }
        guard let whole = try? Date(String(body) + "Z", strategy: Date.ISO8601FormatStyle()) else { return nil }
        return date(milliseconds: Int64(whole.timeIntervalSince1970.rounded()) * 1000 + fraction)
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func date(milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()
}
