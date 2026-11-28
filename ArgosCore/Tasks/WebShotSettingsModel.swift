//
//  WebShotSettingsModel.swift
//  ArgosCore
//
//  Apartado «Capturas de la web» de la pantalla de Encargos (Mac e iPhone/iPad): el
//  interruptor del proyecto (apagado por defecto), el puerto (automático o fijado) y las
//  rutas fijas. Quien captura es el despachador del servidor; aquí se lee y se guarda.
//

import Foundation
import Observation

@MainActor
@Observable
final class WebShotSettingsModel {

    private(set) var reading: WebShotReading?
    private(set) var isSaving = false
    private(set) var errorMessage: String?

    // Formulario.
    var enabled = false
    /// `nil`: automático.
    var fixedPort: Int?
    var routesText = ""

    @ObservationIgnored private let service: any SSHServicing
    @ObservationIgnored let projectKey: String
    @ObservationIgnored let projectPath: String
    @ObservationIgnored private var formLoaded = false

    init(service: any SSHServicing, projectKey: String, projectPath: String) {
        self.service = service
        self.projectKey = projectKey
        self.projectPath = projectPath
    }

    var draft: WebShotSettings {
        WebShotSettings(enabled: enabled, port: fixedPort, routes: WebShotSettings.parseRoutes(routesText).valid)
    }

    var saved: WebShotSettings { reading?.settings ?? WebShotSettings() }
    var hasChanges: Bool { reading != nil && draft != saved }
    var canEdit: Bool { reading.map { !$0.settings.isNewerFormat } ?? false }
    var canSave: Bool { canEdit && hasChanges && !isSaving && invalidRoutes.isEmpty && routeCountFits }

    /// Rutas escritas que no se aceptan (con esquema, host, espacios…).
    var invalidRoutes: [String] { WebShotSettings.parseRoutes(routesText).invalid }
    /// Como mucho `WebShotSettings.maxRoutes` rutas además de la raíz.
    var routeCountFits: Bool {
        Set(routesText.split { $0.isNewline || $0 == "," || $0 == " " }.map(String.init).filter { $0 != "/" }).count
            <= WebShotSettings.maxRoutes
    }

    /// Puertos en escucha cuyo proceso trabaja en la carpeta del proyecto.
    var projectPorts: [WebShotPortCandidate] {
        guard let reading else { return [] }
        return WebShotPortPicker.projectCandidates(reading.ports, projectPath: reading.realProjectPath ?? projectPath)
    }

    /// Puertos que se pueden fijar: los del proyecto primero y el resto después.
    var selectablePorts: [WebShotPortCandidate] {
        let own = projectPorts
        let others = (reading?.ports ?? []).filter { candidate in !own.contains { $0.port == candidate.port } }
        return own + others
    }

    /// El puerto que se capturaría ahora con lo del formulario.
    var detectedPort: Int? {
        guard let reading else { return nil }
        return WebShotPortPicker.pick(reading.ports, projectPath: reading.realProjectPath ?? projectPath, fixed: fixedPort)
    }

    var lacksBrowser: Bool { enabled && reading != nil && reading?.browser == nil }
    var dispatcherOutdated: Bool { enabled && reading?.dispatcher == .outdated }

    func load() async {
        do {
            let fresh = try await ConnectionPriority.background {
                try await self.service.readWebShotSettings(projectKey: self.projectKey, projectPath: self.projectPath)
            }
            reading = fresh
            if !formLoaded { fillForm(from: fresh.settings) }
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            Log.ssh.error("Capturas: \(error.userMessage, privacy: .public)")
            errorMessage = error.userMessage
        }
    }

    func save() async {
        guard canSave else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await service.saveWebShotSettings(draft, projectKey: projectKey)
            errorMessage = nil
        } catch {
            Log.ssh.error("Capturas: \(error.userMessage, privacy: .public)")
            errorMessage = error.userMessage
        }
        await load()
    }

    private func fillForm(from settings: WebShotSettings) {
        formLoaded = true
        enabled = settings.enabled
        fixedPort = settings.port
        routesText = settings.routes.joined(separator: "\n")
    }
}
