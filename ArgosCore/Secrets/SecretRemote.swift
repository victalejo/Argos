//
//  SecretRemote.swift
//  ArgosCore
//
//  Operaciones de la app en el servidor (ver `SecretScripts.applyScript`). Cada una es un
//  comando corto con argumentos NO secretos; el valor, cuando lo hay, viaja por la entrada
//  estándar en una sola línea octal (`SecretWire`). Ni en `ps`, ni en el historial, ni en el
//  tmux visible, ni en los registros: `Log` solo anota la operación y su resultado.
//

import Foundation
@preconcurrency import Citadel
import NIOCore

/// Una operación con su entrada estándar (`nil` = sin entrada).
struct SecretRemoteOperation: Sendable {
    let arguments: [String]
    let stdinLine: String?
    /// Para los registros (nunca lleva valores).
    var label: String { arguments.first ?? "?" }

    var command: String { SecretScripts.command(arguments: arguments) }

    private static func token() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// Escribe `value` en `destination` (ya validado) del proyecto `root`.
    static func write(
        name: String, origin: String, value: String, destination: SecretDestination, root: String,
        session: String?, device: String
    ) -> Result<SecretRemoteOperation, SecretDeliveryError> {
        let device = SecretDevice.sanitized(device)
        switch destination {
        case .envFile(let path):
            guard case .success(let line) = EnvFileQuoting.line(name: name, value: value, style: .dotenv) else { return .failure(.unsupportedValue) }
            return .success(.init(arguments: ["env", name, root, path, device, token(), origin], stdinLine: SecretWire.octal(line)))
        case .systemd(let service):
            guard case .success(let line) = EnvFileQuoting.line(name: name, value: value, style: .systemd) else { return .failure(.unsupportedValue) }
            return .success(.init(arguments: ["systemd", name, root, service, device, token(), origin], stdinLine: SecretWire.octal(line)))
        case .file(let path):
            return .success(.init(arguments: ["file", name, root, path, device, token(), origin], stdinLine: SecretWire.octal(value)))
        case .tmux:
            guard let session else { return .failure(.noSession) }
            let line = TmuxEnvironmentQuoting.setLine(session: session, name: name, value: value) + "\n"
            return .success(.init(arguments: ["tmux", name, root, session, device, token(), origin], stdinLine: SecretWire.octal(line)))
        case .gitHub:
            return .success(.init(arguments: ["gh", name, root, "-", device, token(), origin], stdinLine: SecretWire.octal(value)))
        case .exec:
            return .failure(.unsupportedValue)
        }
    }

    /// Borra el secreto de `destination` y su entrada del inventario.
    static func remove(name: String, destination: SecretDestination, root: String, session: String?) -> SecretRemoteOperation {
        let argument: String
        switch destination {
        case .envFile(let path), .file(let path): argument = path
        case .systemd(let service): argument = service
        case .tmux: argument = session ?? ""
        case .gitHub, .exec: argument = "-"
        }
        let op: String
        switch destination {
        case .envFile: op = "unset-env"
        case .file: op = "unset-file"
        case .systemd: op = "unset-systemd"
        case .tmux: op = session == nil ? "forget" : "unset-tmux"
        case .gitHub: op = "unset-gh"
        case .exec: op = "forget"
        }
        let finalArgument = op == "forget" ? destination.canonical : argument
        return .init(arguments: [op, name, root, finalArgument, "-", token()], stdinLine: nil)
    }

    /// Entrega a `argos-secret exec`: `ok NOMBRE OCTAL…` o `denied motivo`.
    static func deliver(requestID: String, values: [(name: String, value: String)]) -> SecretRemoteOperation {
        let line = (["ok"] + values.flatMap { [$0.name, SecretWire.octal($0.value)] }).joined(separator: " ")
        return .init(arguments: ["deliver", requestID, "-", "-", "-", token()], stdinLine: line)
    }

    static func refuseExec(requestID: String, message: String) -> SecretRemoteOperation {
        .init(arguments: ["deliver", requestID, "-", "-", "-", token()], stdinLine: "denied " + SecretDevice.sanitized(message))
    }

    /// Respuesta a `request`/`generate` (la lee `argos-secret wait`).
    static func respond(requestID: String, outcome: String) -> SecretRemoteOperation {
        .init(arguments: ["respond", requestID, "-", outcome, "-", token()], stdinLine: nil)
    }

    static func dismiss(requestID: String) -> SecretRemoteOperation {
        .init(arguments: ["dismiss", requestID, "-", "-", "-", token()], stdinLine: nil)
    }

    static func readMailbox(id: String) -> SecretRemoteOperation {
        .init(arguments: ["box-read", id, "-", "-", "-", token()], stdinLine: nil)
    }

    static func shredMailbox(id: String) -> SecretRemoteOperation {
        .init(arguments: ["box-shred", id, "-", "-", "-", token()], stdinLine: nil)
    }

    static func addToGitignore(path: String, root: String) -> SecretRemoteOperation {
        .init(arguments: ["gitignore", "-", root, path, "-", token()], stdinLine: nil)
    }

    static func scanGit(root: String) -> SecretRemoteOperation {
        .init(arguments: ["scan", "-", root, "-", "-", token()], stdinLine: nil)
    }
}

enum SecretDevice {
    /// Nombre del dispositivo en el inventario (sin tabuladores ni saltos).
    static func sanitized(_ text: String) -> String {
        let cleaned = text.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? " " : String($0) }.joined()
        return String(cleaned.prefix(120))
    }
}

/// Estado de un archivo respecto a git tras escribirlo.
enum SecretGitState: String, Sendable, Equatable {
    case ignored, notIgnored = "notignored", noRepository = "norepo"
}

/// Lo que devuelve una operación.
struct SecretOperationResult: Equatable, Sendable {
    let status: String
    let detail: String
    var gitState: SecretGitState?
    var tracked: Bool?
    var hex: String?
    /// Texto de `scan` (diff de git).
    var scanText: String?

    var succeeded: Bool { status == "ok" }

    static let marker = "@@argos-secret:"

    static func parse(_ output: String) -> SecretOperationResult? {
        var status: (String, String)?
        var git: SecretGitState?
        var tracked: Bool?
        var hex: String?
        var scan: [Substring] = []
        var scanning = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix(marker) {
                let body = line.dropFirst(marker.count)
                let word = body.prefix { $0 != " " }
                let rest = body.dropFirst(word.count).drop { $0 == " " }
                switch word {
                case "status": scanning = false; status = (String(rest.prefix { $0 != " " }), String(rest.drop { $0 != " " }.dropFirst()))
                case "gitignore": git = SecretGitState(rawValue: String(rest))
                case "tracked": tracked = rest == "1"
                case "hex": hex = String(rest)
                case "scan": scanning = true
                default: break
                }
            } else if scanning {
                scan.append(line)
            }
        }
        guard let status else { return nil }
        return SecretOperationResult(
            status: status.0, detail: status.1, gitState: git, tracked: tracked, hex: hex,
            scanText: scan.isEmpty ? nil : scan.joined(separator: "\n")
        )
    }

    /// Valor de `box-read` (hexadecimal).
    var mailboxValue: Data? {
        guard let hex, hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    /// Error para el usuario (sin valores: el detalle es una ruta o un código).
    var failure: SecretDeliveryError? {
        succeeded ? nil : SecretDeliveryError(status: status, detail: detail)
    }
}

enum SecretDeliveryError: LocalizedError, Equatable {
    case notAProject
    case invalidDestination
    case unsupportedValue
    case noSession
    case rateLimited
    case locked
    case missingValue(String)
    case remote(status: String, detail: String)
    case noResponse

    init(status: String, detail: String) {
        self = .remote(status: status, detail: detail)
    }

    var errorDescription: String? {
        switch self {
        case .notAProject:
            return String(localized: "La carpeta no es (ni está dentro de) un proyecto de Argos en este servidor.")
        case .invalidDestination:
            return String(localized: "Destino no válido: debe quedar dentro del proyecto, sin «..» ni rutas absolutas.")
        case .unsupportedValue:
            return String(localized: "Ese valor no se puede escribir en ese destino (saltos de línea en systemd o caracteres nulos).")
        case .noSession:
            return String(localized: "El proyecto no tiene una sesión tmux abierta.")
        case .rateLimited:
            return String(localized: "Demasiadas peticiones de secretos de este servidor en la última hora.")
        case .locked:
            return String(localized: "Argos está bloqueado: desbloquéalo para entregar secretos.")
        case .missingValue(let name):
            return String(localized: "\(name) no está en la bóveda.")
        case .noResponse:
            return String(localized: "El servidor no respondió a la operación del secreto.")
        case .remote(let status, let detail):
            switch status {
            case "symlink": return String(localized: "\(detail) es (o pasa por) un enlace simbólico: Argos no escribe a través de enlaces.")
            case "notregular": return String(localized: "\(detail) no es un archivo normal (¿un FIFO o un dispositivo?): no se escribe.")
            case "nodir": return String(localized: "La carpeta \(detail) no existe en el proyecto.")
            case "noproject": return String(localized: "La carpeta del proyecto no existe en el servidor.")
            case "nosession": return String(localized: "La sesión tmux \(detail) no está abierta.")
            case "nogh": return String(localized: "GitHub CLI (gh) no está instalado en el servidor.")
            case "locked": return String(localized: "Otro dispositivo está escribiendo el mismo archivo. Vuelve a intentarlo.")
            case "gone": return String(localized: "La petición ya no existe (caducó o se canceló).")
            case "norepo": return String(localized: "El proyecto no es un repositorio git.")
            case "failed": return String(localized: "Falló en el servidor: \(detail)")
            default: return String(localized: "No se pudo completar (\(status)).")
            }
        }
    }
}

/// Quien ejecuta las operaciones (la conexión SSH en la app; un doble en los tests).
protocol SecretRemoteRunning: Sendable {
    func runSecretOperation(_ operation: SecretRemoteOperation) async throws -> SecretOperationResult
    /// Instala (idempotente) `argos-secret` y la skill.
    func installSecretTool() async throws
    /// Historial del terminal de una sesión (para buscar fugas en el dispositivo).
    func terminalText(session: String) async -> String?
}

/// Adaptador sobre el servicio SSH de un servidor.
struct SSHSecretRunner: SecretRemoteRunning {
    let service: any SSHServicing

    func runSecretOperation(_ operation: SecretRemoteOperation) async throws -> SecretOperationResult {
        let output = try await service.runSecretCommand(operation.command, stdinLine: operation.stdinLine)
        guard let result = SecretOperationResult.parse(output) else {
            Log.ssh.notice("Secreto: la operación \(operation.label, privacy: .public) no devolvió estado")
            throw SecretDeliveryError.noResponse
        }
        Log.ssh.notice("Secreto: \(operation.label, privacy: .public) → \(result.status, privacy: .public)")
        return result
    }

    func installSecretTool() async throws {
        _ = try await service.runSecretCommand(SecretScripts.installCommand, stdinLine: nil)
    }

    func terminalText(session: String) async -> String? {
        guard !session.isEmpty else { return nil }
        return try? await service.capturePaneText(session: session)
    }
}

extension SSHServicing {
    /// Por defecto (dobles de prueba): no hay servidor.
    func runSecretCommand(_ command: String, stdinLine: String?) async throws -> String {
        throw SecretDeliveryError.noResponse
    }
}

extension SSHService {

    /// Ejecuta `command` en la conexión compartida; si hay `stdinLine`, la escribe (con su
    /// salto) en la entrada estándar del proceso remoto y espera a que termine.
    func runSecretCommand(_ command: String, stdinLine: String?) async throws -> String {
        guard let stdinLine else { return try await run(command).stdout }
        return try await withSharedChannel { client in
            var stdout = ByteBuffer()
            do {
                try await client.withExec(command) { inbound, outbound in
                    try await outbound.write(ByteBuffer(string: stdinLine + "\n"))
                    for try await chunk in inbound {
                        if case .stdout(let buffer) = chunk { stdout.writeImmutableBuffer(buffer) }
                    }
                }
            } catch {
                // Un código de salida distinto de 0 llega como error: vale lo que se leyó.
                let text = String(buffer: stdout)
                if text.contains(SecretOperationResult.marker + "status") { return text }
                throw error
            }
            return String(buffer: stdout)
        }
    }
}
