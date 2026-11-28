//
//  ClaudeAskSentLedger.swift
//  ArgosCore
//
//  Qué respuestas a preguntas de Claude envió ESTE dispositivo (UserDefaults, las últimas
//  300). Sirve para avisar de una `answer` que dice venir de este dispositivo y no salió de
//  aquí (ver `ClaudeAskAnswerRecord.isSuspicious`).
//

import Foundation

enum ClaudeAskSentLedger {
    static let key = "claude.sentAskAnswers"
    static let capacity = 300

    static func record(_ id: String, defaults: UserDefaults = .standard) {
        guard ClaudeAsk.isValidID(id) else { return }
        var list = defaults.stringArray(forKey: key) ?? []
        list.removeAll { $0 == id }
        list.append(id)
        defaults.set(Array(list.suffix(capacity)), forKey: key)
    }

    static func ids(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }
}
