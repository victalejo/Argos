//
//  SSHCommandWatch.swift
//  ArgosCore
//
//  «Avísame cuando termine» por el canal de comandos: armar y cancelar un vigilante, el
//  aviso automático de comandos largos y la integración de shell del código de salida
//  (mismo mecanismo seguro que las marcas de prompt: ver `SSHTerminalTools`). Los avisos
//  terminados NO se leen aquí: llegan con el sondeo único (sección `watches`).
//

import Foundation

extension SSHService {

    /// Deja `watch.sh` en su versión actual (solo si cambió).
    func ensureCommandWatchScript() async throws {
        let installed = try await readHomeFile(CommandWatchScript.scriptRelativePath)
        if installed != CommandWatchScript.script {
            try await writeHomeFilePrivately(Data(CommandWatchScript.script.utf8), to: CommandWatchScript.scriptRelativePath)
        }
    }

    func armCommandWatch(session: String, window: Int, maxSeconds: Int) async throws -> CommandWatchArmResult {
        try await ensureCommandWatchScript()
        let command = CommandWatchScript.armCommand(
            id: CommandWatchDone.newID(), session: session, window: window, maxSeconds: maxSeconds
        )
        let output = try await runChecked(
            RemoteTimeout.wrap(command, seconds: 30),
            failureMessage: String(localized: "No se pudo vigilar el comando.")
        )
        return CommandWatchArmResult.parse(output)
    }

    func cancelCommandWatch(id: String) async throws {
        guard CommandWatchDone.isValidID(id) else { return }
        _ = try await runChecked(
            RemoteTimeout.wrap(CommandWatchScript.cancelCommand(id: id), seconds: 30),
            failureMessage: String(localized: "No se pudo cancelar el aviso.")
        )
    }

    /// Minutos del aviso automático de comandos largos (`nil` = desactivado).
    func commandWatchThreshold() async throws -> Int? {
        let output = try await runChecked(
            CommandWatchScript.thresholdReadCommand,
            failureMessage: String(localized: "No se pudo leer el aviso de comandos largos.")
        )
        return Int(output.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 > 0 ? $0 : nil }
    }

    func setCommandWatchThreshold(minutes: Int?) async throws {
        if minutes != nil { try await ensureCommandWatchScript() }
        _ = try await runChecked(
            CommandWatchScript.thresholdCommand(minutes: minutes),
            failureMessage: String(localized: "No se pudo guardar el aviso de comandos largos.")
        )
    }

    func commandWatchHookStatus() async throws -> ShellIntegrationReport {
        let report = try await probeShellRc()
        return ShellIntegrationReport(
            status: ShellRcProbe.status(report, kind: .commandWatch),
            warning: ShellRcProbe.warning(report, kind: .commandWatch)
        )
    }

    /// Añade (o pone al día) el hook en los rc de zsh/bash. Solo tras confirmarlo el usuario.
    func installCommandWatchHook() async throws {
        try await ensureCommandWatchScript()
        try await applyShellRcEdits(ShellRcEdit.plan(try await probeShellRc(), enable: true, kind: .commandWatch))
    }

    func removeCommandWatchHook() async throws {
        try await applyShellRcEdits(ShellRcEdit.plan(try await probeShellRc(), enable: false, kind: .commandWatch))
    }
}

extension SSHServicing {
    /// Por defecto (dobles de prueba): no disponible.
    func armCommandWatch(session: String, window: Int, maxSeconds: Int) async throws -> CommandWatchArmResult {
        .failed(String(localized: "Función no disponible."))
    }
    func cancelCommandWatch(id: String) async throws {}
    func commandWatchThreshold() async throws -> Int? { nil }
    func setCommandWatchThreshold(minutes: Int?) async throws {}
    func commandWatchHookStatus() async throws -> ShellIntegrationReport {
        ShellIntegrationReport(status: .notInstalled, warning: nil)
    }
    func installCommandWatchHook() async throws {}
    func removeCommandWatchHook() async throws {}
}
