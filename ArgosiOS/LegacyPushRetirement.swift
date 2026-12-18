//
//  LegacyPushRetirement.swift
//  ArgosiOS
//
//  Los avisos push con relay propio se retiraron. Quien los tenía activos (credenciales del
//  relay en el Llavero) aún tiene en sus servidores el hook que avisa al relay: al volver a
//  primer plano se quita de cada servidor donde se instaló (`removeLegacyPush`), se da de
//  baja el dispositivo en el relay y se borra el registro. Un servidor que no responde se
//  reintenta la próxima vez; no se avisa al usuario (no hay nada que pueda hacer él).
//

import UIKit

@MainActor
final class LegacyPushRetirement {
    static let shared = LegacyPushRetirement()

    private static let enabledServersKey = "push.servers"
    private static let obsoleteKeys = ["push.servers", "push.relayURL", "push.includesProjectName"]

    private var isRunning = false
    private let defaults = UserDefaults.standard

    func runIfNeeded() async {
        guard !isRunning, let json = KeychainStore.pushCredentials() else { return }
        isRunning = true
        defer { isRunning = false }
        guard let credentials = try? JSONDecoder().decode(LegacyPush.Credentials.self, from: Data(json.utf8)) else {
            finish(credentials: nil)
            return
        }
        let pending = Set((defaults.stringArray(forKey: Self.enabledServersKey) ?? []).compactMap(UUID.init))
        var failed: Set<UUID> = []
        for server in ServerStore().servers where pending.contains(server.id) {
            let service = server.makeService()
            do {
                try await ConnectionPriority.background { try await service.removeLegacyPush(deviceID: credentials.deviceID) }
            } catch {
                failed.insert(server.id)
                Log.ssh.notice("Push retirado: no se pudo limpiar «\(server.name, privacy: .private)»: \(error.userMessage, privacy: .public)")
            }
            await service.disconnect()
        }
        guard failed.isEmpty else {
            defaults.set(failed.map(\.uuidString), forKey: Self.enabledServersKey)
            return
        }
        finish(credentials: credentials)
    }

    private func finish(credentials: LegacyPush.Credentials?) {
        if let credentials {
            var request = URLRequest(url: credentials.relayURL.appendingPathComponent("v1/device"), timeoutInterval: 10)
            request.httpMethod = "DELETE"
            request.setValue("Bearer \(credentials.deviceID).\(credentials.secret)", forHTTPHeaderField: "Authorization")
            Task.detached { _ = try? await URLSession.shared.data(for: request) }
        }
        KeychainStore.deleteSecretsForPush()
        for key in Self.obsoleteKeys { defaults.removeObject(forKey: key) }
        UIApplication.shared.unregisterForRemoteNotifications()
    }
}
