//
//  VaultHookInstaller.swift
//  ArgosCore
//
//  Hooks de la bóveda en `~/.claude/settings.json` (lógica pura), APARTE de los del
//  indicador y de los puntos de restauración (marcador propio): instalarlos o quitarlos no
//  toca los demás, y los otros instaladores (incluidos iPhone/iPad y Android) no tocan estos.
//
//   - `PreToolUse` (Bash, lectura y edición de archivos): `argos-secret hook` bloquea leer
//     la bóveda o los archivos escritos con `write` y cambia `{{secret:NOMBRE}}` por
//     `argos-secret exec`.
//   - `SessionStart`: `argos-secret context` le dice a Claude qué secretos puede usar en esa
//     carpeta (solo nombres) y cómo.
//
//  Si el script no está, los hooks no hacen nada. Siempre salen con 0.
//

import Foundation

enum VaultHookInstaller {

    static let marker = "argos-vault"
    static let toolMatcher = "Bash|Read|Edit|Write|MultiEdit|NotebookEdit|Grep|Glob"
    static let timeout = 10

    private static let entries: [(event: String, matcher: String?, mode: String)] = [
        ("PreToolUse", toolMatcher, "hook"),
        ("SessionStart", nil, "context"),
    ]

    static func command(_ mode: String) -> String {
        "f=\"$HOME/\(VaultScript.installedRelativePath)\"; [ -x \"$f\" ] || exit 0; \"$f\" \(mode); exit 0 # \(marker)"
    }

    static func isInstalled(in settings: [String: Any]) -> Bool {
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        return entries.allSatisfy { entry in
            groups(hooks[entry.event]).contains { group in
                group["matcher"] as? String == entry.matcher
                    && handlers(group).contains { $0["command"] as? String == command(entry.mode) }
            }
        }
    }

    static func hasAny(in settings: [String: Any]) -> Bool {
        (settings["hooks"] as? [String: Any] ?? [:]).values.contains { value in
            groups(value).contains { handlers($0).contains(where: isOurs) }
        }
    }

    static func installing(into settings: [String: Any]) -> [String: Any] {
        var result = removing(from: settings)
        var hooks = result["hooks"] as? [String: Any] ?? [:]
        for entry in entries {
            var group: [String: Any] = [
                "hooks": [["type": "command", "command": command(entry.mode), "timeout": timeout] as [String: Any]],
            ]
            if let matcher = entry.matcher { group["matcher"] = matcher }
            hooks[entry.event] = groups(hooks[entry.event]) + [group]
        }
        result["hooks"] = hooks
        return result
    }

    static func removing(from settings: [String: Any]) -> [String: Any] {
        guard var hooks = settings["hooks"] as? [String: Any] else { return settings }
        for (event, value) in hooks {
            guard let eventGroups = value as? [[String: Any]] else { continue }
            let cleaned: [[String: Any]] = eventGroups.compactMap { group in
                let original = handlers(group)
                let kept = original.filter { !isOurs($0) }
                if kept.count == original.count { return group }
                guard !kept.isEmpty else { return nil }
                var copy = group
                copy["hooks"] = kept
                return copy
            }
            hooks[event] = cleaned.isEmpty ? nil : cleaned
        }
        var result = settings
        result["hooks"] = hooks.isEmpty ? nil : hooks
        return result
    }

    private static func groups(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }
    private static func handlers(_ group: [String: Any]) -> [[String: Any]] { group["hooks"] as? [[String: Any]] ?? [] }
    private static func isOurs(_ handler: [String: Any]) -> Bool {
        (handler["command"] as? String)?.hasSuffix("# \(marker)") ?? false
    }
}
