//
//  SecretRequest.swift
//  ArgosCore
//
//  Lo que la sección `secrets` del sondeo trae del servidor (formato compartido con Android,
//  golden `secret-poll-parse`). Todo es NO CONFIABLE: se valida campo a campo y lo que no
//  cuadra se descarta. Nunca hay valores: solo nombres, destinos y metadatos.
//
//      now <epoch del servidor>
//      R<TAB><id><TAB>clave=valor        líneas de una petición (`req/<id>.req`)
//      B<TAB><id><TAB>clave=valor        líneas de un buzón de `save` (`box/<id>.meta`)
//      P<TAB><nombre><TAB><proyecto><TAB><destino><TAB><desde><TAB><presente: 1|0|-><TAB><origen en la bóveda>
//

import Foundation

/// Qué pide Claude.
enum SecretRequestOperation: String, Sendable, Hashable {
    /// Escribir un secreto de la bóveda en un destino.
    case request
    /// Ejecutar una orden con secretos en su entorno.
    case exec
    /// Generar uno nuevo en el dispositivo (y, si hay destino, escribirlo).
    case generate
}

struct SecretRequest: Identifiable, Hashable, Sendable {
    let id: String
    let operation: SecretRequestOperation
    let names: [String]
    /// `--into` tal cual (validado al resolverlo contra el proyecto); vacío en `generate` sin destino.
    let into: String
    let reason: String
    /// Carpeta donde se pidió (la lógica, `$PWD`, si apunta al mismo sitio que `pwd -P`).
    let workingDirectory: String
    /// La misma carpeta sin enlaces (`pwd -P`); `nil` en peticiones de versiones sin ella.
    var physicalDirectory: String? = nil
    let home: String
    let createdAt: Int
    /// Orden de `exec` (resumen, máx. 300 caracteres).
    let command: String
    /// Longitud de `generate`.
    let length: Int

    var name: String { names.first ?? "" }
}

/// Un valor que Claude dejó en el buzón con `argos-secret save` (pendiente de recoger).
struct SecretMailboxEntry: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let reason: String
    let workingDirectory: String
    var physicalDirectory: String? = nil
    let createdAt: Int
    /// `--raw`: no quitar el salto de línea final.
    let raw: Bool
}

/// Dónde está escrito un secreto (inventario del servidor, `placements.tsv`).
struct SecretPlacement: Hashable, Sendable, Identifiable {
    let name: String
    /// Raíz del proyecto (absoluta).
    let project: String
    let destination: SecretDestination
    let since: Int
    /// ¿Sigue ahí? `nil` = no se puede saber (tmux, gh, exec).
    let present: Bool?
    /// Elemento de la bóveda que se escribió (para rotar y revocar).
    let origin: String

    var id: String { "\(name)\u{0}\(project)\u{0}\(destination.canonical)" }
}

struct SecretPollReading: Equatable, Sendable {
    var serverNow: Int?
    var requests: [SecretRequest] = []
    var mailbox: [SecretMailboxEntry] = []
    var placements: [SecretPlacement] = []
}

enum SecretPollParser {

    static let maxNames = 8
    static let textLimit = 300

    static func parse(_ lines: [String]) -> SecretPollReading {
        var reading = SecretPollReading()
        var requestFields: [(id: String, fields: [String: String])] = []
        var boxFields: [(id: String, fields: [String: String])] = []
        for line in lines {
            if line.hasPrefix("now ") {
                reading.serverNow = Int(line.dropFirst(4).trimmingCharacters(in: .whitespaces))
                continue
            }
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            switch parts.first {
            case "R" where parts.count == 3:
                append(parts, to: &requestFields)
            case "B" where parts.count == 3:
                append(parts, to: &boxFields)
            case "P" where parts.count == 7:
                if let placement = placement(parts) { reading.placements.append(placement) }
            default:
                continue
            }
        }
        reading.requests = requestFields.compactMap { request(id: $0.id, $0.fields) }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        reading.mailbox = boxFields.compactMap { mailbox(id: $0.id, $0.fields) }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        return reading
    }

    private static func append(_ parts: [String], to list: inout [(id: String, fields: [String: String])]) {
        let id = parts[1]
        guard SecretRequestID.isValid(id), let equals = parts[2].firstIndex(of: "=") else { return }
        let key = String(parts[2][..<equals])
        let value = String(parts[2][parts[2].index(after: equals)...])
        if let index = list.firstIndex(where: { $0.id == id }) {
            if list[index].fields[key] == nil { list[index].fields[key] = value }
        } else {
            list.append((id, [key: value]))
        }
    }

    private static func request(id: String, _ fields: [String: String]) -> SecretRequest? {
        guard fields["v"] == "1",
              let operation = fields["op"].flatMap(SecretRequestOperation.init(rawValue:)),
              let names = names(fields["names"]),
              let directory = absolutePath(fields["project"]),
              let home = absolutePath(fields["home"]),
              let created = fields["created"].flatMap({ Int($0) })
        else { return nil }
        let into = fields["into"] ?? ""
        switch operation {
        case .request:
            guard names.count == 1, !into.isEmpty, into != "exec" else { return nil }
        case .exec:
            guard into == "exec", !(fields["cmd"] ?? "").isEmpty else { return nil }
        case .generate:
            guard names.count == 1, into != "exec" else { return nil }
        }
        var length = 0
        if operation == .generate {
            guard let value = fields["length"].flatMap({ Int($0) }), SecretGenerator.lengthRange.contains(value) else { return nil }
            length = value
        }
        return SecretRequest(
            id: id, operation: operation, names: names, into: into,
            reason: text(fields["reason"]), workingDirectory: directory, physicalDirectory: absolutePath(fields["physical"]),
            home: home, createdAt: created, command: text(fields["cmd"]), length: length
        )
    }

    private static func mailbox(id: String, _ fields: [String: String]) -> SecretMailboxEntry? {
        guard fields["v"] == "1", fields["op"] == "save",
              let names = names(fields["names"]), names.count == 1,
              let directory = absolutePath(fields["project"]),
              let created = fields["created"].flatMap({ Int($0) })
        else { return nil }
        return SecretMailboxEntry(
            id: id, name: names[0], reason: text(fields["reason"]), workingDirectory: directory,
            physicalDirectory: absolutePath(fields["physical"]), createdAt: created, raw: fields["raw"] == "1"
        )
    }

    private static func placement(_ parts: [String]) -> SecretPlacement? {
        guard SecretName.isValid(parts[1]), let project = absolutePath(parts[2]),
              case .success(let destination) = SecretDestination.parse(parts[3]),
              parts[3] == destination.canonical,
              let since = Int(parts[4])
        else { return nil }
        let present: Bool? = parts[5] == "1" ? true : (parts[5] == "0" ? false : nil)
        let origin = SecretName.isValid(parts[6]) ? parts[6] : parts[1]
        return SecretPlacement(name: parts[1], project: project, destination: destination, since: since, present: present, origin: origin)
    }

    private static func names(_ text: String?) -> [String]? {
        guard let text else { return nil }
        let names = text.split(separator: " ").map(String.init)
        guard !names.isEmpty, names.count <= maxNames, names.allSatisfy(SecretName.isValid), Set(names).count == names.count else { return nil }
        return names
    }

    private static func absolutePath(_ text: String?) -> String? {
        guard let text, text.hasPrefix("/"), text.utf8.count <= 1024,
              !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        return text
    }

    private static func text(_ value: String?) -> String {
        let cleaned = (value ?? "").unicodeScalars.map { scalar -> Character in
            scalar.value < 0x20 || scalar.value == 0x7F ? " " : Character(scalar)
        }
        return String(String(cleaned).trimmingCharacters(in: .whitespaces).prefix(textLimit))
    }

    /// Texto canónico (para el golden y los tests de paridad con Kotlin).
    static func canonical(_ reading: SecretPollReading) -> String {
        var lines = ["now \(reading.serverNow.map(String.init) ?? "-")"]
        for request in reading.requests {
            lines.append([
                "R", request.id, request.operation.rawValue, request.names.joined(separator: ","), request.into,
                request.reason, request.workingDirectory, request.home, String(request.createdAt), request.command, String(request.length),
            ].joined(separator: "|"))
        }
        for entry in reading.mailbox {
            lines.append(["B", entry.id, entry.name, entry.reason, entry.workingDirectory, String(entry.createdAt), entry.raw ? "raw" : "trim"].joined(separator: "|"))
        }
        for placement in reading.placements {
            let present = placement.present.map { $0 ? "1" : "0" } ?? "-"
            lines.append([
                "P", placement.name, placement.project, placement.destination.canonical, String(placement.since), present, placement.origin,
            ].joined(separator: "|"))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
