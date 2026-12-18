//
//  WorkTrustRules.swift
//  ArgosCore
//
//  «Confianza»: todo lo que Argos hace sin preguntarte, en una lista. Cada regla es una
//  política firmada por un dispositivo tuyo (lanzar lo de un chat, responder sin
//  borrador o con acuse, lanzar sola una tarea que se repite).
//

import Foundation

enum WorkTrustRule: Identifiable, Equatable, Sendable {
    /// Lo de un chat se acepta y se lanza solo.
    case launchChat(WorkSourceTrust)
    /// Las respuestas a un chat salen sin borrador o llevan acuse de recibo.
    case reply(WorkReplyTrust)
    /// Una tarea que se repite se lanza sola en cada repetición.
    case repeatTask(WorkTaskTrust)

    var id: String {
        switch self {
        case .launchChat(let policy): return "source-\(policy.id.string)"
        case .reply(let policy): return "reply-\(policy.id.string)"
        case .repeatTask(let policy): return "task-\(policy.id.string)"
        }
    }

    var created: Date {
        switch self {
        case .launchChat(let policy): return policy.created
        case .reply(let policy): return policy.created
        case .repeatTask(let policy): return policy.created
        }
    }

    var device: String {
        switch self {
        case .launchChat(let policy): return policy.device
        case .reply(let policy): return policy.device
        case .repeatTask(let policy): return policy.device
        }
    }

    var project: UUID {
        switch self {
        case .launchChat(let policy): return policy.project
        case .reply(let policy): return policy.project
        case .repeatTask(let policy): return policy.project
        }
    }

    /// Las reglas vigentes, la más reciente primero.
    static func rules(tasks: [WorkTaskTrust], sources: [WorkSourceTrust], replies: [WorkReplyTrust]) -> [WorkTrustRule] {
        var all: [WorkTrustRule] = sources.filter { !$0.removed }.map { WorkTrustRule.launchChat($0) }
        all += replies.filter { !$0.removed && ($0.auto || !$0.ack.isEmpty) }.map { WorkTrustRule.reply($0) }
        all += tasks.filter { !$0.removed }.map { WorkTrustRule.repeatTask($0) }
        return all.sorted { (lhs: WorkTrustRule, rhs: WorkTrustRule) -> Bool in
            lhs.created != rhs.created ? lhs.created > rhs.created : lhs.id < rhs.id
        }
    }

    /// Qué dispositivo firmó, por el prefijo de su id (`mac-…`, `ios-…`).
    enum Signer: Equatable, Sendable {
        case mac
        case mobile
        case other
    }

    var signer: Signer { Self.signer(device: device) }

    /// Qué tipo de dispositivo es, por su identificador (`mac-…`, `ios-…`).
    static func signer(device: String) -> Signer {
        if device.hasPrefix("mac-") { return .mac }
        if device.hasPrefix("ios-") { return .mobile }
        return .other
    }
}
