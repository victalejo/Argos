//
//  LegacyPushCleanup.swift
//  ArgosCore
//
//  Retirada de los avisos push con relay propio (Argos 1.18.8 y anteriores, solo iPhone/iPad).
//  Quien los tenía activos dejó en cada servidor elegido una línea en `push.conf`, el script
//  `claude-push-v1.sh` y los hooks `Notification`/`Stop` con el marcador `argos-push`. Si
//  nadie los quita, Claude seguiría avisando al relay en cada turno. Esto los quita: la
//  línea de este dispositivo y, si no queda otro, también el hook, el script y el estado.
//  Nunca instala nada.
//

import Foundation

enum LegacyPush {
    static let marker = "argos-push"
    static let scriptRelativePath = ".config/argos/claude-push-v1.sh"
    static let configRelativePath = ".config/argos/push.conf"
    static let stateRelativePath = ".config/argos/push.last"
    static let settingsRelativePath = ".claude/settings.json"

    /// Credenciales que dejó el registro en el Llavero (mismo JSON que escribía 1.18.8).
    struct Credentials: Codable, Equatable, Sendable {
        let relayURL: URL
        let deviceID: String
        let secret: String
    }

    // MARK: - push.conf (una línea por dispositivo: `<url>\t<id>.<secreto>[\tnames=0]`)

    /// `conf` sin la línea de ese dispositivo; `nil` si no queda ninguna (se puede borrar).
    /// Conserva las líneas de otros dispositivos y lo que no entiende.
    static func removingDevice(_ deviceID: String, from conf: String) -> String? {
        let kept = conf.split(separator: "\n", omittingEmptySubsequences: true)
            .filter { self.deviceID(ofLine: $0) != deviceID }
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return kept.isEmpty ? nil : kept.joined(separator: "\n") + "\n"
    }

    private static func deviceID(ofLine line: Substring) -> String? {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count >= 2 else { return nil }
        return fields[1].split(separator: ".", maxSplits: 1).first.map(String.init)
    }

    // MARK: - Hooks en ~/.claude/settings.json

    static func hasHook(in settings: [String: Any]) -> Bool {
        let groups = (settings["hooks"] as? [String: Any] ?? [:]).values.compactMap { $0 as? [[String: Any]] }
        return groups.contains { $0.contains { handlers($0).contains(where: isOurs) } }
    }

    /// `settings` sin los manejadores con el marcador (los demás hooks quedan intactos).
    static func removingHook(from settings: [String: Any]) -> [String: Any] {
        guard var hooks = settings["hooks"] as? [String: Any] else { return settings }
        for (name, value) in hooks {
            guard let eventGroups = value as? [[String: Any]] else { continue }
            let cleaned: [[String: Any]] = eventGroups.compactMap { (group: [String: Any]) -> [String: Any]? in
                let original = handlers(group)
                let kept = original.filter { !isOurs($0) }
                if kept.count == original.count { return group }
                guard !kept.isEmpty else { return nil }
                var copy = group
                copy["hooks"] = kept
                return copy
            }
            hooks[name] = cleaned.isEmpty ? nil : cleaned
        }
        var result = settings
        result["hooks"] = hooks.isEmpty ? nil : hooks
        return result
    }

    private static func handlers(_ group: [String: Any]) -> [[String: Any]] {
        group["hooks"] as? [[String: Any]] ?? []
    }

    private static func isOurs(_ handler: [String: Any]) -> Bool {
        (handler["command"] as? String)?.hasSuffix("# \(marker)") ?? false
    }
}

extension SSHService {

    /// Quita este dispositivo de `push.conf`; si no queda ninguno, también el hook, el
    /// script y el estado. Idempotente.
    func removeLegacyPush(deviceID: String) async throws {
        let conf = try await readHomeFile(LegacyPush.configRelativePath)
        if let remaining = LegacyPush.removingDevice(deviceID, from: conf) {
            try await writeHomeFilePrivately(Data(remaining.utf8), to: LegacyPush.configRelativePath)
            return
        }
        let settings = try ClaudeHookInstaller.parseSettings(try await readHomeFile(LegacyPush.settingsRelativePath))
        if LegacyPush.hasHook(in: settings) {
            let cleaned = LegacyPush.removingHook(from: settings)
            try await writeHomeFilePrivately(
                Data(try ClaudeHookInstaller.serialize(cleaned).utf8), to: LegacyPush.settingsRelativePath, backup: true
            )
        }
        let files = [LegacyPush.configRelativePath, LegacyPush.scriptRelativePath, LegacyPush.stateRelativePath]
            .map { "\"$HOME/\($0)\"" }.joined(separator: " ")
        _ = try await run("rm -f \(files)", timeout: .standard)
    }
}
