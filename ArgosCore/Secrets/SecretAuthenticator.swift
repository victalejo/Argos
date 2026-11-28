//
//  SecretAuthenticator.swift
//  ArgosCore
//
//  Presencia del usuario antes de usar un valor de la bóveda por una acción suya (aprobar,
//  copiar, rotar, revocar): Face ID, Touch ID o, si no hay biometría, el código o la
//  contraseña del dispositivo. Sin código ni biometría configurados, se niega (no hay forma
//  de saber quién tiene el dispositivo).
//

import Foundation
import LocalAuthentication

@MainActor
protocol SecretAuthenticating: AnyObject {
    func authenticate(reason: String) async -> Bool
}

@MainActor
final class DeviceOwnerAuthenticator: SecretAuthenticating {
    func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            Log.store.notice("Secretos: el dispositivo no puede autenticar al usuario")
            return false
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            return false
        }
    }
}

/// Redacción de valores de la bóveda en «Copiar diagnóstico» (por huellas: no hace falta el
/// valor). La alimenta `SecretBroker` al leer la bóveda.
final class SecretFingerprintRedaction: @unchecked Sendable {
    static let shared = SecretFingerprintRedaction()

    private let lock = NSLock()
    private var fingerprints: [String: String] = [:]
    private var key: Data?

    func update(fingerprints: [String: String], key: Data?) {
        lock.lock()
        defer { lock.unlock() }
        self.fingerprints = fingerprints
        self.key = key
    }

    /// Sustituye por `marker` cada línea o trozo cuyo HMAC coincida con un secreto.
    func redact(_ text: String, marker: String) -> String {
        lock.lock()
        let fingerprints = self.fingerprints
        let key = self.key
        lock.unlock()
        guard let key, !fingerprints.isEmpty else { return text }
        var result = text
        for candidate in Set(SecretLeakScanner.candidates(in: text).map(String.init)).sorted(by: { $0.count > $1.count })
        where fingerprints[SecretLeakScanner.fingerprint(Substring(candidate), key: key)] != nil {
            result = result.replacingOccurrences(of: candidate, with: marker)
        }
        return result
    }
}
