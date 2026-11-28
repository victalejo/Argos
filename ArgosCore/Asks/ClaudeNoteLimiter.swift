//
//  ClaudeNoteLimiter.swift
//  ArgosCore
//
//  El tope de notificaciones de Claude también en la app (lógica pura): el script del
//  servidor ya lo aplica, pero el servidor no es de fiar (un `notify/` escrito a mano, otra
//  versión del script, avisos desde carpetas distintas para esquivar el tope del proyecto).
//
//  - Avisos: por servidor y proyecto, 3 con sonido por hora y 20 notificaciones en 24 h; por
//    servidor en total, 5 con sonido por hora y 40 en 24 h. Pasado eso siguen en la bandeja
//    pero no notifican.
//  - Preguntas: solo la primera de una ráfaga (2 min) suena; las demás llegan sin sonido, y
//    como mucho 10 con sonido por hora y servidor.
//  - Recuerda lo ya notificado (7 días): al relanzar la app no se avisa otra vez.
//
//  Codable: cada plataforma lo guarda en UserDefaults (`ClaudeNoteLimiterStore`).
//

import Foundation

struct ClaudeNoteLimiter: Codable, Sendable, Equatable {

    static let urgentPerHour = 3
    static let perDay = 20
    static let globalUrgentPerHour = 5
    static let globalPerDay = 40
    static let questionBurst: TimeInterval = 120
    static let questionSoundsPerHour = 10
    static let memory: TimeInterval = 7 * 86_400

    enum Delivery: String, Codable, Equatable, Sendable {
        /// Con sonido.
        case urgent
        /// Pasiva, sin sonido.
        case quiet
        /// Sin notificación (solo la bandeja).
        case none
    }

    struct Sent: Codable, Sendable, Equatable {
        let at: Date
        let urgent: Bool
        /// Proyecto (vacío en las preguntas).
        let project: String
        let isQuestion: Bool
    }

    /// Por servidor.
    private(set) var sent: [String: [Sent]] = [:]
    /// Claves ya notificadas (`servidor|clave`) y cuándo.
    private(set) var notified: [String: Date] = [:]

    init() {}

    private static func projectKey(_ note: ClaudeNote) -> String {
        note.projectKey.isEmpty ? note.projectName : note.projectKey
    }

    /// Decide cómo notificar el aviso y lo apunta (`.none` si ya se notificó antes).
    mutating func admit(_ note: ClaudeNote, serverID: Server.ID, now: Date = Date()) -> Delivery {
        prune(now: now)
        let server = serverID.uuidString
        guard claim("\(server)|n|\(note.noticeKey)", now: now) else { return .none }
        let history = sent[server] ?? []
        let day = history.filter { !$0.isQuestion && now.timeIntervalSince($0.at) < 86_400 }
        let hour = day.filter { $0.urgent && now.timeIntervalSince($0.at) < 3600 }
        let project = Self.projectKey(note)
        guard day.filter({ $0.project == project }).count < Self.perDay, day.count < Self.globalPerDay else {
            return .none
        }
        let wantsUrgent = note.level == .urgent && !note.isGroup
        let roomForSound = hour.filter { $0.project == project }.count < Self.urgentPerHour
            && hour.count < Self.globalUrgentPerHour
        let delivery: Delivery = wantsUrgent && roomForSound ? .urgent : .quiet
        sent[server, default: []].append(Sent(at: now, urgent: delivery == .urgent, project: project, isQuestion: false))
        return delivery
    }

    /// Decide cómo notificar una pregunta: solo suena la primera de una ráfaga.
    mutating func admit(_ ask: ClaudeAsk, serverID: Server.ID, now: Date = Date()) -> Delivery {
        prune(now: now)
        let server = serverID.uuidString
        guard claim("\(server)|q|\(ask.id)", now: now) else { return .none }
        let questions = (sent[server] ?? []).filter(\.isQuestion)
        let recentSound = questions.contains { $0.urgent && now.timeIntervalSince($0.at) < Self.questionBurst }
        let soundsThisHour = questions.filter { $0.urgent && now.timeIntervalSince($0.at) < 3600 }.count
        let delivery: Delivery = !recentSound && soundsThisHour < Self.questionSoundsPerHour ? .urgent : .quiet
        sent[server, default: []].append(Sent(at: now, urgent: delivery == .urgent, project: "", isQuestion: true))
        return delivery
    }

    /// `true` la primera vez que se ve la clave.
    private mutating func claim(_ key: String, now: Date) -> Bool {
        guard notified[key] == nil else { return false }
        notified[key] = now
        return true
    }

    private mutating func prune(now: Date) {
        sent = sent.compactMapValues { list in
            let kept = list.filter { now.timeIntervalSince($0.at) < 86_400 }
            return kept.isEmpty ? nil : kept
        }
        notified = notified.filter { now.timeIntervalSince($0.value) < Self.memory }
        if notified.count > 2000 {
            let newest = notified.sorted { $0.value > $1.value }.prefix(2000)
            notified = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
    }

    /// Para la bandeja: como mucho `perDay` avisos por servidor y proyecto (los más
    /// recientes; los grupos siempre).
    static func capped(_ notes: [ClaudeNote]) -> [ClaudeNote] {
        var perProject: [String: Int] = [:]
        return notes.sorted { $0.createdAt > $1.createdAt }.filter { note in
            let key = projectKey(note)
            perProject[key, default: 0] += 1
            return perProject[key, default: 0] <= perDay || note.isGroup
        }
    }
}

/// Dónde guarda cada plataforma el limitador (UserDefaults), para que sobreviva a relanzar.
enum ClaudeNoteLimiterStore {
    static let key = "claude.messageLimiter"

    static func load(defaults: UserDefaults = .standard) -> ClaudeNoteLimiter {
        guard let data = defaults.data(forKey: key),
              let limiter = try? JSONDecoder().decode(ClaudeNoteLimiter.self, from: data) else { return ClaudeNoteLimiter() }
        return limiter
    }

    static func save(_ limiter: ClaudeNoteLimiter, defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(limiter), forKey: key)
    }
}
