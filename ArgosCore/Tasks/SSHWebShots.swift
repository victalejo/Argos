//
//  SSHWebShots.swift
//  ArgosCore
//
//  Capturas de la web tras cada encargo (ver `WebShotScript`): leer y guardar la
//  configuración del proyecto y saber dónde están las capturas de un encargo para bajarlas
//  por SFTP (con tope y confinadas a su carpeta, ver `WebShotGalleryModel`).
//

import Foundation

extension SSHService {

    func readWebShotSettings(projectKey: String, projectPath: String) async throws -> WebShotReading {
        guard ClaudeBudgetBlock.isSafeKey(projectKey) else { throw HomeFileError.unsafePath(projectKey) }
        let output = try await runChecked(
            RemoteTimeout.wrap(WebShotScript.readCommand(projectKey: projectKey, projectPath: projectPath)),
            failureMessage: String(localized: "No se pudo leer la configuración de las capturas.")
        )
        return WebShotReading(output: output)
    }

    /// Guarda la configuración y deja el despachador al día (el que captura).
    func saveWebShotSettings(_ settings: WebShotSettings, projectKey: String) async throws {
        guard ClaudeBudgetBlock.isSafeKey(projectKey) else { throw HomeFileError.unsafePath(projectKey) }
        try await ensureTaskDispatcher()
        try await writeHomeFilePrivately(
            Data(settings.configText.utf8), to: WebShotScript.configRelativePath(projectKey: projectKey)
        )
    }

    /// Carpeta absoluta de las capturas del encargo (para `readRemoteFile`, que la usa de raíz).
    func webShotsDirectory(projectKey: String, folder: String) async throws -> String {
        guard ClaudeBudgetBlock.isSafeKey(projectKey), ClaudeBudgetBlock.isSafeKey(folder) else {
            throw HomeFileError.unsafePath("\(projectKey)/\(folder)")
        }
        let home = try await runChecked(
            "printf '%s' \"$HOME\"", failureMessage: String(localized: "No se pudo resolver $HOME en el servidor.")
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard home.hasPrefix("/") else {
            throw SSHServiceError.commandFailed(exitCode: 0, message: String(localized: "No se pudo resolver $HOME en el servidor."))
        }
        return "\(home)/\(WebShotSet.directoryRelativePath(projectKey: projectKey, folder: folder))"
    }
}
