//
//  MacSecretsWindow.swift
//  Argos
//
//  Ventana «Secretos» del Mac (menú Ventana → Secretos…, ⌥⌘S, o desde «Te necesita»): la
//  pantalla compartida de ArgosUI con el portapapeles del Mac. Lo copiado se borra a los 60 s
//  si nadie lo ha sustituido, y se marca como confidencial para los gestores de portapapeles.
//

import AppKit
import SwiftUI
import UserNotifications

struct MacSecretsWindow: View {
    let model: ArgosAppModel

    var body: some View {
        SecretsScreen(broker: model.secretBroker, copy: MacSecretClipboard.copy, projects: projects)
            .frame(minWidth: 620, minHeight: 480)
            .navigationTitle(String(localized: "Secretos"))
    }

    private func projects(_ serverID: UUID) -> [Project] {
        model.vms[serverID]?.projects ?? []
    }
}

enum MacSecretClipboard {
    static let clearDelay: TimeInterval = 60

    @MainActor
    static func copy(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        // Convención de los gestores de portapapeles para no guardar el contenido.
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let change = pasteboard.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + clearDelay) {
            if NSPasteboard.general.changeCount == change { NSPasteboard.general.clearContents() }
        }
    }
}

extension ClaudeActivityNotifier {

    /// Aviso de una petición de secreto (sin valores; nombres y proyecto sí, en el Mac no hay
    /// bloqueo de la app).
    func notifySecretRequest(_ item: PendingSecret) {
        requestAuthorizationIfNeeded()
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Claude pide un secreto")
        content.subtitle = "\(item.projectName) · \(item.serverName)"
        content.body = item.title
        content.sound = .default
        content.threadIdentifier = "argos-secrets"
        let request = UNNotificationRequest(identifier: "argos-secret-\(item.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Log.terminal.error("Notificación de secreto: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
