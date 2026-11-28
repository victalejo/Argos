//
//  SessionsViewModel+CommandWatch.swift
//  ArgosCore
//
//  «Avísame cuando termine» en el view model de un servidor (Mac e iPhone/iPad): armar y
//  cancelar el vigilante de una ventana y absorber la sección `watches` del sondeo.
//

import Foundation

/// Ajustes de «Avísame cuando termine» en el dispositivo.
enum CommandWatchSettings {
    static let maxHoursKey = "commandWatch.maxHours"
    static let defaultMaxHours = 24
    static let maxHoursRange = 1...168

    /// Plazo máximo del vigilante, en segundos.
    static var maxSeconds: Int {
        let stored = UserDefaults.standard.object(forKey: maxHoursKey) as? Int ?? defaultMaxHours
        return min(max(stored, maxHoursRange.lowerBound), maxHoursRange.upperBound) * 3600
    }
}

extension SessionsViewModel {

    /// El vigilante vivo de esa ventana, si lo hay.
    func commandWatch(session: String, window: Int) -> CommandWatchActive? {
        commandWatches.first { $0.session == session && $0.window == window }
    }

    /// Arma el aviso de la ventana. Lanza `CommandWatchError` (p. ej. nada en marcha).
    /// Devuelve si habrá código de salida (el shell lleva la integración).
    @discardableResult
    func armCommandWatch(session: String, window: Int) async throws -> Bool {
        let result = try await service.armCommandWatch(
            session: session, window: window, maxSeconds: CommandWatchSettings.maxSeconds
        )
        switch result {
        case .armed(let id, let hasExitCode):
            adoptArmedWatch(CommandWatchActive(id: id, session: session, window: window))
            return hasExitCode
        case .alreadyWatching(let id):
            adoptArmedWatch(CommandWatchActive(id: id, session: session, window: window))
            return false
        case .idle:
            throw CommandWatchError.nothingRunning
        case .noPane:
            throw CommandWatchError.noPane
        case .failed(let detail):
            throw CommandWatchError.failed(detail)
        }
    }

    func cancelCommandWatch(_ watch: CommandWatchActive) async throws {
        try await service.cancelCommandWatch(id: watch.id)
        commandWatches.removeAll { $0.id == watch.id }
    }

    /// Aplica la sección `watches` de un sondeo. Devuelve los avisos nuevos (para avisar).
    @discardableResult
    func absorbCommandWatches(_ poll: CommandWatchPoll, now: Date = Date()) -> [CommandWatchDone] {
        let fresh = deliveredCommandWatches.takeNew(poll.finished, now: now)
        let finishedIDs = Set(poll.finished.map(\.id))
        let active = poll.active.filter { !finishedIDs.contains($0.id) }
        if active != commandWatches { commandWatches = active }
        return fresh
    }

    private func adoptArmedWatch(_ watch: CommandWatchActive) {
        commandWatches.removeAll { $0.id == watch.id || ($0.session == watch.session && $0.window == watch.window) }
        commandWatches.append(watch)
    }
}

/// Avisos de una lectura suelta del servidor (iPhone/iPad).
struct ServerReadingAlerts: Sendable {
    var budget: [ClaudeBudgetBlock] = []
    var commandWatches: [CommandWatchDone] = []
}
