//
//  AgentNotifier+ClaudeMessages.swift
//  ArgosiOS
//
//  Notificaciones de las preguntas (`argos ask`) y los avisos (`argos notify`) de Claude en
//  iPhone/iPad, con la app delante (el aviso con la app cerrada llega en otra fase, con el
//  relé de push). Con el bloqueo con Face ID no se enseña el texto ni se puede responder
//  desde la notificación: hay que abrir Argos (`ClaudeAskNotice`, `AppLockPolicy`).
//  Responder desde la notificación exige además el dispositivo desbloqueado.
//

import Foundation
import UserNotifications

extension AgentNotifier {

    private static let maxAskCategories = 20

    private var isAppLockEnabled: Bool {
        UserDefaults.standard.bool(forKey: AppLockPolicy.enabledKey)
    }

    /// Avisa de las preguntas y los avisos nuevos de una vuelta del sondeo.
    func postClaudeMessages(_ round: SessionsViewModel.ClaudeRound, server: Server, projects: [Project]) {
        guard !round.newAsks.isEmpty || !round.newNotes.isEmpty else { return }
        defer { ClaudeNoteLimiterStore.save(noteLimiter) }
        for ask in round.newAsks {
            // Solo la primera de una ráfaga suena (y lo ya avisado no se repite al relanzar).
            let delivery = noteLimiter.admit(ask, serverID: server.id)
            guard delivery != .none else { continue }
            let place = ClaudeAskPlace.resolve(ask, serverID: server.id, projects: projects)
            postQuestion(ask, server: server, place: place.title, urgent: delivery == .urgent)
        }
        for note in round.newNotes {
            // Tope también en la app (además del del servidor).
            let delivery = noteLimiter.admit(note, serverID: server.id)
            guard delivery != .none else { continue }
            let place = ClaudeAskPlace.resolve(note.origin, serverID: server.id, projects: projects)
            postNote(note, server: server, place: place.title, urgent: delivery == .urgent)
        }
    }

    private func postQuestion(_ ask: ClaudeAsk, server: Server, place: String, urgent: Bool) {
        let content = ClaudeAskNotice.content(
            ask, serverID: server.id, serverName: server.name, place: place, locked: isAppLockEnabled
        )
        if let categoryID = content.categoryID { register(category: categoryID, for: content) }
        let notification = UNMutableNotificationContent()
        notification.title = content.title
        notification.subtitle = content.subtitle
        notification.body = content.body
        notification.sound = urgent ? .default : nil
        notification.interruptionLevel = urgent ? .timeSensitive : .passive
        notification.threadIdentifier = "ask-\(server.id.uuidString)"
        notification.categoryIdentifier = content.categoryID ?? ""
        var info = NotificationRoute(serverID: server.id).userInfo
        for (key, value) in content.userInfo { info[key] = value }
        info[ClaudeAskNotice.actionOptionsKey] = content.actionOptions
        notification.userInfo = info
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: content.identifier, content: notification, trigger: nil)
        )
    }

    private func postNote(_ note: ClaudeNote, server: Server, place: String, urgent: Bool) {
        let content = ClaudeAskNotice.noteContent(
            note, serverID: server.id, serverName: server.name, place: place, locked: isAppLockEnabled
        )
        let notification = UNMutableNotificationContent()
        notification.title = content.title
        notification.subtitle = content.subtitle
        notification.body = content.body
        // Urgente: suena y es «sensible al tiempo». Normal: pasivo, sin sonido.
        notification.sound = urgent ? .default : nil
        notification.interruptionLevel = urgent ? .timeSensitive : .passive
        notification.threadIdentifier = "note-\(server.id.uuidString)"
        var info = NotificationRoute(serverID: server.id).userInfo
        for (key, value) in content.userInfo { info[key] = value }
        notification.userInfo = info
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: content.identifier, content: notification, trigger: nil)
        )
    }

    /// Responder exige el dispositivo desbloqueado (`.authenticationRequired`).
    private func register(category id: String, for content: ClaudeAskNotice.Content) {
        var actions: [UNNotificationAction] = content.actionOptions.enumerated().map { index, option in
            UNNotificationAction(
                identifier: ClaudeAskNotice.optionActionID(index), title: option, options: [.authenticationRequired]
            )
        }
        if content.allowsText {
            actions.append(UNTextInputNotificationAction(
                identifier: ClaudeAskNotice.textActionID,
                title: String(localized: "Otra respuesta…"),
                options: [.authenticationRequired],
                textInputButtonTitle: String(localized: "Enviar"),
                textInputPlaceholder: String(localized: "Tu respuesta para Claude")
            ))
        }
        askCategories[id] = UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [], options: [])
        if askCategories.count > Self.maxAskCategories {
            for key in askCategories.keys.sorted().prefix(askCategories.count - Self.maxAskCategories) {
                askCategories[key] = nil
            }
        }
        UNUserNotificationCenter.current().setNotificationCategories(Set(askCategories.values))
    }

    /// Ya no hace falta (respondida o leída): se retira del Centro de notificaciones.
    func withdraw(identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    /// Respuesta o toque en una notificación de Claude.
    func handle(_ response: ClaudeAskNotice.Response) async {
        guard let hub else { return }
        switch response {
        case .answer(let serverID, let askID, let text):
            // Con el bloqueo de Argos activo no se responde desde fuera: se abre la app.
            if isAppLockEnabled {
                hub.follow(NotificationRoute(serverID: serverID))
                return
            }
            if let message = await hub.answerAsk(serverID: serverID, askID: askID, text: text) {
                postAnswerOutcome(message)
            }
        case .openAsk(let serverID, _):
            hub.follow(NotificationRoute(serverID: serverID))
        case .openNote(let serverID, let noteID):
            hub.openNote(serverID: serverID, noteID: noteID)
        }
    }

    private func postAnswerOutcome(_ message: String) {
        let notification = UNMutableNotificationContent()
        notification.title = String(localized: "Tu respuesta no llegó a Claude")
        notification.body = message
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "ask-outcome-\(UUID().uuidString)", content: notification, trigger: nil)
        )
    }
}
