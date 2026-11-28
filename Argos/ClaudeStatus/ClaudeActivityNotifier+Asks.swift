//
//  ClaudeActivityNotifier+Asks.swift
//  Argos
//
//  Notificaciones de las preguntas (`argos ask`) y los avisos (`argos notify`) de Claude en
//  el Mac. Cada pregunta lleva su categoría con una acción por opción (hasta 4) y «Otra
//  respuesta…» con texto; el contenido lo decide `ClaudeAskNotice` (lógica compartida).
//

import AppKit
import UserNotifications

extension ClaudeActivityNotifier {

    /// Como mucho tantas categorías de preguntas registradas a la vez.
    private static let maxAskCategories = 20

    func notifyQuestion(_ ask: ClaudeAsk, serverID: Server.ID, serverName: String, place: String, urgent: Bool) {
        requestAuthorizationIfNeeded()
        let content = ClaudeAskNotice.content(ask, serverID: serverID, serverName: serverName, place: place, locked: false)
        if let categoryID = content.categoryID { register(category: categoryID, for: content) }
        let notification = UNMutableNotificationContent()
        notification.title = content.title
        notification.subtitle = content.subtitle
        notification.body = content.body
        notification.sound = urgent ? .default : nil
        notification.interruptionLevel = urgent ? .timeSensitive : .passive
        notification.threadIdentifier = "ask-\(serverID.uuidString)"
        notification.categoryIdentifier = content.categoryID ?? ""
        var info = NotificationRoute(serverID: serverID).userInfo
        for (key, value) in content.userInfo { info[key] = value }
        info[ClaudeAskNotice.actionOptionsKey] = content.actionOptions
        notification.userInfo = info
        add(UNNotificationRequest(identifier: content.identifier, content: notification, trigger: nil), kind: "pregunta")
    }

    /// `urgent`: lo decide el tope de la app (`ClaudeNoteLimiter`), no solo el aviso.
    func notifyNote(_ note: ClaudeNote, serverID: Server.ID, serverName: String, place: String, urgent: Bool) {
        requestAuthorizationIfNeeded()
        let content = ClaudeAskNotice.noteContent(note, serverID: serverID, serverName: serverName, place: place, locked: false)
        let notification = UNMutableNotificationContent()
        notification.title = content.title
        notification.subtitle = content.subtitle
        notification.body = content.body
        // Urgente: suena. Normal: pasivo y sin sonido (va sobre todo a la bandeja).
        notification.sound = urgent ? .default : nil
        notification.interruptionLevel = urgent ? .timeSensitive : .passive
        notification.threadIdentifier = "note-\(serverID.uuidString)"
        var info = NotificationRoute(serverID: serverID).userInfo
        for (key, value) in content.userInfo { info[key] = value }
        notification.userInfo = info
        add(UNNotificationRequest(identifier: content.identifier, content: notification, trigger: nil), kind: "aviso")
    }

    /// Ya no hace falta (respondida o leída en otro sitio): se retira del Centro de notificaciones.
    func withdraw(identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    /// Resultado de responder desde una notificación (solo si hay algo que contar).
    func notifyAnswerOutcome(_ message: String, serverName: String) {
        let notification = UNMutableNotificationContent()
        notification.title = String(localized: "Tu respuesta no llegó a Claude")
        notification.subtitle = serverName
        notification.body = message
        add(UNNotificationRequest(identifier: "ask-outcome-\(UUID().uuidString)", content: notification, trigger: nil), kind: "respuesta")
    }

    func deliver(_ response: ClaudeAskNotice.Response) {
        if let messageHandler {
            messageHandler(response)
        } else {
            pendingResponses.append(response)
        }
    }

    func flushPendingResponses() {
        guard let messageHandler, !pendingResponses.isEmpty else { return }
        let pending = pendingResponses
        pendingResponses = []
        pending.forEach(messageHandler)
    }

    private func register(category id: String, for content: ClaudeAskNotice.Content) {
        var actions: [UNNotificationAction] = content.actionOptions.enumerated().map { index, option in
            UNNotificationAction(identifier: ClaudeAskNotice.optionActionID(index), title: option, options: [])
        }
        if content.allowsText {
            actions.append(UNTextInputNotificationAction(
                identifier: ClaudeAskNotice.textActionID,
                title: String(localized: "Otra respuesta…"),
                options: [],
                textInputButtonTitle: String(localized: "Enviar"),
                textInputPlaceholder: String(localized: "Tu respuesta para Claude")
            ))
        }
        askCategories[id] = UNNotificationCategory(identifier: id, actions: actions, intentIdentifiers: [], options: [])
        if askCategories.count > Self.maxAskCategories {
            // Las más antiguas (el id empieza por la hora de la pregunta).
            for key in askCategories.keys.sorted().prefix(askCategories.count - Self.maxAskCategories) {
                askCategories[key] = nil
            }
        }
        UNUserNotificationCenter.current().setNotificationCategories(Set(askCategories.values))
    }

    private func add(_ request: UNNotificationRequest, kind: String) {
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Log.terminal.error("Notificación de \(kind, privacy: .public) de Claude: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
