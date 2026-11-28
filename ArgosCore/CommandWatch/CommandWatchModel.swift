//
//  CommandWatchModel.swift
//  ArgosCore
//
//  «Avísame cuando termine» para el terminal de un servidor (Mac e iPhone/iPad): armar o
//  cancelar el aviso de una ventana, el mensaje que se enseña después y la hoja de ajustes
//  (integración de shell del código de salida, aviso automático de comandos largos y plazo
//  máximo). La integración de shell solo se instala tras confirmarla el usuario viendo el
//  bloque tal cual (`CommandWatchHook.block`).
//

import Foundation
import Observation

@MainActor
@Observable
final class CommandWatchModel {
    @ObservationIgnored let viewModel: SessionsViewModel

    /// Mensaje tras armar, cancelar o fallar (alerta).
    var message: String?
    /// El aviso se armó sin código de salida: se ofrece la integración de shell.
    var offersHook = false
    var isShowingSettings = false
    private(set) var isBusy = false

    // Ajustes (hoja): `nil` mientras no se leyeron.
    private(set) var hookStatus: ShellIntegrationStatus?
    private(set) var hookWarning: String?
    private(set) var thresholdMinutes: Int?
    private(set) var settingsLoaded = false
    var settingsError: String?

    static let defaultThresholdMinutes = 10
    static let thresholdRange = 1...600

    init(viewModel: SessionsViewModel) {
        self.viewModel = viewModel
    }

    func isWatching(session: String, window: Int) -> Bool {
        viewModel.commandWatch(session: session, window: window) != nil
    }

    /// Arma el aviso de la ventana o, si ya lo tiene, lo cancela.
    func toggle(session: String, window: Int) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        offersHook = false
        if let watch = viewModel.commandWatch(session: session, window: window) {
            do {
                try await viewModel.cancelCommandWatch(watch)
                message = String(localized: "Aviso cancelado.")
            } catch {
                message = error.userMessage
            }
            return
        }
        do {
            let hasExitCode = try await viewModel.armCommandWatch(session: session, window: window)
            if hasExitCode {
                message = String(localized: "Te avisaré cuando termine, con su código de salida.")
            } else {
                message = String(localized: "Te avisaré cuando termine. Para saber también si falló, instala la integración de shell en Avisos de comandos.")
                offersHook = true
            }
        } catch {
            message = error.userMessage
            Log.terminal.notice("Avísame cuando termine: \(error.userMessage, privacy: .public)")
        }
    }

    // MARK: - Ajustes

    func loadSettings() async {
        let service = viewModel.service
        do {
            let report = try await service.commandWatchHookStatus()
            hookStatus = report.status
            hookWarning = report.warning
            thresholdMinutes = try await service.commandWatchThreshold()
            settingsLoaded = true
        } catch {
            settingsError = error.userMessage
        }
    }

    var isHookInstalled: Bool { hookStatus == .installed || hookStatus == .outdated }

    /// Instala (o quita) la integración. Solo desde el botón de la hoja que la muestra.
    func setHookInstalled(_ installed: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let service = viewModel.service
        do {
            if installed {
                try await service.installCommandWatchHook()
            } else {
                try await service.removeCommandWatchHook()
            }
            let report = try await service.commandWatchHookStatus()
            hookStatus = report.status
            hookWarning = report.warning
        } catch {
            settingsError = error.userMessage
        }
    }

    /// Aviso automático de comandos de más de `minutes` minutos (`nil` = desactivado).
    func setThreshold(_ minutes: Int?) async {
        let clamped = minutes.map { min(max($0, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound) }
        do {
            try await viewModel.service.setCommandWatchThreshold(minutes: clamped)
            thresholdMinutes = clamped
        } catch {
            settingsError = error.userMessage
        }
    }
}
