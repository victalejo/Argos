//
//  VaultModel.swift
//  ArgosCore
//
//  Datos de la bóveda en el servidor (lógica pura):
//
//   - `VaultHeader`: `~/.config/argos/vault/vault.json`, la clave maestra envuelta con la
//     frase maestra. Solo lo leen las apps. Conserva las claves que no conoce.
//   - `VaultSecretMeta`: `secrets/<NOMBRE>/meta`, líneas `clave=valor` que también lee
//     el script en sh (alcance, proyectos, aprobación). Conserva las líneas que no conoce.
//   - `VaultSecretName`: nombres válidos (los mismos que acepta el script).
//

import CryptoKit
import Foundation

enum VaultSecretName {
    static let maxLength = 64

    /// Letra inicial y luego letras, dígitos o `_` (ASCII), hasta 64. Sirve de nombre de
    /// carpeta y de marcador `{{secret:NOMBRE}}`.
    static func isValid(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, name.unicodeScalars.count <= maxLength,
              first.isASCII, CharacterSet.letters.contains(first)
        else { return false }
        return name.unicodeScalars.allSatisfy { $0.isASCII && ($0 == "_" || CharacterSet.alphanumerics.contains($0)) }
    }
}

/// Alcance de un secreto: todos los proyectos del servidor o una lista de carpetas.
enum VaultScope: Equatable, Sendable {
    case global
    case projects([String])
}

struct VaultSecretMeta: Equatable, Sendable {
    static let header = "# argos-vault-meta 1"
    private static let knownKeys: Set<String> = ["scope", "project", "approval", "created_by", "created_at", "updated_at", "description", "office"]

    var scope: VaultScope
    var requiresApproval: Bool
    /// `user` (desde una app) o `cli` (generado en el servidor, p. ej. por un agente).
    var createdBy: String
    var createdAt: Int
    var updatedAt: Int
    var description: String
    /// Secreto de la oficina (Argos 3.0): solo una bóveda con todos sus secretos de oficina
    /// admite el desbloqueo largo (`VaultLongUnlock`). Clave aditiva `office=1`.
    var isOffice = false
    /// Líneas que esta versión no entiende (se conservan al reescribir).
    var unknownLines: [String] = []

    init(scope: VaultScope, requiresApproval: Bool = false, createdBy: String = "user",
         createdAt: Int, updatedAt: Int? = nil, description: String = "") {
        self.scope = scope
        self.requiresApproval = requiresApproval
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.description = description
    }

    /// ¿Se puede escribir sin romper el formato de líneas? (sin saltos de línea; con
    /// alcance por proyectos, al menos uno y todos no vacíos).
    var isWritable: Bool {
        let fields = [createdBy, description] + projectPaths
        guard fields.allSatisfy({ !$0.contains(where: \.isNewline) }) else { return false }
        if case .projects(let paths) = scope { return !paths.isEmpty && paths.allSatisfy { !$0.isEmpty } }
        return true
    }

    var projectPaths: [String] {
        if case .projects(let paths) = scope { return paths }
        return []
    }

    static func parse(_ text: String) -> VaultSecretMeta {
        var scopeValue = "project", projects: [String] = [], approval = false
        var createdBy = "", createdAt = 0, updatedAt = 0, description = ""
        var office = false
        var unknown: [String] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            guard line != header else { continue }
            guard let equals = line.firstIndex(of: "="), !line.hasPrefix("#") else { unknown.append(line); continue }
            let key = String(line[..<equals]), value = String(line[line.index(after: equals)...])
            switch key {
            case "scope": scopeValue = value
            case "project": projects.append(value)
            case "approval": approval = value == "1"
            case "created_by": createdBy = value
            case "created_at": createdAt = Int(value) ?? 0
            case "updated_at": updatedAt = Int(value) ?? 0
            case "description": description = value
            case "office": office = value == "1"
            default: unknown.append(line)
            }
        }
        var meta = VaultSecretMeta(
            scope: scopeValue == "global" ? .global : .projects(projects),
            requiresApproval: approval, createdBy: createdBy, createdAt: createdAt,
            updatedAt: updatedAt, description: description
        )
        meta.isOffice = office
        meta.unknownLines = unknown.filter { line in
            guard let equals = line.firstIndex(of: "=") else { return true }
            return !knownKeys.contains(String(line[..<equals]))
        }
        return meta
    }

    func serialized() -> String {
        var lines = [Self.header]
        switch scope {
        case .global: lines.append("scope=global")
        case .projects(let paths): lines.append("scope=project"); lines += paths.map { "project=\($0)" }
        }
        lines.append("approval=\(requiresApproval ? 1 : 0)")
        lines.append("created_by=\(createdBy)")
        lines.append("created_at=\(createdAt)")
        lines.append("updated_at=\(updatedAt)")
        if !description.isEmpty { lines.append("description=\(description)") }
        if isOffice { lines.append("office=1") }
        lines += unknownLines
        return lines.joined(separator: "\n") + "\n"
    }
}

struct VaultSecretSummary: Equatable, Sendable, Identifiable {
    let name: String
    var meta: VaultSecretMeta
    var id: String { name }

    /// Salida de `argos-secret dump`: `@@ NOMBRE`, sus líneas de meta, … y `@@end`.
    /// `nil` si la salida está cortada (sin `@@end`): no se confunde con una lista vacía.
    static func parseDump(_ output: String) -> [VaultSecretSummary]? {
        var result: [VaultSecretSummary] = []
        var current: String?
        var body: [String] = []
        func flush() {
            if let current, VaultSecretName.isValid(current) {
                result.append(VaultSecretSummary(name: current, meta: .parse(body.joined(separator: "\n"))))
            }
            body = []
        }
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line == "@@end" {
                flush()
                return result.sorted { $0.name < $1.name }
            } else if line.hasPrefix("@@ ") {
                flush()
                current = String(line.dropFirst(3))
            } else if current != nil {
                body.append(line)
            }
        }
        return nil
    }
}

/// Estado del desbloqueo en el servidor.
enum VaultLockState: Equatable, Sendable {
    case locked
    case unlocked(expiresAt: Int, keyID: String)

    /// Primera línea de `argos-secret status` (`nil` si no se reconoce).
    static func parse(_ output: String) -> VaultLockState? {
        for raw in output.split(separator: "\n") {
            let parts = raw.split(separator: " ").map(String.init)
            if parts.first == "ARGOS_VAULT_LOCKED" { return .locked }
            if parts.count == 3, parts[0] == "ARGOS_VAULT_UNLOCKED", let expires = Int(parts[1]) {
                return .unlocked(expiresAt: expires, keyID: parts[2])
            }
        }
        return nil
    }
}

/// Una línea de `audit.log`: momento, acción, secreto, resultado y carpeta.
struct VaultAuditEntry: Equatable, Sendable {
    let timestamp: Int
    let action: String
    let name: String
    let result: String
    let directory: String

    static func parse(_ output: String) -> [VaultAuditEntry] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5, let timestamp = Int(fields[0]) else { return nil }
            return VaultAuditEntry(timestamp: timestamp, action: fields[1], name: fields[2],
                                   result: fields[3], directory: fields[4...].joined(separator: "\t"))
        }
    }
}

/// `vault.json`: clave maestra envuelta con la frase maestra.
struct VaultHeader: Equatable, Sendable {
    static let format = "argos-vault"
    static let version = 1

    let keyID: String
    let iterations: UInt32
    let salt: Data
    let wrappedKey: Data
    let createdAt: Int
    /// Claves desconocidas del JSON original (se conservan al reescribir).
    var extra: [String: JSONValue] = [:]

    /// Crea la bóveda: clave maestra nueva envuelta con `passphrase`.
    static func create(passphrase: String, createdAt: Int,
                       iterations: UInt32 = VaultCrypto.passphraseIterations) throws -> (header: VaultHeader, master: Data) {
        let master = try VaultCrypto.newMasterKey()
        let header = try make(master: master, passphrase: passphrase, createdAt: createdAt, iterations: iterations)
        return (header, master)
    }

    static func make(master: Data, passphrase: String, createdAt: Int, iterations: UInt32) throws -> VaultHeader {
        let salt = try VaultCrypto.randomBytes(16)
        let key = try VaultCrypto.passphraseKey(passphrase, salt: salt, iterations: iterations)
        return VaultHeader(keyID: VaultKeys(master: master).keyID, iterations: iterations, salt: salt,
                           wrappedKey: try VaultCrypto.wrap(master: master, with: key), createdAt: createdAt)
    }

    /// Clave maestra, o `nil` si la frase no es la correcta.
    func unlock(passphrase: String) throws -> Data? {
        let key = try VaultCrypto.passphraseKey(passphrase, salt: salt, iterations: iterations)
        guard let master = VaultCrypto.unwrap(wrappedKey, with: key), VaultKeys(master: master).keyID == keyID else { return nil }
        return master
    }

    /// Misma clave maestra con otra frase (los secretos no se tocan).
    func changingPassphrase(master: Data, to passphrase: String) throws -> VaultHeader {
        var header = try Self.make(master: master, passphrase: passphrase, createdAt: createdAt, iterations: iterations)
        header.extra = extra
        return header
    }

    // MARK: JSON

    static func parse(_ text: String) throws -> VaultHeader? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let object = try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8)) else {
            throw VaultError.corruptHeader
        }
        guard case .string(let format)? = object["format"], format == Self.format,
              case .int(let version)? = object["version"]
        else { throw VaultError.corruptHeader }
        guard version <= Self.version else { throw VaultError.newerFormat }
        guard case .string(let keyID)? = object["keyId"],
              case .object(let kdf)? = object["kdf"],
              case .string("pbkdf2-sha256")? = kdf["name"],
              case .int(let iterations)? = kdf["iterations"], iterations >= 1, iterations <= 10_000_000,
              case .string(let salt64)? = kdf["salt"], let salt = Data(base64Encoded: salt64),
              case .string(let wrapped64)? = object["wrappedKey"], let wrapped = Data(base64Encoded: wrapped64)
        else { throw VaultError.corruptHeader }
        var createdAt = 0
        if case .int(let value)? = object["createdAt"] { createdAt = value }
        var header = VaultHeader(keyID: keyID, iterations: UInt32(iterations), salt: salt, wrappedKey: wrapped, createdAt: createdAt)
        header.extra = object.filter { !["format", "version", "keyId", "kdf", "wrappedKey", "createdAt"].contains($0.key) }
        return header
    }

    func serialized() throws -> String {
        var object = extra
        object["format"] = .string(Self.format)
        object["version"] = .int(Self.version)
        object["keyId"] = .string(keyID)
        object["kdf"] = .object([
            "name": .string("pbkdf2-sha256"),
            "iterations": .int(Int(iterations)),
            "salt": .string(salt.base64EncodedString()),
        ])
        object["wrappedKey"] = .string(wrappedKey.base64EncodedString())
        object["createdAt"] = .int(createdAt)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(object), as: UTF8.self) + "\n"
    }
}

/// Un agente pidió usar un secreto con aprobación (`requests/<id>`; llega con el sondeo).
struct VaultApprovalRequest: Equatable, Hashable, Sendable, Identifiable {
    /// `NOMBRE.<cksum de la carpeta>`: uno por secreto y carpeta.
    let id: String
    let name: String
    /// `exec`, `pipe` o `write`.
    let action: String
    let createdAt: Int
    /// Carpeta física desde la que se pidió.
    let directory: String

    /// Líneas `id<TAB>nombre<TAB>acción<TAB>epoch<TAB>carpeta` (ignora las mal formadas).
    static func parse(lines: [String]) -> [VaultApprovalRequest] {
        lines.compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5, let createdAt = Int(fields[3]), VaultSecretName.isValid(fields[1]),
                  fields[0].hasPrefix(fields[1] + "."),
                  fields[0].unicodeScalars.allSatisfy({ $0.isASCII && ($0 == "." || $0 == "_" || CharacterSet.alphanumerics.contains($0)) })
            else { return nil }
            return VaultApprovalRequest(id: fields[0], name: fields[1], action: fields[2], createdAt: createdAt,
                                        directory: fields[4...].joined(separator: "\t"))
        }
        .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// ¿Se pidió desde dentro de la carpeta del proyecto `projectPath` (`~/x` o absoluta)?
    func isInside(projectPath: String) -> Bool {
        let path = AgentFolderMatch.normalized(projectPath)
        if path.hasPrefix("~/") {
            let relative = "/" + path.dropFirst(2)
            return directory.hasSuffix(relative) || directory.contains(relative + "/")
        }
        return directory == path || directory.hasPrefix(path + "/")
    }
}

/// Cuánto dura una aprobación.
enum VaultGrantUses: String, Sendable, CaseIterable {
    /// Un solo uso (caduca a los 10 minutos si no se usa).
    case once
    /// Todos los usos durante un tiempo.
    case time

    static let onceValidity: TimeInterval = 600
}

/// Un proyecto que se puede elegir como alcance de un secreto.
struct VaultProjectChoice: Equatable, Hashable, Sendable, Identifiable {
    let name: String
    let path: String
    var id: String { path }

    /// Los proyectos del servidor sin repetir carpeta, por nombre.
    static func choices(from projects: [Project]) -> [VaultProjectChoice] {
        var seen = Set<String>()
        return projects
            .filter { seen.insert($0.path).inserted }
            .map { VaultProjectChoice(name: $0.name, path: $0.path) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
