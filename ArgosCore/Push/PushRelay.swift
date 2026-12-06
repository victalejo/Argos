//
//  PushRelay.swift
//  ArgosCore
//
//  Relay de avisos push (lógica pura): validar la dirección del relay, interpretar su
//  respuesta de registro y mantener `push.conf` del servidor (una línea por dispositivo).
//

import Foundation

/// Lo que el relay entrega al registrar un dispositivo (se guarda en el Llavero del iPhone).
struct PushRelayCredentials: Codable, Equatable, Sendable {
    let relayURL: URL
    let deviceID: String
    let secret: String
    /// Mandar al relay el nombre del proyecto (si no, solo «Un agente te necesita»).
    var includesProjectName: Bool = true

    /// Línea de `push.conf` de este dispositivo.
    var confLine: String {
        var line = "\(relayURL.absoluteString)\t\(deviceID).\(secret)"
        if !includesProjectName { line += "\tnames=0" }
        return line
    }
}

enum PushRelayError: LocalizedError, Equatable {
    case invalidURL
    case insecureURL
    case rejected(Int)
    case badResponse
    case notAllowed

    var errorDescription: String? {
        switch self {
        case .invalidURL: return String(localized: "La dirección del relay no es válida.")
        case .insecureURL: return String(localized: "El relay debe usar https.")
        case .rejected(let code): return String(localized: "El relay rechazó el registro (código \(String(code))). Revisa la dirección y el token de registro.")
        case .badResponse: return String(localized: "El relay respondió algo inesperado.")
        case .notAllowed: return String(localized: "Las notificaciones no están permitidas para Argos en este dispositivo.")
        }
    }
}

enum PushRelayRules {

    /// Dirección del relay: solo https, con servidor, sin usuario, consulta ni fragmento, y
    /// sin barra final. Solo caracteres que el script del servidor acepta.
    static func validatedURL(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased() else {
            throw PushRelayError.invalidURL
        }
        guard scheme == "https" else { throw PushRelayError.insecureURL }
        guard let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil
        else { throw PushRelayError.invalidURL }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        let port = components.port.map { ":\($0)" } ?? ""
        let canonical = "https://\(host.lowercased())\(port)\(path)"
        guard canonical.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ":/._-".contains($0)) }),
              let url = URL(string: canonical)
        else { throw PushRelayError.invalidURL }
        return url
    }

    /// `{id, secret}` de `POST /v1/register`.
    static func parseRegistration(_ data: Data, relayURL: URL) throws -> PushRelayCredentials {
        struct Response: Decodable { let id: String; let secret: String }
        guard let response = try? JSONDecoder().decode(Response.self, from: data),
              isSafeToken(response.id), isSafeToken(response.secret)
        else { throw PushRelayError.badResponse }
        return PushRelayCredentials(relayURL: relayURL, deviceID: response.id, secret: response.secret)
    }

    static func isSafeToken(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 128 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }
    }

    static func registerBody(deviceToken: Data, sandbox: Bool) throws -> Data {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        return try JSONSerialization.data(withJSONObject: ["token": hex, "env": sandbox ? "sandbox" : "production"])
    }

    // MARK: - push.conf del servidor

    private static func deviceID(ofLine line: Substring) -> String? {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count >= 2 else { return nil }
        return fields[1].split(separator: ".", maxSplits: 1).first.map(String.init)
    }

    /// `conf` con la línea de `credentials` (sustituye la del mismo dispositivo). Conserva
    /// las líneas de otros dispositivos y todo lo que no entiende.
    static func addingDevice(_ credentials: PushRelayCredentials, to conf: String) -> String {
        let kept = removingLines(deviceID: credentials.deviceID, from: conf)
        return (kept + [credentials.confLine]).joined(separator: "\n") + "\n"
    }

    /// `conf` sin la línea de ese dispositivo; `nil` si no queda ninguna (se puede borrar).
    static func removingDevice(_ deviceID: String, from conf: String) -> String? {
        let kept = removingLines(deviceID: deviceID, from: conf).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return kept.isEmpty ? nil : kept.joined(separator: "\n") + "\n"
    }

    static func containsDevice(_ deviceID: String, in conf: String) -> Bool {
        conf.split(separator: "\n", omittingEmptySubsequences: true).contains { self.deviceID(ofLine: $0) == deviceID }
    }

    private static func removingLines(deviceID: String, from conf: String) -> [String] {
        conf.split(separator: "\n", omittingEmptySubsequences: true)
            .filter { self.deviceID(ofLine: $0) != deviceID }
            .map(String.init)
    }
}
