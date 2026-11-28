//
//  CommandWatchPoll.swift
//  ArgosCore
//
//  Lo que trae la sección `watches` del sondeo único (lógica pura): los vigilantes vivos
//  (`watch|<id>|<ventana>|<sesión>`, de `watch.sh list`) y los avisos terminados
//  (`@@watch <id>` + el `.done`). También la respuesta de `watch.sh arm`.
//

import Foundation

/// Un vigilante armado en el servidor.
struct CommandWatchActive: Equatable, Hashable, Sendable, Identifiable {
    let id: String
    let session: String
    let window: Int

    /// `watch|<id>|<ventana>|<sesión>` (la sesión al final: puede llevar `|`).
    init?(line: String) {
        let fields = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 4, fields[0] == "watch", CommandWatchDone.isValidID(fields[1]),
              let window = Int(fields[2]), window >= 0
        else { return nil }
        let session = CommandWatchText.clean(fields[3], limit: 200)
        guard !session.isEmpty else { return nil }
        self.init(id: fields[1], session: session, window: window)
    }

    init(id: String, session: String, window: Int) {
        self.id = id
        self.session = session
        self.window = window
    }
}

struct CommandWatchPoll: Equatable, Sendable {
    var active: [CommandWatchActive] = []
    var finished: [CommandWatchDone] = []

    /// Tope de lo que se acepta en una vuelta (el servidor no es de fiar).
    static let maxItems = 200

    static func parse(lines: [String]) -> CommandWatchPoll {
        let firstBlock = lines.firstIndex { $0.hasPrefix("@@watch ") } ?? lines.endIndex
        var seen = Set<String>()
        let active = lines[..<firstBlock].compactMap(CommandWatchActive.init(line:)).filter { seen.insert($0.id).inserted }
        let finished = CommandWatchDone.parse(pollLines: Array(lines[firstBlock...]))
        return CommandWatchPoll(active: Array(active.prefix(maxItems)), finished: Array(finished.prefix(maxItems)))
    }
}

/// Respuesta de `watch.sh arm`.
enum CommandWatchArmResult: Equatable, Sendable {
    /// Vigilando. `hasExitCode`: el shell del panel lleva la integración (habrá código).
    case armed(id: String, hasExitCode: Bool)
    /// Ya había un vigilante en ese panel.
    case alreadyWatching(id: String)
    /// No hay nada en primer plano: el shell espera.
    case idle
    /// La ventana o el panel ya no existe.
    case noPane
    case failed(String)

    static func parse(_ output: String) -> CommandWatchArmResult {
        let line = output.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        let fields = line.split(separator: " ").map(String.init)
        switch fields.first {
        case "armed" where fields.count == 3 && CommandWatchDone.isValidID(fields[1]):
            return .armed(id: fields[1], hasExitCode: fields[2] == "1")
        case "already" where fields.count == 2 && CommandWatchDone.isValidID(fields[1]):
            return .alreadyWatching(id: fields[1])
        case "idle":
            return .idle
        case "error" where fields.count == 2 && fields[1] == "no-pane":
            return .noPane
        default:
            return .failed(String(line.prefix(200)))
        }
    }
}

enum CommandWatchError: LocalizedError, Equatable {
    case nothingRunning
    case noPane
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .nothingRunning: return String(localized: "No hay ningún comando en marcha.")
        case .noPane: return String(localized: "Esa ventana ya no existe en el servidor.")
        case .failed(let detail):
            return detail.isEmpty
                ? String(localized: "No se pudo vigilar el comando.")
                : String(localized: "No se pudo vigilar el comando: \(detail)")
        }
    }
}

/// Avisos ya entregados (para no repetirlos: los `.seen` se releen durante 10 min y, tras
/// reiniciar la app, también). Lógica pura; cada plataforma lo guarda donde quiera.
struct CommandWatchLedger: Codable, Equatable, Sendable {
    private(set) var delivered: [String: Date] = [:]

    static let retention: TimeInterval = 24 * 3600
    static let maxEntries = 500

    /// Los que aún no se entregaron (y los apunta).
    mutating func takeNew(_ items: [CommandWatchDone], now: Date = Date()) -> [CommandWatchDone] {
        prune(now: now)
        var fresh: [CommandWatchDone] = []
        for item in items where delivered[item.id] == nil {
            delivered[item.id] = now
            fresh.append(item)
        }
        if delivered.count > Self.maxEntries {
            let oldest = delivered.sorted { $0.value < $1.value }.prefix(delivered.count - Self.maxEntries)
            for (key, _) in oldest { delivered[key] = nil }
        }
        return fresh
    }

    private mutating func prune(now: Date) {
        delivered = delivered.filter { now.timeIntervalSince($0.value) < Self.retention }
    }
}
