//
//  SecretDestination.swift
//  ArgosCore
//
//  Nombres de secretos y destinos donde Argos escribe su valor en el servidor (lógica
//  pura). Lo que llega del servidor (`argos secret request NAME --into …`) NO es de fiar:
//  puede venir de un prompt inyectado. Aquí se valida todo antes de mostrarlo o usarlo:
//   - nombres de variable de entorno (`[A-Za-z_][A-Za-z0-9_]*`, 128 como mucho);
//   - rutas RELATIVAS a la carpeta del proyecto, sin `..`, sin `.git`, sin caracteres raros;
//     el script remoto vuelve a comprobar con `pwd -P` que no hay enlaces en el camino;
//   - servicios systemd con nombre simple (su EnvironmentFile va en una ruta fija).
//

import Foundation

enum SecretName {
    static let maxLength = 128

    static func isValid(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= maxLength, let first = name.unicodeScalars.first else { return false }
        let head = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_")
        let tail = head.union(CharacterSet(charactersIn: "0123456789"))
        return head.contains(first) && name.unicodeScalars.allSatisfy { $0.isASCII && tail.contains($0) }
    }
}

/// Identificador de una petición o un buzón: lo genera el script (`<epoch>-<pid>-<azar>`).
enum SecretRequestID {
    static func isValid(_ id: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        return (8...64).contains(id.count) && id.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
            && !id.hasPrefix("-")
    }
}

/// Dónde se escribe un secreto.
enum SecretDestination: Hashable, Sendable {
    /// Línea `NOMBRE=valor` en un archivo tipo .env del proyecto (ruta relativa a su raíz).
    case envFile(String)
    /// Entorno de la sesión tmux del proyecto (`set-environment`, sin tocar disco).
    case tmux
    /// EnvironmentFile de un servicio systemd de usuario (ruta fija en `~/.config/argos`).
    case systemd(String)
    /// Secret de GitHub Actions del repositorio del proyecto.
    case gitHub
    /// Archivo de credenciales COMPLETO (el valor es el contenido) dentro del proyecto.
    case file(String)
    /// Solo en el entorno de un comando (`argos secret exec`): nunca en disco.
    case exec

    enum Kind: String, Sendable, CaseIterable {
        case envFile = "env", tmux, systemd, gitHub = "gh", file, exec
    }

    var kind: Kind {
        switch self {
        case .envFile: return .envFile
        case .tmux: return .tmux
        case .systemd: return .systemd
        case .gitHub: return .gitHub
        case .file: return .file
        case .exec: return .exec
        }
    }

    /// Forma canónica (la del protocolo y la de «recordar»): `env:.env`, `tmux`,
    /// `systemd:api.service`, `gh`, `file:config/sa.json`, `exec`.
    var canonical: String {
        switch self {
        case .envFile(let path): return "env:\(path)"
        case .tmux: return "tmux"
        case .systemd(let service): return "systemd:\(service)"
        case .gitHub: return "gh"
        case .file(let path): return "file:\(path)"
        case .exec: return "exec"
        }
    }

    /// Ruta dentro del proyecto (destinos de archivo).
    var projectPath: String? {
        switch self {
        case .envFile(let path), .file(let path): return path
        default: return nil
        }
    }

    /// ¿Escribe en disco del servidor?
    var touchesDisk: Bool {
        switch self {
        case .envFile, .systemd, .file: return true
        case .tmux, .gitHub, .exec: return false
        }
    }

    /// Texto para la aprobación y el inventario: el destino EXACTO.
    var displayText: String {
        switch self {
        case .envFile(let path): return String(localized: "Archivo \(path) del proyecto (línea de la variable)")
        case .tmux: return String(localized: "Entorno de la sesión tmux del proyecto")
        case .systemd(let service): return String(localized: "Servicio systemd \(service) (~/.config/argos/secrets/systemd)")
        case .gitHub: return String(localized: "Secret de GitHub Actions del repositorio")
        case .file(let path): return String(localized: "Archivo completo \(path) del proyecto")
        case .exec: return String(localized: "Solo en el entorno de un comando (sin disco)")
        }
    }

    // MARK: - Análisis

    enum ParseError: Error, Equatable {
        case unknownKind
        case invalidPath
        case invalidService
    }

    /// Interpreta `--into`. `base` es la subcarpeta del proyecto donde se pidió (relativa a
    /// su raíz, `""` en la raíz): las rutas se resuelven desde ahí y quedan relativas a la raíz.
    static func parse(_ text: String, base: String = "") -> Result<SecretDestination, ParseError> {
        let raw = text.trimmingCharacters(in: .whitespaces)
        let (kind, argument): (String, String?) = {
            guard let colon = raw.firstIndex(of: ":") else { return (raw, nil) }
            return (String(raw[..<colon]), String(raw[raw.index(after: colon)...]))
        }()
        switch kind {
        case "env":
            return SecretPath.resolve(argument ?? ".env", base: base).map(SecretDestination.envFile).mapError { _ in .invalidPath }
        case "file":
            guard let argument else { return .failure(.invalidPath) }
            return SecretPath.resolve(argument, base: base).map(SecretDestination.file).mapError { _ in .invalidPath }
        case "tmux" where argument == nil: return .success(.tmux)
        case "gh" where argument == nil: return .success(.gitHub)
        case "exec" where argument == nil: return .success(.exec)
        case "systemd":
            guard let service = argument.flatMap(SystemdServiceName.normalized) else { return .failure(.invalidService) }
            return .success(.systemd(service))
        default:
            return .failure(.unknownKind)
        }
    }
}

/// Rutas dentro del proyecto.
enum SecretPath {
    static let maxLength = 240

    struct Invalid: Error, Equatable {}

    /// Une `base` y `path` y normaliza (`./` fuera). Falla con `..`, rutas absolutas, `~`,
    /// componentes vacíos, `.git`, un guion inicial o caracteres fuera de `[A-Za-z0-9._@+-]`.
    static func resolve(_ path: String, base: String) -> Result<String, Invalid> {
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else { return .failure(Invalid()) }
        var components: [String] = []
        for part in (base.isEmpty ? [] : base.split(separator: "/", omittingEmptySubsequences: false))
            + path.split(separator: "/", omittingEmptySubsequences: false) {
            let component = String(part)
            if component == "." { continue }
            guard isSafeComponent(component) else { return .failure(Invalid()) }
            components.append(component)
        }
        let joined = components.joined(separator: "/")
        guard !components.isEmpty, joined.utf8.count <= maxLength else { return .failure(Invalid()) }
        return .success(joined)
    }

    static func isSafeComponent(_ component: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._@+-")
        return !component.isEmpty && component != ".." && component != "." && component.lowercased() != ".git"
            && !component.hasPrefix("-") && component.utf8.count <= 128
            && component.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
    }

    /// Subcarpeta de `cwd` respecto a `root` (ambas absolutas): `""` en la raíz, `nil` si
    /// `cwd` no está dentro de `root`.
    static func relative(cwd: String, root: String) -> String? {
        let cleanRoot = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
        if cwd == cleanRoot { return "" }
        let prefix = cleanRoot == "/" ? "/" : cleanRoot + "/"
        guard cwd.hasPrefix(prefix) else { return nil }
        let rest = String(cwd.dropFirst(prefix.count))
        guard case .success(let normalized) = resolve(rest, base: "") else { return nil }
        return normalized
    }
}

enum SystemdServiceName {
    /// `api` → `api.service`; admite `[A-Za-z0-9@._-]`, sin `/` ni `..`.
    static func normalized(_ text: String) -> String? {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789@._-")
        guard !text.isEmpty, text.utf8.count <= 100, !text.hasPrefix("."), !text.hasPrefix("-"), !text.contains(".."),
              text.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }) else { return nil }
        return text.hasSuffix(".service") ? text : text + ".service"
    }
}
