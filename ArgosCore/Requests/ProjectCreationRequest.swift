//
//  ProjectCreationRequest.swift
//  ArgosCore
//
//  Solicitudes de Claude para CREAR UN PROYECTO en Argos (`argos project create` en el
//  servidor). Argos las muestra y SOLO crea la carpeta y el proyecto si el usuario acepta
//  (mismo trato que `argos-ports open`). Lógica pura.
//

import Foundation

struct ProjectCreationRequest: Identifiable, Hashable, Sendable {
    /// Nombre del archivo `.req` (solo `[A-Za-z0-9]`).
    let id: String
    let name: String
    let group: String?
    /// Ruta ABSOLUTA de la carpeta (el script la resuelve dentro del `HOME` del servidor).
    let path: String
    let initGit: Bool
    let ageSeconds: Int
}

enum ProjectCreationRequestRules {

    /// Una solicitud caduca a los 10 minutos (el script y Argos la ignoran).
    static let maxAge: Int = 600
    static let nameLimit = 60
    static let pathLimit = 1024

    /// Un archivo del servidor no es de fiar: el id va en una ruta, y el nombre y la ruta se
    /// validan aquí antes de mostrarse o de crear nada.
    static func isValidID(_ id: String) -> Bool {
        (1...40).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func isSafePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.count > 1, path.count <= pathLimit else { return false }
        guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: true).contains("..")
    }

    /// Primera línea numérica = hora del servidor; después
    /// `id<TAB>creada<TAB>git(0|1)<TAB>grupo<TAB>nombre<TAB>ruta`. Ignora lo inválido y lo
    /// caducado; las más antiguas primero.
    static func parse(lines: [String]) -> [ProjectCreationRequest] {
        var now: Int?
        var found: [(created: Int, request: ProjectCreationRequest)] = []
        for line in lines {
            if now == nil {
                if let value = Int(line.trimmingCharacters(in: .whitespaces)) { now = value }
                continue
            }
            let fields = line.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 6, let now, isValidID(fields[0]),
                  let created = Int(fields[1].trimmingCharacters(in: .whitespaces)),
                  now - created <= maxAge
            else { continue }
            let name = fields[4].trimmingCharacters(in: .whitespacesAndNewlines)
            let path = fields[5].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= nameLimit, isSafePath(path) else { continue }
            let group = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
            found.append((created, ProjectCreationRequest(
                id: fields[0], name: name, group: group.isEmpty ? nil : String(group.prefix(nameLimit)),
                path: path, initGit: fields[2] == "1", ageSeconds: max(0, now - created)
            )))
        }
        return found.sorted { $0.created < $1.created }.map(\.request)
    }

    /// Texto del aviso.
    static func message(for request: ProjectCreationRequest, serverName: String) -> String {
        var text = String(localized: "Se creará la carpeta \(request.path) en \(serverName) y se añadirá como proyecto.")
        if request.initGit { text += "\n" + String(localized: "También se iniciará un repositorio git.") }
        return text
    }

    static func title(for request: ProjectCreationRequest) -> String {
        String(localized: "Claude quiere crear el proyecto «\(request.name)»")
    }
}
