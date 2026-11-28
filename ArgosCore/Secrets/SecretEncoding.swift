//
//  SecretEncoding.swift
//  ArgosCore
//
//  Cómo viaja y cómo se escribe un valor (lógica pura):
//   - Por la red va en la ENTRADA ESTÁNDAR del comando remoto, en una sola línea en la que
//     CADA byte es un escape octal `\ooo`. El script lo descodifica con el `printf`
//     integrado del shell (`printf "$l"`): no hay `%` ni otro carácter que interpretar, no
//     se lanza ningún proceso con el valor en sus argumentos (`ps`) y admite cualquier
//     byte (saltos de línea, comillas, NUL…).
//   - En un .env: `NOMBRE='valor'` si se puede (sin comilla simple ni saltos de línea);
//     si no, `NOMBRE="…"` escapando `\ " $` y `` ` `` y los saltos como `\n` (lo que
//     entienden dotenv de Node, python-dotenv, Docker Compose y Bash al hacer `source`).
//   - En un EnvironmentFile de systemd: igual, pero sin saltos de línea (no los admite).
//   - En tmux (`source-file`): `set-environment -t <sesión> NOMBRE "…"` con las comillas
//     dobles de tmux (escapa `\ " $ ~` y los controles).
//

import Foundation

enum SecretWire {

    /// Una línea con cada byte como `\ooo` (sin salto final).
    static func octal(_ bytes: Data) -> String {
        var result = ""
        result.reserveCapacity(bytes.count * 4)
        for byte in bytes {
            let digits = String(byte, radix: 8)
            result += "\\" + String(repeating: "0", count: 3 - digits.count) + digits
        }
        return result
    }

    static func octal(_ text: String) -> String { octal(Data(text.utf8)) }

    /// Inversa (solo para tests y verificación).
    static func decodeOctal(_ line: String) -> Data? {
        let bytes = Array(line.utf8)
        guard bytes.count % 4 == 0 else { return nil }
        var result: [UInt8] = []
        var index = 0
        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "\\"),
                  let value = UInt8(String(decoding: bytes[(index + 1)...(index + 3)], as: UTF8.self), radix: 8)
            else { return nil }
            result.append(value)
            index += 4
        }
        return Data(result)
    }
}

enum EnvFileQuoting {

    enum Style: Sendable {
        /// .env de aplicaciones (admite saltos de línea como `\n`).
        case dotenv
        /// EnvironmentFile de systemd (sin saltos de línea).
        case systemd
    }

    struct Unsupported: Error, Equatable {}

    /// `NOMBRE=<valor entrecomillado>`, sin salto final.
    static func line(name: String, value: String, style: Style) -> Result<String, Unsupported> {
        let hasNewline = value.unicodeScalars.contains { $0 == "\n" || $0 == "\r" }
        if style == .systemd && hasNewline { return .failure(Unsupported()) }
        if value.unicodeScalars.contains(where: { $0.value == 0 }) { return .failure(Unsupported()) }
        if !value.contains("'") && !hasNewline {
            return .success("\(name)='\(value)'")
        }
        var escaped = ""
        for character in value {
            switch character {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "$": escaped += "\\$"
            case "`": escaped += "\\`"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\r\n": escaped += "\\r\\n"
            default: escaped.append(character)
            }
        }
        return .success("\(name)=\"\(escaped)\"")
    }
}

enum TmuxEnvironmentQuoting {

    /// Línea de `tmux source-file`: fija `name` en el entorno de la sesión.
    static func setLine(session: String, name: String, value: String) -> String {
        "set-environment -t \(quoted("=" + session)) \(name) \(quoted(value))"
    }

    static func unsetLine(session: String, name: String) -> String {
        "set-environment -u -t \(quoted("=" + session)) \(name)"
    }

    /// Comillas dobles de tmux: `\` `"` `$` `~` escapados; controles en octal.
    static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "$": result += "\\$"
            case "~": result += "\\~"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    let digits = String(scalar.value, radix: 8)
                    result += "\\" + String(repeating: "0", count: max(0, 3 - digits.count)) + digits
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }
}

/// Edición de un .env (la MISMA regla que el `awk` del script remoto, para tests y para
/// la vista previa): sustituye la primera línea de la clave (con o sin `export`), quita las
/// repetidas y conserva todo lo demás; si no estaba, la añade al final.
enum DotenvEditor {

    static func isLine(_ line: Substring, forKey key: String) -> Bool {
        var rest = line.drop { $0 == " " || $0 == "\t" }
        if rest.hasPrefix("export ") || rest.hasPrefix("export\t") {
            rest = rest.dropFirst("export".count).drop { $0 == " " || $0 == "\t" }
        }
        guard rest.hasPrefix(key) else { return false }
        let after = rest.dropFirst(key.count).drop { $0 == " " || $0 == "\t" }
        return after.hasPrefix("=")
    }

    static func replacing(key: String, with newLine: String, in content: String) -> String {
        var lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        var output: [String] = []
        var replaced = false
        for line in lines {
            if isLine(line, forKey: key) {
                if !replaced { output.append(newLine); replaced = true }
            } else {
                output.append(String(line))
            }
        }
        if !replaced { output.append(newLine) }
        return output.joined(separator: "\n") + "\n"
    }

    static func removing(key: String, from content: String) -> String {
        var lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        let kept = lines.filter { !isLine($0, forKey: key) }.map(String.init)
        return kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
    }
}
