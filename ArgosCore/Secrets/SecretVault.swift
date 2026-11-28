//
//  SecretVault.swift
//  ArgosCore
//
//  La bóveda: secretos del usuario en el Llavero de Apple, por NOMBRE (un mismo secreto
//  sirve para varios proyectos y servidores).
//
//   - Se sincroniza por iCloud (`kSecAttrSynchronizable`) entre la variante App Store del Mac
//     y el iPhone/iPad; la variante GitHub del Mac no tiene iCloud: ahí es solo local.
//   - El Llavero no admite a la vez sincronización y `SecAccessControl(.userPresence)`: el
//     elemento es `WhenUnlocked` y la presencia (Face ID / Touch ID / código) la exige la app
//     antes de LEER un valor por acción del usuario (`SecretAuthenticating`). Las entregas
//     recordadas no la piden (esa es la decisión del usuario al recordar).
//   - Los metadatos (nota, fechas, origen, huellas HMAC para buscar fugas) van en
//     `kSecAttrGeneric`: listar no descifra ningún valor.
//

import Foundation
import Security

struct SecretVaultItem: Identifiable, Hashable, Sendable, Codable {
    let name: String
    var note: String
    var createdAt: Date
    var updatedAt: Date
    /// Lo generó Argos (nadie lo ha visto).
    var generated: Bool
    /// Lo guardó Claude con `argos-secret save` (de dónde vino).
    var origin: String?
    /// Huellas HMAC del valor (ver `SecretLeakScanner`): permiten buscar fugas sin el valor.
    var fingerprints: [String]

    var id: String { name }
}

enum SecretVaultError: LocalizedError, Equatable {
    case invalidName
    case emptyValue
    case tooLarge
    case notFound(String)
    case keychain(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidName:
            return String(localized: "Nombre no válido: usa letras, números y _ (como una variable de entorno).")
        case .emptyValue:
            return String(localized: "El valor está vacío.")
        case .tooLarge:
            return String(localized: "El valor pasa de 64 KB.")
        case .notFound(let name):
            return String(localized: "\(name) no está en la bóveda.")
        case .keychain(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? String(status)
            return String(localized: "Error del Llavero: \(message)")
        }
    }
}

/// Acceso a la bóveda (Llavero en la app; en memoria en los tests).
protocol SecretVaultStoring: Sendable {
    /// Nombres y metadatos (sin descifrar valores).
    func items() throws -> [SecretVaultItem]
    func value(named name: String) throws -> String?
    /// Crea o reemplaza; devuelve el elemento con sus metadatos al día.
    @discardableResult
    func save(name: String, value: String, note: String, generated: Bool, origin: String?) throws -> SecretVaultItem
    func delete(name: String) throws
    /// Clave HMAC de las huellas (se crea la primera vez; viaja con la bóveda).
    func fingerprintKey() throws -> Data
    /// ¿Se sincroniza por iCloud?
    var synchronizes: Bool { get }
}

enum SecretVaultLimits {
    static let maxValueBytes = 65_536
}

/// Bóveda real sobre el Llavero.
struct KeychainSecretVault: SecretVaultStoring {
    static let service = "com.iaportafolio.argos.vault"
    static let keyService = "com.iaportafolio.argos.vault-key"

    let synchronizes: Bool

    /// iCloud solo donde hay entitlement: iPhone/iPad y el Mac de la App Store.
    static var defaultSynchronizes: Bool {
        #if os(iOS) || APPSTORE
        return true
        #else
        return false
        #endif
    }

    init(synchronizes: Bool = KeychainSecretVault.defaultSynchronizes) {
        self.synchronizes = synchronizes
    }

    private func baseQuery(service: String, account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: synchronizes ? kCFBooleanTrue as Any : kCFBooleanFalse as Any,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        #if os(macOS)
        // La sincronización exige el llavero de protección de datos (iOS lo usa siempre).
        if synchronizes { query[kSecUseDataProtectionKeychain as String] = true }
        #endif
        return query
    }

    func items() throws -> [SecretVaultItem] {
        var query = baseQuery(service: Self.service, account: nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = result as? [[String: Any]] else { throw SecretVaultError.keychain(status) }
        return rows.compactMap { row in
            guard let name = row[kSecAttrAccount as String] as? String, SecretName.isValid(name) else { return nil }
            let data = row[kSecAttrGeneric as String] as? Data
            return data.flatMap { try? JSONDecoder().decode(SecretVaultItem.self, from: $0) }
                ?? SecretVaultItem(name: name, note: "", createdAt: Date(), updatedAt: Date(), generated: false, origin: nil, fingerprints: [])
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func value(named name: String) throws -> String? {
        try readData(service: Self.service, account: name).map { String(decoding: $0, as: UTF8.self) }
    }

    @discardableResult
    func save(name: String, value: String, note: String, generated: Bool, origin: String?) throws -> SecretVaultItem {
        guard SecretName.isValid(name) else { throw SecretVaultError.invalidName }
        guard !value.isEmpty else { throw SecretVaultError.emptyValue }
        guard value.utf8.count <= SecretVaultLimits.maxValueBytes else { throw SecretVaultError.tooLarge }
        let previous = try items().first { $0.name == name }
        let now = Date()
        let item = SecretVaultItem(
            name: name, note: note, createdAt: previous?.createdAt ?? now, updatedAt: now,
            generated: generated, origin: origin,
            fingerprints: SecretLeakScanner.fingerprints(of: value, key: try fingerprintKey())
        )
        try write(service: Self.service, account: name, data: Data(value.utf8), generic: try JSONEncoder().encode(item))
        return item
    }

    func delete(name: String) throws {
        let status = SecItemDelete(baseQuery(service: Self.service, account: name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretVaultError.keychain(status) }
    }

    func fingerprintKey() throws -> Data {
        if let existing = try readData(service: Self.keyService, account: "hmac"), existing.count == 32 { return existing }
        let fresh = Data(try SecretGenerator.systemRandom(32))
        try write(service: Self.keyService, account: "hmac", data: fresh, generic: nil)
        return fresh
    }

    // MARK: - Llavero

    private func readData(service: String, account: String) throws -> Data? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw SecretVaultError.keychain(status) }
        return data
    }

    private func write(service: String, account: String, data: Data, generic: Data?) throws {
        let query = baseQuery(service: service, account: account)
        var attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: synchronizes ? kSecAttrAccessibleWhenUnlocked : kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        if let generic { attributes[kSecAttrGeneric as String] = generic }
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw SecretVaultError.keychain(update) }
        let add = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        guard add == errSecSuccess else { throw SecretVaultError.keychain(add) }
    }
}
