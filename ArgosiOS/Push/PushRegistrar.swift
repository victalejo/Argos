//
//  PushRegistrar.swift
//  ArgosiOS
//
//  Avisos push REALES, opcionales y desactivados por defecto (ver `ArgosCore/Push/` y
//  `relay/`). Es la única excepción al «sin servidor intermedio»: un relay que el propio
//  usuario despliega (un Worker de Cloudflare) recibe el aviso del servidor SSH y lo pasa a
//  APNs. Solo viajan el tipo de aviso y el nombre del proyecto (si el usuario lo permite).
//
//  Activar = permiso de notificaciones + token de APNs + registro en el relay (que devuelve
//  un id y un secreto, guardados en el Llavero) + instalar el script y el hook en los
//  servidores elegidos. Desactivar deshace todo y borra el dispositivo del relay.
//

import Foundation
import UIKit
import UserNotifications

final class PushAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in PushRegistrar.shared.didRegister(token: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        let message = String(describing: error)
        Task { @MainActor in PushRegistrar.shared.didFail(message) }
    }
}

@MainActor
final class PushRegistrar {
    static let shared = PushRegistrar()

    private static let enabledServersKey = "push.servers"
    private static let relayURLKey = "push.relayURL"
    private static let namesKey = "push.includesProjectName"

    private var tokenContinuation: CheckedContinuation<Data, Error>?
    private let defaults = UserDefaults.standard

    // MARK: - Estado

    var credentials: PushRelayCredentials? {
        KeychainStore.pushCredentials().flatMap { try? JSONDecoder().decode(PushRelayCredentials.self, from: Data($0.utf8)) }
    }

    var isEnabled: Bool { credentials != nil }
    var relayURLText: String { defaults.string(forKey: Self.relayURLKey) ?? "" }
    var includesProjectName: Bool { defaults.object(forKey: Self.namesKey) as? Bool ?? true }

    /// Servidores donde el hook de push está instalado.
    var enabledServerIDs: Set<UUID> {
        Set((defaults.stringArray(forKey: Self.enabledServersKey) ?? []).compactMap(UUID.init))
    }

    /// ¿El aviso de este servidor ya lo da el push (y el local sería un duplicado)?
    func isActive(on server: Server) -> Bool { isEnabled && enabledServerIDs.contains(server.id) }

    private func setEnabledServers(_ ids: Set<UUID>) {
        defaults.set(ids.map(\.uuidString), forKey: Self.enabledServersKey)
    }

    // MARK: - Activar

    /// Registra este iPhone en el relay y deja los avisos listos. Lanza con un mensaje claro
    /// si algo falla; en ese caso no se instala nada.
    func enable(relayURL text: String, registrationToken: String, includesProjectName: Bool) async throws {
        let url = try PushRelayRules.validatedURL(text)
        let token = registrationToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw PushRelayError.rejected(401) }
        let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        guard granted else { throw PushRelayError.notAllowed }

        let deviceToken = try await requestDeviceToken()
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        var request = URLRequest(url: url.appendingPathComponent("v1/register"), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try PushRelayRules.registerBody(deviceToken: deviceToken, sandbox: sandbox)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw PushRelayError.rejected(status) }
        var fresh = try PushRelayRules.parseRegistration(data, relayURL: url)
        fresh.includesProjectName = includesProjectName

        // Un registro anterior (otro relay o secreto viejo) se sustituye.
        if let old = credentials { await forget(old, on: enabledServerIDs) }
        try KeychainStore.setPushCredentials(String(decoding: try JSONEncoder().encode(fresh), as: UTF8.self))
        try KeychainStore.setPushRegistrationToken(token)
        defaults.set(url.absoluteString, forKey: Self.relayURLKey)
        defaults.set(includesProjectName, forKey: Self.namesKey)
        setEnabledServers([])
    }

    private func requestDeviceToken() async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            tokenContinuation = continuation
            UIApplication.shared.registerForRemoteNotifications()
            // iOS no siempre responde (sin red, simulador sin cuenta): no se espera sin fin.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.didFail("no response from APNs")
            }
        }
    }

    func didRegister(token: Data) {
        tokenContinuation?.resume(returning: token)
        tokenContinuation = nil
    }

    func didFail(_ message: String) {
        tokenContinuation?.resume(throwing: PushRelayError.rejected(0))
        tokenContinuation = nil
        Log.ssh.notice("Push: sin token de APNs: \(message, privacy: .public)")
    }

    // MARK: - Servidores

    /// Instala (o quita) el aviso en un servidor.
    func setServer(_ server: Server, enabled: Bool) async throws {
        guard let credentials else { return }
        let service = server.makeService()
        defer { Task { await service.disconnect() } }
        var ids = enabledServerIDs
        if enabled {
            try await service.installPush(credentials)
            ids.insert(server.id)
        } else {
            try await service.uninstallPush(deviceID: credentials.deviceID)
            ids.remove(server.id)
        }
        setEnabledServers(ids)
    }

    // MARK: - Desactivar

    /// Quita el aviso de todos los servidores (los que no responden se reintentan a mano:
    /// el relay deja de reconocer el dispositivo igualmente) y borra el registro.
    func disable() async {
        guard let credentials else { return }
        await forget(credentials, on: enabledServerIDs)
        KeychainStore.deleteSecretsForPush()
        setEnabledServers([])
        UIApplication.shared.unregisterForRemoteNotifications()
    }

    private func forget(_ credentials: PushRelayCredentials, on serverIDs: Set<UUID>) async {
        for server in ServerStore().servers where serverIDs.contains(server.id) {
            let service = server.makeService()
            do { try await service.uninstallPush(deviceID: credentials.deviceID) } catch {
                Log.ssh.notice("Push: no se pudo quitar de «\(server.name, privacy: .private)»: \(error.userMessage, privacy: .public)")
            }
            await service.disconnect()
        }
        var request = URLRequest(url: credentials.relayURL.appendingPathComponent("v1/device"), timeoutInterval: 10)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(credentials.deviceID).\(credentials.secret)", forHTTPHeaderField: "Authorization")
        _ = try? await URLSession.shared.data(for: request)
    }
}
