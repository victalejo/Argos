//
//  VaultDeviceKey.swift
//  ArgosCore
//
//  La clave maestra de la bóveda de cada servidor, recordada en ESTE dispositivo (llavero,
//  nunca sincronizado) para no teclear la frase cada vez, y la confirmación del usuario
//  (Touch ID / Face ID o la contraseña del equipo) antes de usarla.
//

import Foundation
import LocalAuthentication
import Security

protocol VaultMasterKeyStoring: Sendable {
    func master(for serverID: UUID) -> Data?
    func setMaster(_ master: Data?, for serverID: UUID) throws
}

/// Llavero del dispositivo (`WhenUnlockedThisDeviceOnly`: ni copias ni iCloud).
struct VaultKeychainStore: VaultMasterKeyStoring {
    static let service = "com.iaportafolio.argos.vault-master"

    private func query(_ serverID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: serverID.uuidString,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func master(for serverID: UUID) -> Data? {
        var request = query(serverID)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, data.count == VaultCrypto.masterKeyLength else {
            if status != errSecItemNotFound && status != errSecSuccess {
                Log.store.error("Bóveda: lectura del llavero falló: \(status)")
            }
            return nil
        }
        return data
    }

    func setMaster(_ master: Data?, for serverID: UUID) throws {
        let base = query(serverID)
        guard let master else {
            let status = SecItemDelete(base as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                throw KeychainStore.KeychainError.unexpectedStatus(status)
            }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: master,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let update = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if update == errSecItemNotFound {
            let add = SecItemAdd(base.merging(attributes) { _, new in new } as CFDictionary, nil)
            guard add == errSecSuccess else { throw KeychainStore.KeychainError.unexpectedStatus(add) }
        } else if update != errSecSuccess {
            throw KeychainStore.KeychainError.unexpectedStatus(update)
        }
    }
}

/// Confirmación del dueño del dispositivo antes de usar la clave recordada.
typealias VaultPresenceCheck = @MainActor @Sendable (String) async -> Bool

enum VaultUserPresence {
    /// Touch ID / Face ID o la contraseña del equipo. Sin ningún método configurado
    /// (iPhone sin código) no hay con qué confirmar y se acepta.
    @MainActor
    static func confirm(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            Log.store.notice("Bóveda: el dispositivo no tiene con qué confirmar al usuario; se acepta.")
            return true
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            Log.store.notice("Bóveda: confirmación cancelada o fallida: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
