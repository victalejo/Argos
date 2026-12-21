//
//  OfficeStatus.swift
//  ArgosCore
//
//  Cómo está la oficina (Argos 3.0, fase 6c), lógica pura: lo que devuelve
//  `argos-office-fetch status` en el central (pausa, lector de WhatsApp y la última pasada de cada
//  puesto, ver `OfficeStatusShell`), validado porque viene del servidor, y lo que la pantalla
//  Oficina enseña de cada puesto (cómo va, cuándo pasó y cuándo vuelve a pasar) y de los
//  problemas que piden algo al usuario. Las horas del servidor se pasan al reloj de este
//  dispositivo con la hora que el servidor dice tener.
//

import Foundation

/// La lectura de `argos-office-fetch status`.
struct OfficeStatusReading: Equatable, Sendable {
    /// La última pasada de un puesto (`state/<puesto>-status.json`).
    struct Pass: Equatable, Sendable {
        var at: Date?
        var state: String
        var message: String
    }

    /// La última lectura de WhatsApp (`whatsapp-status.json`).
    struct WhatsApp: Equatable, Sendable {
        var at: Date?
        var ok: Bool
        var chats: Int
        var messages: Int
        var errors: [String]
    }

    var version: String
    var isPaused: Bool
    var pausedAt: Date?
    /// Las pasadas de los puestos se pueden leer (existe la carpeta compartida).
    var hasStatusFolder: Bool
    var whatsapp: WhatsApp?
    /// Por puesto: `round`, `gmail`, `gmail-send`, `coord`, `reply`…
    var passes: [String: Pass]

    /// `nil` si no es la salida de `status`. `receivedAt`: cuándo llegó, para corregir el reloj.
    static func parse(_ stdout: String, receivedAt: Date) -> OfficeStatusReading? {
        guard let line = stdout.split(separator: "\n").last(where: { $0.hasPrefix("{") }),
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let version = object["version"] as? String, version.hasPrefix("argos-office-fetch ")
        else { return nil }
        var offset: TimeInterval = 0
        if let now = object["now"] as? Int, now > 0 {
            offset = receivedAt.timeIntervalSince1970 - TimeInterval(now)
        }
        func date(_ value: Any?) -> Date? {
            (value as? String).flatMap(OfficeStatusReading.date).map { $0.addingTimeInterval(offset) }
        }
        func text(_ value: Any?, _ limit: Int) -> String {
            OfficeStatusReading.clean(value as? String ?? "", limit: limit)
        }

        var reading = OfficeStatusReading(version: String(version.prefix(40)), isPaused: false, pausedAt: nil,
                                          hasStatusFolder: object["status_dir"] as? Bool == true, whatsapp: nil, passes: [:])
        if let paused = object["paused"] as? [String: Any] {
            reading.isPaused = true
            reading.pausedAt = date(paused["at"])
        }
        if let whatsapp = object["whatsapp"] as? [String: Any] {
            let errors = (whatsapp["errors"] as? [Any] ?? []).prefix(5).compactMap { $0 as? String }
                .map { clean($0, limit: 300) }.filter { !$0.isEmpty }
            reading.whatsapp = WhatsApp(at: date(whatsapp["at"]), ok: whatsapp["ok"] as? Bool == true,
                                        chats: max(0, whatsapp["chats"] as? Int ?? 0),
                                        messages: max(0, whatsapp["messages"] as? Int ?? 0), errors: errors)
        }
        for (name, value) in (object["posts"] as? [String: Any] ?? [:]).prefix(40) {
            guard name.count <= 31, name.allSatisfy({ $0.isASCII && ($0.isLowercase || $0 == "-") }),
                  let pass = value as? [String: Any]
            else { continue }
            reading.passes[name] = Pass(at: date(pass["at"]), state: text(pass["state"], 40), message: text(pass["message"], 500))
        }
        return reading
    }

    /// `2026-12-17T21:40:00Z`, con o sin fracción, o con `+00:00` (lo que escriben `date -u` y Python).
    static func date(_ text: String) -> Date? {
        guard text.count >= 20, text.count <= 40 else { return nil }
        let base = String(text.prefix(19))
        var rest = text.dropFirst(19)
        if rest.first == "." { rest = rest.drop { $0 == "." || $0.isNumber } }
        let offset: Int
        switch rest {
        case "Z", "+00:00": offset = 0
        default:
            guard rest.count == 6, let sign = rest.first, sign == "+" || sign == "-",
                  let hours = Int(rest.dropFirst().prefix(2)), let minutes = Int(rest.suffix(2)), rest.dropFirst(3).first == ":"
            else { return nil }
            offset = (sign == "+" ? 1 : -1) * (hours * 3600 + minutes * 60)
        }
        guard let local = try? Date(base + "Z", strategy: Date.ISO8601FormatStyle()) else { return nil }
        return local.addingTimeInterval(TimeInterval(-offset))
    }

    /// Una línea sin controles y con tope.
    static func clean(_ text: String, limit: Int) -> String {
        let flat = String(text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
        return String(flat.trimmingCharacters(in: .whitespaces).prefix(limit))
    }
}

/// Un puesto de la oficina, como lo enseña la pantalla Oficina.
enum OfficePost: String, CaseIterable, Identifiable, Sendable {
    case receptionWhatsApp, receptionMail, receptionMeet, coordination, communication

    var id: String { rawValue }

    /// Los minutos de cada hora en que pasa (su línea de cron; ver `OfficeReception`,
    /// `OfficeMail`, `OfficeMeet`, `OfficeCoordination` y `OfficeCommunication`).
    var minutes: [Int] {
        switch self {
        case .receptionWhatsApp: return [5, 25, 45]
        case .receptionMail: return [1, 21, 41]
        case .receptionMeet: return [3, 23, 43]
        case .coordination: return [0, 15, 35, 55]
        case .communication: return Array(stride(from: 2, to: 60, by: 5))
        }
    }

    /// Las pasadas de `OfficeStatusReading.passes` que cuentan para este puesto.
    var passNames: [String] {
        switch self {
        case .receptionWhatsApp: return ["round"]
        case .receptionMail: return ["gmail"]
        // El bot de reuniones (fase 7b) va con su lector: pasa cada minuto y solo con el bot activado.
        case .receptionMeet: return ["meet", "meetbot"]
        case .coordination: return ["coord"]
        case .communication: return ["reply", "gmail-send"]
        }
    }

    /// Tras este tiempo sin pasar, algo va mal (el cron no corre o se cuelga).
    var staleAfter: TimeInterval {
        let gaps = zip(minutes, minutes.dropFirst() + [minutes[0] + 60]).map { $1 - $0 }
        return TimeInterval((gaps.max() ?? 60) * 3 + 10) * 60
    }

    /// La siguiente pasada después de `date` (los minutos de la hora no dependen de la zona).
    func nextPass(after date: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return minutes.compactMap { minute in
            calendar.nextDate(after: date, matching: DateComponents(minute: minute, second: 0), matchingPolicy: .nextTime)
        }.min()
    }
}

/// Cómo va un puesto.
struct OfficePostStatus: Equatable, Identifiable, Sendable {
    enum Health: Int, Comparable, Sendable {
        // De mejor a peor: el puesto enseña lo peor de sus pasadas.
        case ok, unknown, limit, stale, error, login, locked, paused

        static func < (lhs: Health, rhs: Health) -> Bool { lhs.rawValue < rhs.rawValue }

        init(state: String) {
            switch state {
            case "ok", "idle": self = .ok
            case "paused": self = .paused
            case "locked": self = .locked
            case "login": self = .login
            case "limit": self = .limit
            case "error": self = .error
            default: self = .unknown
            }
        }
    }

    let post: OfficePost
    var health: Health
    /// Lo que dice el servidor de la pasada que manda (en español, sin tildes).
    var detail: String?
    var lastPass: Date?
    var nextPass: Date?

    var id: String { post.id }
}

/// Algo de la oficina que pide al usuario hacer algo.
enum OfficeProblem: Equatable, Identifiable, Sendable {
    /// Pausada (desde cuándo, si se sabe).
    case paused(since: Date?)
    /// La bóveda de la oficina está bloqueada: las rondas esperan.
    case vaultLocked
    /// La sesión de claude.ai de la oficina (la de Gmail y las reuniones) caducó.
    case mailLogin
    /// El lector de WhatsApp no llega a WAHA.
    case whatsAppDown(String)
    /// Un puesto no pasa desde hace demasiado.
    case stale(OfficePost, since: Date?)
    /// Los puestos no comparten su estado (falta la carpeta compartida en el central).
    case noStatusFolder

    var id: String {
        switch self {
        case .paused: return "paused"
        case .vaultLocked: return "vault"
        case .mailLogin: return "login"
        case .whatsAppDown: return "whatsapp"
        case .stale(let post, _): return "stale-\(post.rawValue)"
        case .noStatusFolder: return "folder"
        }
    }
}

enum OfficeOverview {

    /// Cada puesto y los problemas, de más a menos urgente.
    static func evaluate(_ reading: OfficeStatusReading, now: Date) -> (posts: [OfficePostStatus], problems: [OfficeProblem]) {
        let posts = OfficePost.allCases.map { post(for: $0, reading, now: now) }
        var problems: [OfficeProblem] = []
        if reading.isPaused { problems.append(.paused(since: reading.pausedAt)) }
        if posts.contains(where: { $0.health == .locked }) { problems.append(.vaultLocked) }
        if posts.contains(where: { [.receptionMail, .receptionMeet].contains($0.post) && $0.health == .login }) {
            problems.append(.mailLogin)
        }
        if let whatsapp = reading.whatsapp, !whatsapp.ok, let first = whatsapp.errors.first {
            problems.append(.whatsAppDown(first))
        }
        if !reading.isPaused {
            for status in posts where status.health == .stale {
                problems.append(.stale(status.post, since: status.lastPass))
            }
        }
        if !reading.hasStatusFolder { problems.append(.noStatusFolder) }
        return (posts, problems)
    }

    static func post(for post: OfficePost, _ reading: OfficeStatusReading, now: Date) -> OfficePostStatus {
        let all = post.passNames.compactMap { name in reading.passes[name] }
        // Una pasada vieja (un envío de correo de hace días) no tapa lo que pasa ahora.
        let newest = all.compactMap(\.at).max()
        let passes = all.filter { pass in
            guard let newest, let at = pass.at else { return true }
            return newest.timeIntervalSince(at) <= 6 * 3600
        }
        var status = OfficePostStatus(post: post, health: .unknown, detail: nil,
                                      lastPass: passes.compactMap(\.at).max(), nextPass: post.nextPass(after: now))
        if let worst = passes.max(by: { OfficePostStatus.Health(state: $0.state) < OfficePostStatus.Health(state: $1.state) }) {
            status.health = OfficePostStatus.Health(state: worst.state)
            status.detail = worst.message.isEmpty ? nil : worst.message
        }
        // La Recepción de WhatsApp depende también del lector (con el usuario del central).
        if post == .receptionWhatsApp, let whatsapp = reading.whatsapp, !whatsapp.ok, status.health < .error {
            status.health = .error
            status.detail = whatsapp.errors.first
        }
        if reading.isPaused {
            status.health = .paused
        } else if status.health == .ok || status.health == .unknown, let last = status.lastPass,
                  now.timeIntervalSince(last) > post.staleAfter {
            status.health = .stale
        }
        return status
    }
}
