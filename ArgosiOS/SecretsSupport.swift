//
//  SecretsSupport.swift
//  ArgosiOS
//
//  Gestor de secretos en iPhone/iPad: la pantalla compartida (ArgosUI) con el portapapeles de
//  iOS (solo este dispositivo y caducidad de 60 s), el aviso de peticiones pendientes en la
//  lista de servidores y la notificación local. Con la app bloqueada (Face ID) no se entrega
//  nada y la notificación no lleva nombres.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// Estado de bloqueo que lee el gestor (lo actualiza `ServerHub.setLocked`).
final class SecretLockFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(locked: Bool) { value = locked }

    var locked: Bool {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

struct SecretsScreenIOS: View {
    let hub: ServerHub

    var body: some View {
        SecretsScreen(broker: hub.secretBroker, copy: Self.copy, projects: projects)
            .navigationTitle(String(localized: "Secretos"))
            .navigationBarTitleDisplayMode(.inline)
    }

    private func projects(_ serverID: UUID) -> [Project] {
        hub.store.server(withID: serverID).map { hub.viewModel(for: $0).projects } ?? []
    }

    @MainActor
    static func copy(_ value: String) {
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: value]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
        )
    }
}

/// Fila «Claude pide N secretos» encima de la lista de servidores.
struct PendingSecretsBanner: View {
    let hub: ServerHub

    var body: some View {
        let count = hub.secretBroker.pending.count
        if count > 0 {
            Section {
                NavigationLink {
                    SecretsScreenIOS(hub: hub)
                } label: {
                    Label(String(localized: "Claude espera \(String(count)) secretos"), systemImage: "key.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}

extension AgentNotifier {

    /// Aviso de una petición de secreto. Con el bloqueo activo no se nombran secreto ni proyecto.
    func postSecretRequest(_ item: PendingSecret, hideNames: Bool) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Claude pide un secreto")
        content.body = hideNames ? String(localized: "Abre Argos para revisarlo.") : item.title
        content.sound = .default
        content.threadIdentifier = "argos-secrets"
        let request = UNNotificationRequest(identifier: "argos-secret-\(item.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Log.agent.error("Notificación de secreto: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
