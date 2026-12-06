//
//  SSHProjectMemory.swift
//  ArgosCore
//
//  Memoria de proyecto por el canal de comandos: la copia legible del archivo que lee el
//  hook de arranque y la lectura acotada de las conversaciones para detectar tropiezos.
//

import Foundation

extension SSHService {

    /// Escribe (o borra, si está vacío) `~/.config/argos/memory/<clave>.txt`.
    func writeProjectMemoryFile(projectPath: String, text: String) async throws {
        let relative = ProjectMemory.relativePath(projectPath: projectPath)
        if text.isEmpty {
            _ = try await run("rm -f \"$HOME/\(relative)\"", timeout: .standard)
        } else {
            try await writeHomeFilePrivately(Data(text.utf8), to: relative)
        }
    }

    func scanProjectTranscripts(projectPath: String) async throws -> String {
        let client = try await connectedClient()
        let result = try await capture(client, command: ProjectStumbles.command(projectPath: projectPath))
        return result.stdout
    }
}

extension SSHServicing {
    /// Dobles de prueba sin servidor: no hay archivo que escribir ni conversaciones que leer.
    func writeProjectMemoryFile(projectPath: String, text: String) async throws {}
    func scanProjectTranscripts(projectPath: String) async throws -> String { "" }
}
