//
//  ClaudePresence.swift
//  ArgosCore
//
//  Latido de presencia para `argos status mirando` (lógica pura): con la app abierta, el
//  sondeo que ya existe deja en `~/.config/argos/presence/<dispositivo>` una línea
//  `<epoch> foreground|background <nombre>`, como mucho una vez por minuto (o al cambiar de
//  delante a detrás). No hay sondeo nuevo: va delante del comando agrupado de la vuelta.
//

import Foundation

enum ClaudePresence {

    enum Mode: String, Sendable {
        /// La app está delante y a la vista.
        case foreground
        /// Abierta, pero detrás, tapada o sin ventana.
        case background
    }

    static let relativePath = ".config/argos/presence"
    /// Cada cuánto, como mucho, se renueva el latido.
    static let interval: TimeInterval = 60

    /// Modo según lo que hace la app (`nil`: dormida, no se escribe nada).
    static func mode(for activity: WorkspaceActivity) -> Mode? {
        switch activity {
        case .active: return .foreground
        case .inactive, .hidden, .windowClosed: return .background
        case .asleep: return nil
        }
    }

    /// ¿Toca escribir? La primera vez, al pasar un minuto o al cambiar de modo.
    static func isDue(mode: Mode, lastMode: Mode?, lastWrite: Date?, now: Date) -> Bool {
        guard let lastWrite, lastMode == mode else { return true }
        return now.timeIntervalSince(lastWrite) >= interval
    }

    /// Solo `[A-Za-z0-9 ._-]`: el nombre va en un archivo que lee un script.
    static func safeName(_ name: String) -> String {
        let allowed = name.unicodeScalars.filter {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || " ._-".unicodeScalars.contains($0))
        }
        let cleaned = String(String.UnicodeScalarView(allowed)).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Argos" : String(cleaned.prefix(60))
    }

    /// Escribe el latido (atómico). Va delante del sondeo: si falla, el sondeo sigue igual.
    static func writeCommand(deviceID: String, deviceName: String, mode: Mode) -> String {
        let id = PortForwardServerFiles.safeID(deviceID)
        let name = ShellQuoting.singleQuoted(safeName(deviceName))
        let parts: [String] = [
            "{ d=\"$HOME/\(relativePath)\"; mkdir -p \"$d\" && ",
            "printf '%s %s %s\\n' \"$(date +%s)\" \(mode.rawValue) \(name) > \"$d/\(id).tmp\" && ",
            "mv -f \"$d/\(id).tmp\" \"$d/\(id)\"; } 2>/dev/null",
        ]
        return parts.joined()
    }
}
