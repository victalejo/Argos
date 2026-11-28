//
//  ClaudeNoteLimiter.swift
//  ArgosCore
//
//  El tope de avisos también en la app (lógica pura): el script del servidor ya lo aplica,
//  pero el servidor no es de fiar (un `notify/` escrito a mano, otra versión del script).
//  Por servidor y proyecto: como mucho 3 notificaciones con sonido por hora y 20
//  notificaciones al día; pasado eso, los avisos siguen en la bandeja pero no notifican.
//

import Foundation

struct ClaudeNoteLimiter: Sendable {

    static let urgentPerHour = 3
    static let perDay = 20

    enum Delivery: Equatable, Sendable {
        /// Con sonido (urgente).
        case urgent
        /// Pasiva, sin sonido.
        case quiet
        /// Sin notificación (solo la bandeja).
        case none
    }

    private struct Sent: Sendable {
        let at: Date
        let urgent: Bool
    }

    private var sent: [String: [Sent]] = [:]

    init() {}

    /// Decide cómo notificar `note` y lo apunta.
    mutating func admit(_ note: ClaudeNote, serverID: Server.ID, now: Date = Date()) -> Delivery {
        let key = "\(serverID.uuidString)|\(note.projectKey.isEmpty ? note.projectName : note.projectKey)"
        var history = (sent[key] ?? []).filter { now.timeIntervalSince($0.at) < 86_400 }
        defer { sent[key] = history }
        guard history.count < Self.perDay else { return .none }
        let wantsUrgent = note.level == .urgent && !note.isGroup
        let recentUrgent = history.filter { $0.urgent && now.timeIntervalSince($0.at) < 3600 }.count
        let delivery: Delivery = wantsUrgent && recentUrgent < Self.urgentPerHour ? .urgent : .quiet
        history.append(Sent(at: now, urgent: delivery == .urgent))
        return delivery
    }

    /// Para la bandeja: como mucho `perDay` avisos por servidor y proyecto (los más recientes).
    static func capped(_ notes: [ClaudeNote]) -> [ClaudeNote] {
        var perProject: [String: Int] = [:]
        return notes.sorted { $0.createdAt > $1.createdAt }.filter { note in
            let key = note.projectKey.isEmpty ? note.projectName : note.projectKey
            perProject[key, default: 0] += 1
            return perProject[key, default: 0] <= perDay || note.isGroup
        }
    }
}
