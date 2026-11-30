//
//  VaultCrypto.swift
//  ArgosCore
//
//  Criptografía de la bóveda (lógica pura). El MISMO formato lo lee y escribe el script
//  del servidor (`VaultScript`) con `openssl`, y Android lo porta byte a byte:
//
//   - Clave maestra: 32 bytes aleatorios. De ella salen, con HMAC-SHA256 y etiquetas fijas,
//     la contraseña de cifrado (64 hex: es la que lee `openssl enc -pass file:`), la clave
//     del MAC y el identificador de la clave (16 hex).
//   - Valor: `openssl enc -aes-256-cbc -salt -pbkdf2 -iter 10000 -md sha256` (cabecera
//     `Salted__` + sal de 8 bytes + texto cifrado) y, encima, HMAC-SHA256 del texto cifrado
//     (cifrar-y-luego-autenticar). El servidor calcula el HMAC con los bloques ipad/opad
//     que recibe al desbloquear, así que ninguna clave pasa nunca por la línea de comandos.
//   - Cabecera (`vault.json`): la clave maestra envuelta con AES-GCM bajo una clave
//     derivada de la frase maestra (PBKDF2-HMAC-SHA256). Solo la usan las apps.
//

import CommonCrypto
import CryptoKit
import Foundation
import Security

enum VaultCryptoError: Error, Equatable {
    case randomFailed
    case keyDerivationFailed
    case cipherFailed
    case malformedValue
    case wrongKey
    case integrity
}

/// Claves de trabajo derivadas de la clave maestra.
struct VaultKeys: Sendable, Equatable {
    /// Contraseña de `openssl enc` (64 caracteres hex).
    let encryptionPassword: String
    /// Clave del HMAC (32 bytes).
    let macKey: Data
    /// Identificador público de la clave maestra (16 hex): va en cada valor cifrado.
    let keyID: String

    init(master: Data) {
        precondition(master.count == VaultCrypto.masterKeyLength)
        let key = SymmetricKey(data: master)
        func label(_ text: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key)) }
        encryptionPassword = label("argos-vault-enc").hexString
        macKey = label("argos-vault-mac")
        keyID = String(label("argos-vault-id").hexString.prefix(16))
    }

    /// Bloques de 64 bytes del HMAC (clave rellenada con ceros XOR 0x36 / 0x5c).
    var macPads: (inner: Data, outer: Data) {
        var padded = [UInt8](macKey)
        padded += [UInt8](repeating: 0, count: 64 - padded.count)
        return (Data(padded.map { $0 ^ 0x36 }), Data(padded.map { $0 ^ 0x5c }))
    }
}

enum VaultCrypto {

    static let masterKeyLength = 32
    /// Iteraciones de PBKDF2 de `openssl enc` (la contraseña ya es aleatoria: basta poco).
    static let valueIterations: UInt32 = 10_000
    /// Iteraciones de PBKDF2 de la frase maestra.
    static let passphraseIterations: UInt32 = 600_000
    static let valueHeader = "argos-vault-value 1"
    private static let saltedMagic = Data("Salted__".utf8)

    static func randomBytes(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw VaultCryptoError.randomFailed
        }
        return Data(bytes)
    }

    static func newMasterKey() throws -> Data { try randomBytes(masterKeyLength) }

    // MARK: - Valores (compatibles con openssl)

    /// Archivo `value` de un secreto (4 líneas): cabecera, `keyid=`, `mac=` y el texto
    /// cifrado en base64. `salt` solo se fija en los tests y goldens.
    static func sealValue(_ plaintext: Data, keys: VaultKeys, salt: Data? = nil) throws -> String {
        let salt = try salt ?? randomBytes(8)
        precondition(salt.count == 8)
        let derived = try pbkdf2(password: Data(keys.encryptionPassword.utf8), salt: salt,
                                 iterations: valueIterations, length: 48)
        let encrypted = try aesCBC(encrypt: true, data: plaintext, key: derived.prefix(32), iv: derived.suffix(16))
        let ciphertext = saltedMagic + salt + encrypted
        let mac = Data(HMAC<SHA256>.authenticationCode(for: ciphertext, using: SymmetricKey(data: keys.macKey)))
        return "\(valueHeader)\nkeyid=\(keys.keyID)\nmac=\(mac.hexString)\n\(ciphertext.base64EncodedString())\n"
    }

    /// Descifra un archivo `value`. Lanza `wrongKey` si se cifró con otra clave e
    /// `integrity` si el MAC no cuadra.
    static func openValue(_ file: String, keys: VaultKeys) throws -> Data {
        let lines = file.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 4, lines[0] == valueHeader,
              lines[1].hasPrefix("keyid="), lines[2].hasPrefix("mac="),
              let ciphertext = Data(base64Encoded: lines[3]),
              ciphertext.count > 16, ciphertext.prefix(8) == saltedMagic
        else { throw VaultCryptoError.malformedValue }
        guard String(lines[1].dropFirst(6)) == keys.keyID else { throw VaultCryptoError.wrongKey }
        guard let expected = Data(hexString: String(lines[2].dropFirst(4))),
              HMAC<SHA256>.isValidAuthenticationCode(expected, authenticating: ciphertext, using: SymmetricKey(data: keys.macKey))
        else { throw VaultCryptoError.integrity }
        let salt = ciphertext.subdata(in: 8..<16)
        let derived = try pbkdf2(password: Data(keys.encryptionPassword.utf8), salt: salt,
                                 iterations: valueIterations, length: 48)
        return try aesCBC(encrypt: false, data: ciphertext.subdata(in: 16..<ciphertext.count),
                          key: derived.prefix(32), iv: derived.suffix(16))
    }

    // MARK: - Desbloqueo en el servidor

    /// Lo que recibe `argos-secret unlock` por stdin (nunca por argumentos).
    static func unlockPayload(keys: VaultKeys, expiresAt: Int) -> Data {
        let pads = keys.macPads
        let text = "key=\(keys.encryptionPassword)\nkeyid=\(keys.keyID)\n"
            + "ipad=\(pads.inner.base64EncodedString())\nopad=\(pads.outer.base64EncodedString())\n"
            + "expires=\(expiresAt)\nend\n"
        return Data(text.utf8)
    }

    // MARK: - Aprobaciones

    /// Firma de una concesión (`argos-secret grant`): HMAC de
    /// `argos-vault-grant\nNOMBRE\nCADUCIDAD\nUSOS\n`. Sin la clave no se puede falsificar.
    static func grantSignature(keys: VaultKeys, name: String, expiresAt: Int, uses: VaultGrantUses) -> String {
        let message = Data("argos-vault-grant\n\(name)\n\(expiresAt)\n\(uses.rawValue)\n".utf8)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: keys.macKey))).hexString
    }

    // MARK: - Frase maestra

    static func passphraseKey(_ passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        SymmetricKey(data: try pbkdf2(password: Data(passphrase.precomposedStringWithCanonicalMapping.utf8),
                                      salt: salt, iterations: iterations, length: 32))
    }

    /// Clave maestra envuelta (AES-GCM, formato combinado nonce|cifrado|etiqueta).
    static func wrap(master: Data, with key: SymmetricKey) throws -> Data {
        guard let combined = try AES.GCM.seal(master, using: key).combined else { throw VaultCryptoError.cipherFailed }
        return combined
    }

    /// `nil` si la frase no es la correcta (o la cabecera está dañada).
    static func unwrap(_ wrapped: Data, with key: SymmetricKey) -> Data? {
        guard let box = try? AES.GCM.SealedBox(combined: wrapped),
              let master = try? AES.GCM.open(box, using: key),
              master.count == masterKeyLength
        else { return nil }
        return master
    }

    // MARK: - Primitivas

    static func pbkdf2(password: Data, salt: Data, iterations: UInt32, length: Int) throws -> Data {
        var derived = [UInt8](repeating: 0, count: length)
        let status = password.withUnsafeBytes { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                    saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                    &derived, length
                )
            }
        }
        guard status == kCCSuccess else { throw VaultCryptoError.keyDerivationFailed }
        return Data(derived)
    }

    static func aesCBC(encrypt: Bool, data: Data, key: Data, iv: Data) throws -> Data {
        var output = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var written = 0
        let capacity = output.count
        let status = data.withUnsafeBytes { dataBytes in
            key.withUnsafeBytes { keyBytes in
                iv.withUnsafeBytes { ivBytes in
                    CCCrypt(
                        CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        keyBytes.baseAddress, key.count, ivBytes.baseAddress,
                        dataBytes.baseAddress, data.count,
                        &output, capacity, &written
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw encrypt ? VaultCryptoError.cipherFailed : VaultCryptoError.integrity }
        return Data(output.prefix(written))
    }
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }

    init?(hexString: String) {
        guard hexString.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hexString.count / 2)
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
