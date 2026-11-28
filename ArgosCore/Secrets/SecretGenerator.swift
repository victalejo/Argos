//
//  SecretGenerator.swift
//  ArgosCore
//
//  Secretos fuertes generados EN EL DISPOSITIVO (`SecRandomCopyBytes`): ni el servidor, ni
//  Claude, ni el usuario los ven; se guardan en la bóveda y se inyectan. Muestreo por
//  rechazo: cada carácter es uniforme en el alfabeto (sin sesgo de módulo).
//

import Foundation
import Security

enum SecretGenerator {

    static let lengthRange = 16...256
    static let defaultLength = 48

    enum Alphabet: String, CaseIterable, Sendable {
        /// Letras y números (sirve en URLs, .env y la mayoría de servicios).
        case alphanumeric
        /// Con símbolos seguros para .env y URLs (`-_.~`).
        case urlSafe
        /// Hexadecimal en minúsculas.
        case hex

        var characters: [Character] {
            let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
            switch self {
            case .alphanumeric: return letters
            case .urlSafe: return letters + Array("-_.~")
            case .hex: return Array("0123456789abcdef")
            }
        }

        var label: String {
            switch self {
            case .alphanumeric: return String(localized: "Letras y números")
            case .urlSafe: return String(localized: "Letras, números y -_.~")
            case .hex: return String(localized: "Hexadecimal")
            }
        }
    }

    struct RandomFailure: Error {}

    /// Fuente de bytes (sustituible en tests).
    typealias RandomSource = (Int) throws -> [UInt8]

    static let systemRandom: RandomSource = { count in
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw RandomFailure() }
        return bytes
    }

    static func generate(length: Int, alphabet: Alphabet = .alphanumeric, random: RandomSource = systemRandom) throws -> String {
        let length = min(max(length, lengthRange.lowerBound), lengthRange.upperBound)
        let characters = alphabet.characters
        // Mayor múltiplo del tamaño del alfabeto que cabe en un byte: lo demás se descarta.
        let limit = UInt8(256 / characters.count * characters.count - 1)
        var result = ""
        while result.count < length {
            for byte in try random(length * 2) where byte <= limit {
                result.append(characters[Int(byte) % characters.count])
                if result.count == length { break }
            }
        }
        return result
    }

    /// Bits de entropía de un secreto así generado.
    static func entropyBits(length: Int, alphabet: Alphabet) -> Double {
        Double(length) * log2(Double(alphabet.characters.count))
    }
}
