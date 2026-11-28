//
//  SecretLeakScanner.swift
//  ArgosCore
//
//  Buscar fugas SIN que el valor viaje (lógica pura). De cada secreto se guarda en la bóveda
//  un conjunto de huellas HMAC-SHA256 (clave local de la bóveda): del valor entero y de sus
//  trozos largos y de aspecto aleatorio (la clave privada dentro de un JSON, p. ej.). Para
//  revisar un texto que llega del servidor (diff de git, historial del terminal) se trocea
//  igual, se calcula la huella de cada trozo EN EL DISPOSITIVO y se compara. El servidor
//  nunca recibe ni el valor ni las huellas.
//

import CryptoKit
import Foundation

enum SecretLeakScanner {

    /// Trozos más cortos no se comparan (demasiados falsos positivos).
    static let minimumTokenLength = 8
    /// Trozos de un valor que también se vigilan sueltos.
    static let minimumPieceLength = 24

    static func fingerprint(_ text: Substring, key: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key))
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    /// Huellas que se guardan de un valor.
    static func fingerprints(of value: String, key: Data) -> [String] {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        var pieces: Set<Substring> = trimmed.utf8.count >= minimumTokenLength ? [Substring(trimmed)] : []
        for piece in tokens(in: trimmed) where piece.utf8.count >= minimumPieceLength && looksRandom(piece) {
            pieces.insert(piece)
        }
        return pieces.map { fingerprint($0, key: key) }.sorted()
    }

    /// Nombres de los secretos (huella → nombre) que aparecen en `text`.
    static func leakedNames(in text: String, fingerprints: [String: String], key: Data) -> Set<String> {
        guard !fingerprints.isEmpty else { return [] }
        var found: Set<String> = []
        var seen: Set<Substring> = []
        for candidate in candidates(in: text) where seen.insert(candidate).inserted {
            if let name = fingerprints[fingerprint(candidate, key: key)] { found.insert(name) }
        }
        return found
    }

    /// Trozos a comparar: cada línea (sin el `+`/`-` de un diff), lo que va tras el primer
    /// `=` o `:`, y cada token entre separadores.
    static func candidates(in text: String) -> [Substring] {
        var result: [Substring] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine
            if let first = line.first, first == "+" || first == "-" { line = line.dropFirst() }
            let trimmed = trim(line)
            if trimmed.utf8.count >= minimumTokenLength { result.append(trimmed) }
            if let separator = trimmed.firstIndex(where: { $0 == "=" || $0 == ":" }) {
                let value = trimQuotes(trim(trimmed[trimmed.index(after: separator)...]))
                if value.utf8.count >= minimumTokenLength { result.append(value) }
            }
            result += tokens(in: trimmed).filter { $0.utf8.count >= minimumTokenLength }
        }
        return result
    }

    static func tokens<S: StringProtocol>(in text: S) -> [Substring] where S.SubSequence == Substring {
        text.split { separators.contains($0) }
    }

    private static let separators: Set<Character> = [
        " ", "\t", "\r", "\n", "\"", "'", "`", "=", ",", ";", "(", ")", "[", "]", "{", "}", "<", ">", "|",
    ]

    private static func trim(_ text: Substring) -> Substring {
        let start = text.firstIndex { !$0.isWhitespace } ?? text.endIndex
        let end = text.lastIndex { !$0.isWhitespace }.map(text.index(after:)) ?? start
        return start < end ? text[start..<end] : text[start..<start]
    }

    private static func trimQuotes(_ text: Substring) -> Substring {
        guard text.count >= 2, let first = text.first, let last = text.last, first == last, first == "\"" || first == "'" else { return text }
        return text.dropFirst().dropLast()
    }

    /// Mezcla de clases (letras y dígitos o símbolos): descarta palabras normales largas.
    private static func looksRandom(_ text: Substring) -> Bool {
        let hasLetter = text.contains { $0.isLetter }
        let hasDigit = text.contains { $0.isNumber }
        return hasLetter && hasDigit
    }
}

/// Un aviso de posible fuga.
struct SecretLeak: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        /// El valor está en git (cambios preparados o commits recientes).
        case inGit
        /// El archivo con el secreto no está en .gitignore.
        case notIgnored
        /// El archivo con el secreto está bajo seguimiento de git.
        case tracked
        /// El valor salió por el terminal de la sesión.
        case inTerminal
    }

    let serverID: UUID
    let projectRoot: String
    let name: String
    let kind: Kind
    /// Ruta o detalle (sin valores).
    let detail: String

    var id: String { "\(serverID)|\(projectRoot)|\(name)|\(kind.rawValue)|\(detail)" }

    var message: String {
        switch kind {
        case .inGit: return String(localized: "\(name) aparece en git (cambios preparados o commits recientes). Rótalo y limpia el historial.")
        case .notIgnored: return String(localized: "\(detail) tiene \(name) y no está en .gitignore.")
        case .tracked: return String(localized: "\(detail) tiene \(name) y git lo sigue: se subiría con el próximo push.")
        case .inTerminal: return String(localized: "\(name) salió por el terminal de la sesión. Rótalo si alguien más lo vio.")
        }
    }
}
