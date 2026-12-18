//
//  WorkSigning.swift
//  ArgosCore
//
//  Clave con la que este dispositivo firma lo que un nodo hará sin él (Argos 3.0, fase 3):
//  lanzar una tarea a una hora. Es un par P-256 del Secure Enclave, que nunca sale del
//  dispositivo y solo se usa con él desbloqueado; donde no hay Secure Enclave (simulador, Mac
//  Intel sin T2), una clave de software en el Llavero, solo de este dispositivo. La pública
//  se registra en cada nodo por SSH desde el propio dispositivo (nunca en el central: quien lo
//  controlara podría colar su clave), y el nodo verifica con `openssl` (ECDSA P-256 + SHA-256).
//

import CryptoKit
import Foundation
import Security

protocol WorkSigner: Sendable {
    /// 16 hex del SHA-256 de la clave pública (DER): nombra su archivo en el nodo.
    var keyID: String { get }
    var publicKeyPEM: String { get }
    /// Firma ECDSA P-256 sobre el SHA-256 de `data`, en DER (lo que lee `openssl dgst -verify`).
    func signature(for data: Data) throws -> Data
}

enum WorkSigning {

    static let keyIDPattern = "^[0-9a-f]{16}$"

    static func keyID(publicKeyDER: Data) -> String {
        SHA256.hash(data: publicKeyDER).map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    /// `p256:<clave>:<firma DER en base64>`: el campo `sig` del evento.
    static func signatureField(keyID: String, signature: Data) -> String {
        "p256:\(keyID):\(signature.base64EncodedString())"
    }
}

/// Clave de software (tests y dispositivos sin Secure Enclave).
struct WorkSoftwareSigner: WorkSigner {
    let rawKey: Data

    init(rawKey: Data) throws {
        _ = try P256.Signing.PrivateKey(rawRepresentation: rawKey)
        self.rawKey = rawKey
    }

    static func generate() -> WorkSoftwareSigner {
        // Una clave recién creada siempre tiene una representación válida.
        try! WorkSoftwareSigner(rawKey: P256.Signing.PrivateKey().rawRepresentation)
    }

    private var key: P256.Signing.PrivateKey { try! P256.Signing.PrivateKey(rawRepresentation: rawKey) }
    var keyID: String { WorkSigning.keyID(publicKeyDER: key.publicKey.derRepresentation) }
    var publicKeyPEM: String { key.publicKey.pemRepresentation }

    func signature(for data: Data) throws -> Data {
        try key.signature(for: data).derRepresentation
    }
}

/// Clave del Secure Enclave: `blob` solo lo puede usar el Secure Enclave de este dispositivo.
struct WorkEnclaveSigner: WorkSigner {
    let blob: Data
    let keyID: String
    let publicKeyPEM: String

    init(blob: Data) throws {
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob)
        self.blob = blob
        keyID = WorkSigning.keyID(publicKeyDER: key.publicKey.derRepresentation)
        publicKeyPEM = key.publicKey.pemRepresentation
    }

    func signature(for data: Data) throws -> Data {
        try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob).signature(for: data).derRepresentation
    }
}

enum WorkDeviceKeyError: LocalizedError {
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let detail):
            return String(localized: "No se pudo preparar la clave de este dispositivo: \(detail)")
        }
    }
}

/// La clave de este dispositivo: la del Llavero o una nueva la primera vez.
enum WorkDeviceKey {

    @MainActor private static var cached: (any WorkSigner)?

    @MainActor
    static func signer() throws -> any WorkSigner {
        if let cached { return cached }
        let signer = try loadOrCreate()
        cached = signer
        return signer
    }

    /// Nombre que se ve en la lista de dispositivos de un nodo.
    static var displayName: String {
        #if os(macOS)
        return Host.current().localizedName ?? "Mac"
        #else
        return "iPhone/iPad"
        #endif
    }

    private static func loadOrCreate() throws -> any WorkSigner {
        if let blob = KeychainStore.workDeviceKey(kind: .enclave), let signer = try? WorkEnclaveSigner(blob: blob) {
            return signer
        }
        if let raw = KeychainStore.workDeviceKey(kind: .software), let signer = try? WorkSoftwareSigner(rawKey: raw) {
            return signer
        }
        if SecureEnclave.isAvailable, let signer = try? createEnclaveKey() {
            return signer
        }
        let signer = WorkSoftwareSigner.generate()
        do {
            try KeychainStore.setWorkDeviceKey(signer.rawKey, kind: .software)
        } catch {
            throw WorkDeviceKeyError.unavailable(error.userMessage)
        }
        return signer
    }

    private static func createEnclaveKey() throws -> WorkEnclaveSigner {
        var failure: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &failure
        ) else {
            throw WorkDeviceKeyError.unavailable(failure.map { String(describing: $0.takeRetainedValue()) } ?? "SecAccessControl")
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        try KeychainStore.setWorkDeviceKey(key.dataRepresentation, kind: .enclave)
        return try WorkEnclaveSigner(blob: key.dataRepresentation)
    }
}
