//
//  AgentNotifier+CommandWatch.swift
//  ArgosiOS
//
//  «Avísame cuando termine» en iPhone/iPad: la notificación local de un comando vigilado
//  (con la app delante, desde la lectura del servidor; en segundo plano, desde el
//  BGAppRefresh de `AgentNotifier`). Cada aviso sale una sola vez, también entre
//  arranques (`CommandWatchLedger`). Con el bloqueo de Face ID ni la orden ni la sesión
//  salen en la notificación. Tocarla abre esa ventana (tras Face ID si está activo).
//

import Foundation
import UserNotifications

extension AgentNotifier {

    nonisolated static let commandWatchPrefix = "watch-"
    static let commandWatchServersKey = "commandWatch.servers"
    private static let commandWatchLedgerKey = "commandWatch.delivered"

    /// Se armó un aviso en este servidor: se revisa también en segundo plano.
    func didArmCommandWatch(on server: Server) {
        var servers = watchedServers(Self.commandWatchServersKey)
        guard servers.insert(server.id.uuidString).inserted else { return }
        UserDefaults.standard.set(Array(servers), forKey: Self.commandWatchServersKey)
    }

    /// Ya no quedan vigilantes en el servidor: deja de revisarse por esto.
    func forgetCommandWatches(on server: Server) {
        var servers = watchedServers(Self.commandWatchServersKey)
        guard servers.remove(server.id.uuidString) != nil else { return }
        UserDefaults.standard.set(Array(servers), forKey: Self.commandWatchServersKey)
    }

    func postCommandWatches(_ items: [CommandWatchDone], server: Server) {
        guard !items.isEmpty else { return }
        var ledger = Self.loadLedger()
        let fresh = ledger.takeNew(items)
        Self.saveLedger(ledger)
        let defaults = UserDefaults.standard
        let hideNames = !AppLockPolicy.exposesProjectNames(
            enabled: defaults.bool(forKey: AppLockPolicy.enabledKey),
            exposesWhenLocked: defaults.bool(forKey: AppLockPolicy.exposesProjectsWhenLockedKey)
        )
        for done in fresh {
            let notice = CommandWatchNotice.make(done, serverName: hideNames ? nil : server.name, hideNames: hideNames)
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            content.sound = .default
            content.threadIdentifier = "\(Self.commandWatchPrefix)\(server.id.uuidString)"
            if !done.session.isEmpty {
                content.userInfo = NotificationRoute(serverID: server.id, session: done.session, window: done.window).userInfo
            }
            let id = "\(Self.commandWatchPrefix)\(server.id.uuidString)-\(done.id)"
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    private static func loadLedger() -> CommandWatchLedger {
        guard let data = UserDefaults.standard.data(forKey: commandWatchLedgerKey) else { return CommandWatchLedger() }
        return (try? JSONDecoder().decode(CommandWatchLedger.self, from: data)) ?? CommandWatchLedger()
    }

    private static func saveLedger(_ ledger: CommandWatchLedger) {
        UserDefaults.standard.set(try? JSONEncoder().encode(ledger), forKey: commandWatchLedgerKey)
    }
}
