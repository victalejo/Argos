//
//  ClaudeActivityNotifier+CommandWatch.swift
//  Argos
//
//  «Avísame cuando termine» en el Mac: la notificación local de un comando vigilado que
//  terminó. Cada aviso sale una sola vez, también entre arranques (`CommandWatchLedger`).
//  Tocarla abre esa sesión y ventana.
//

import Foundation
import UserNotifications

extension ClaudeActivityNotifier {

    private static let commandWatchLedgerKey = "commandWatch.delivered"

    func notifyCommandWatches(_ items: [CommandWatchDone], serverID: Server.ID, serverName: String) {
        guard !items.isEmpty else { return }
        var ledger = Self.loadCommandWatchLedger()
        let fresh = ledger.takeNew(items)
        Self.saveCommandWatchLedger(ledger)
        guard !fresh.isEmpty else { return }
        requestAuthorizationIfNeeded()
        for done in fresh {
            let notice = CommandWatchNotice.make(done, serverName: serverName, hideNames: false)
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.sound = .default
            content.threadIdentifier = "watch-\(serverID.uuidString)"
            if !done.session.isEmpty {
                content.userInfo = NotificationRoute(serverID: serverID, session: done.session, window: done.window).userInfo
            }
            let request = UNNotificationRequest(identifier: "watch-\(serverID.uuidString)-\(done.id)", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                if let error {
                    Log.terminal.error("Notificación de comando vigilado: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private static func loadCommandWatchLedger() -> CommandWatchLedger {
        guard let data = UserDefaults.standard.data(forKey: commandWatchLedgerKey) else { return CommandWatchLedger() }
        return (try? JSONDecoder().decode(CommandWatchLedger.self, from: data)) ?? CommandWatchLedger()
    }

    private static func saveCommandWatchLedger(_ ledger: CommandWatchLedger) {
        UserDefaults.standard.set(try? JSONEncoder().encode(ledger), forKey: commandWatchLedgerKey)
    }
}
