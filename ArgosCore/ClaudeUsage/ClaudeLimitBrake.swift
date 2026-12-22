//
//  ClaudeLimitBrake.swift
//  ArgosCore
//
//  Freno de encargos por uso, por servidor y por motor: el despachador (`ClaudeTaskScript`)
//  no lanza encargos nuevos con un motor mientras una ventana de uso de ese motor (Claude: la de
//  5 horas o la semanal; Codex: las de su plan) esté en este porcentaje o más. Lo que ya corre
//  sigue. Vive en el servidor (`~/.config/argos/<motor>-brake`, fuera de `tasks/` para que el
//  despachador no lo tome por un proyecto), así que lo respetan todos los dispositivos. Una
//  línea: un entero de 1 a 100, u `off` para no frenar. Sin archivo, o con algo que no se
//  entiende, frena al 90 % (hasta Argos 3.2 era el 85 % y solo había freno para Claude).
//

import Foundation

enum ClaudeLimitBrake: Hashable, Sendable {
    case percent(Int)
    case off

    static let standardPercent = 90
    static let standard = ClaudeLimitBrake.percent(standardPercent)
    /// Lo que ofrece la pantalla (Motores).
    static let choices: [ClaudeLimitBrake] = [.percent(70), .percent(80), .percent(85), .percent(90), .percent(95), .off]
    static let relativePath = ClaudeLimitBrake.relativePath(for: .claude)
    static let offValue = "off"
    static let readMarker = ClaudeLimitBrake.readMarker(for: .claude)
    static let savedMarker = "ARGOS_BRAKE_SAVED"

    /// El archivo del freno de un motor: `claude-brake` (el de siempre), `codex-brake`…
    static func relativePath(for engine: AgentEngine) -> String { ".config/argos/\(engine.rawValue)-brake" }

    /// `ARGOS_BRAKE` para Claude (el de siempre) y `ARGOS_BRAKE_<MOTOR>` para los demás.
    static func readMarker(for engine: AgentEngine) -> String {
        engine == .claude ? "ARGOS_BRAKE" : "ARGOS_BRAKE_\(engine.rawValue.uppercased())"
    }

    /// Igual que `brake_top` en el despachador: la primera línea sin espacios, tabuladores ni
    /// retornos de carro; `off`, o un entero de 1 a 3 cifras entre 1 y 100.
    static func parse(_ text: String?) -> ClaudeLimitBrake {
        guard let text else { return .standard }
        let line = String(String.UnicodeScalarView(
            text.unicodeScalars.prefix { $0 != "\n" }.filter { $0 != " " && $0 != "\t" && $0 != "\r" }
        ))
        if line == offValue { return .off }
        guard (1...3).contains(line.count), line.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }),
              let value = Int(line), (1...100).contains(value)
        else { return .standard }
        return .percent(value)
    }

    /// Lo que se guarda en el archivo.
    var fileValue: String {
        switch self {
        case .percent(let value): return String(value)
        case .off: return Self.offValue
        }
    }

    var title: String {
        switch self {
        case .percent(let value): return String(localized: "Al \(value) %")
        case .off: return String(localized: "No frenar")
        }
    }

    // MARK: - Comandos

    /// `ARGOS_BRAKE <primera línea del archivo>` (vacía si no hay archivo).
    static let readCommand = ClaudeLimitBrake.readCommand(for: .claude)

    /// `<marcador del motor> <primera línea de su archivo>`.
    static func readCommand(for engine: AgentEngine) -> String {
        #"printf '%s %s\n' '\#(readMarker(for: engine))' "$(head -n 1 "$HOME/\#(relativePath(for: engine))" 2>/dev/null)""#
    }

    /// Los frenos de todos los motores en una sola orden.
    static var readAllCommand: String { AgentEngine.allCases.map(readCommand(for:)).joined(separator: "; ") }

    /// `nil` si la respuesta no trae la línea (salida cortada).
    static func parseRead(_ stdout: String, engine: AgentEngine = .claude) -> ClaudeLimitBrake? {
        let marker = readMarker(for: engine)
        let prefix = marker + " "
        for line in stdout.split(separator: "\n", omittingEmptySubsequences: false) {
            if line == marker { return .standard }
            if line.hasPrefix(prefix) { return parse(String(line.dropFirst(prefix.count))) }
        }
        return nil
    }

    /// Escribe el freno de forma atómica. El valor sale de `fileValue` (cifras u `off`): nada
    /// que entrecomillar.
    static func writeCommand(_ brake: ClaudeLimitBrake, engine: AgentEngine = .claude) -> String {
        let file = "$HOME/\(relativePath(for: engine))"
        return "umask 077; mkdir -p \"$HOME/.config/argos\" && printf '%s\\n' '\(brake.fileValue)' > \"\(file).$$\" "
            + "&& mv -f \"\(file).$$\" \"\(file)\" && echo \(savedMarker)"
    }
}
