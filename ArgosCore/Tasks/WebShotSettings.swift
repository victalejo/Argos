//
//  WebShotSettings.swift
//  ArgosCore
//
//  Capturas de la web tras cada encargo (lógica pura): la configuración por proyecto que la
//  app guarda en `~/.config/argos/shots/<proyecto>` y la valida el despachador otra vez (ver
//  `WebShotScript`). Apagado por defecto. Solo se captura `localhost`: las rutas fijas son
//  rutas, sin esquema ni host, con un patrón seguro.
//

import Foundation

struct WebShotSettings: Equatable, Sendable {

    static let formatVersion = 1
    /// Rutas fijas además de la raíz.
    static let maxRoutes = 5
    static let maxRouteLength = 200
    static let portRange = 1...65535

    var enabled = false
    /// Puerto fijado a mano; `nil`: el que escuche en localhost desde la carpeta del proyecto.
    var port: Int?
    /// Rutas además de la raíz (`/login`, `/dashboard`…), ya validadas.
    var routes: [String] = []
    /// Versión del archivo leído (una más nueva no se pisa).
    private(set) var version = WebShotSettings.formatVersion

    var isNewerFormat: Bool { version > Self.formatVersion }

    init(enabled: Bool = false, port: Int? = nil, routes: [String] = []) {
        self.enabled = enabled
        self.port = port.flatMap { Self.portRange.contains($0) ? $0 : nil }
        self.routes = Self.cleanRoutes(routes)
    }

    /// Lee el archivo del servidor (no es de fiar: lo inválido se descarta).
    init(configText: String) {
        var values: [String: String] = [:]
        var routes: [String] = []
        for line in configText.split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            if key == "route" { routes.append(value) } else if values[key] == nil { values[key] = value }
        }
        self.init(enabled: values["enabled"] == "1", port: values["port"].flatMap(Int.init), routes: routes)
        version = values["v"].flatMap(Int.init) ?? Self.formatVersion
    }

    var configText: String {
        var lines = ["v=\(Self.formatVersion)", "enabled=\(enabled ? 1 : 0)"]
        if let port { lines.append("port=\(port)") }
        lines += routes.map { "route=\($0)" }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Rutas válidas, sin repetir y sin la raíz (que siempre se captura), como mucho `maxRoutes`.
    static func cleanRoutes(_ routes: [String]) -> [String] {
        var seen: Set<String> = ["/"]
        var result: [String] = []
        for route in routes where isValidRoute(route) && !seen.contains(route) {
            seen.insert(route)
            result.append(route)
            if result.count == maxRoutes { break }
        }
        return result
    }

    /// Una ruta del propio servidor: empieza por `/` (no `//`, que sería otro host), sin
    /// `..`, espacios, `#`, `@`, `\` ni `:`; solo letras y números ASCII y `/._~-%?=&+,`.
    static func isValidRoute(_ route: String) -> Bool {
        guard route.hasPrefix("/"), !route.hasPrefix("//"), route.count <= maxRouteLength,
              !route.contains("..")
        else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789/._~-%?=&+,")
        return route.unicodeScalars.allSatisfy(allowed.contains)
    }

    /// Texto del formulario (una ruta por línea o separadas por comas o espacios) → rutas
    /// válidas y las que no lo son (para avisar).
    static func parseRoutes(_ text: String) -> (valid: [String], invalid: [String]) {
        let items = text.split { $0.isNewline || $0 == "," || $0 == " " }.map(String.init).filter { !$0.isEmpty }
        let invalid = items.filter { !isValidRoute($0) }
        return (cleanRoutes(items), invalid)
    }
}

/// Un puerto en escucha en el servidor con la carpeta de su proceso (de `WebShotScript.readCommand`).
struct WebShotPortCandidate: Equatable, Hashable, Sendable, Identifiable {
    let port: Int
    /// Carpeta de trabajo del proceso; `nil` si no se pudo ver (proceso de otro usuario).
    let directory: String?

    var id: Int { port }

    /// `3000 /home/v/app` o `3000` (línea de `shots_ports`).
    init?(line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let space = trimmed.firstIndex(of: " ")
        let portText = space.map { String(trimmed[..<$0]) } ?? trimmed
        guard let port = Int(portText), WebShotSettings.portRange.contains(port) else { return nil }
        self.port = port
        let rest = space.map { String(trimmed[trimmed.index(after: $0)...]).trimmingCharacters(in: .whitespaces) } ?? ""
        directory = rest.hasPrefix("/") ? String(rest.prefix(1024)) : nil
    }

    init(port: Int, directory: String?) {
        self.port = port
        self.directory = directory
    }
}

enum WebShotPortPicker {

    /// El puerto que se capturaría: el fijado si está en escucha; si no hay fijado, el más
    /// bajo cuyo proceso trabaja dentro de la carpeta del proyecto (la misma regla que
    /// `shots_port` en el despachador).
    static func pick(_ candidates: [WebShotPortCandidate], projectPath: String, fixed: Int?) -> Int? {
        if let fixed { return candidates.contains { $0.port == fixed } ? fixed : nil }
        return projectCandidates(candidates, projectPath: projectPath).first?.port
    }

    /// Puertos del proyecto, de menor a mayor.
    static func projectCandidates(_ candidates: [WebShotPortCandidate], projectPath: String) -> [WebShotPortCandidate] {
        let root = normalized(projectPath)
        return candidates
            .filter { candidate in
                guard let dir = candidate.directory.map(normalized) else { return false }
                return dir == root || dir.hasPrefix(root + "/")
            }
            .sorted { $0.port < $1.port }
    }

    private static func normalized(_ path: String) -> String {
        var path = path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
