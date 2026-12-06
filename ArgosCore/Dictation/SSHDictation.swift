//
//  SSHDictation.swift
//  ArgosCore
//
//  Reformular un dictado en el servidor (ver `DictationScript`): la entrada sube a un archivo
//  privado de /tmp (exclusivo y 0600, nunca por la línea de comandos) y el script la borra.
//

import Foundation

extension SSHService {
    func formulateDictation(_ dictation: String, projectName: String) async -> DictationBrief.Result {
        let cleaned = DictationBrief.clean(dictation)
        guard !cleaned.isEmpty else { return .fallback(text: "", reason: "empty") }
        guard dictation.count <= DictationBrief.maxDictationCharacters else {
            return .fallback(text: cleaned, reason: "dictado largo")
        }
        let path = RemoteUpload.dictationPath()
        do {
            _ = try await uploadPrivately(
                data: Data(DictationBrief.input(dictation: dictation, projectName: projectName).utf8), toRemotePath: path
            )
            let command = DictationScript.command(inputPath: path)
            try RemoteCommandLimit.check(command)
            let wait = Duration.seconds(DictationBrief.timeoutSeconds * 2 + 10)
            let result = try await run(command, timeout: .custom(wait))
            return DictationBrief.parse(output: result.stdout, dictation: dictation)
        } catch {
            Log.ssh.notice("Dictado: sin reformular: \(error.userMessage, privacy: .public)")
            return .fallback(text: cleaned, reason: "error")
        }
    }
}

extension SSHServicing {
    func formulateDictation(_ dictation: String, projectName: String) async -> DictationBrief.Result {
        .fallback(text: DictationBrief.clean(dictation), reason: "no disponible")
    }
}
