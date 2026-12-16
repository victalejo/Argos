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
        /// Tipos de versiones más nuevas (propuestas, ejecuciones, respuestas…): se conservan
        /// para la línea de tiempo pero el plegado de esta versión los ignora.
        case other(String)

        init(rawValue: String) {
            switch rawValue {
            case "task.created": self = .taskCreated
            case "task.updated": self = .taskUpdated
            case "task.comment": self = .taskComment
            default: self = .other(rawValue)
            }
        }

        var rawValue: String {
            switch self {
            case .taskCreated: return "task.created"
            case .taskUpdated: return "task.updated"
            case .taskComment: return "task.comment"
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

    init(id: ULID = ULID(), ts: Date = Date(), task: ULID?, kind: Kind, by: Actor,
         data: [String: JSONValue] = [:], sig: String? = nil) {
        self.id = id
        self.ts = ts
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

    static func format(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func parse(_ text: String) -> Date? {
        guard text.count <= 40 else { return nil }
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()
}
