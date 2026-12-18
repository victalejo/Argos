//
//  LegacyPushCleanupTests.swift
//  ArgosTests
//
//  Retirada de los avisos push: quitar el hook `argos-push` sin tocar el resto y quitar la
//  línea de este dispositivo de push.conf conservando las demás.
//

import Foundation
import Testing
@testable import Argos

@Suite("Push retirado: limpieza en el servidor")
struct LegacyPushCleanupTests {

    /// Hook tal como lo instalaba Argos 1.18.8.
    private static let pushHandler: [String: Any] = [
        "type": "command",
        "command": "f=\"$HOME/.config/argos/claude-push-v1.sh\"; [ -f \"$f\" ] && sh \"$f\" >/dev/null 2>&1; exit 0 # argos-push",
        "timeout": 15,
    ]

    private static func withPush(_ settings: [String: Any]) -> [String: Any] {
        var result = settings
        var hooks = result["hooks"] as? [String: Any] ?? [:]
        for event in ["Notification", "Stop"] {
            hooks[event] = (hooks[event] as? [[String: Any]] ?? []) + [["hooks": [pushHandler]]]
        }
        result["hooks"] = hooks
        return result
    }

    @Test("Quitar el hook deja intactos el indicador, los puntos y los hooks del usuario")
    func removesOnlyPushHook() throws {
        var base = CheckpointHookInstaller.installing(into: ClaudeHookInstaller.installing(into: [:]))
        var hooks = base["hooks"] as? [String: Any] ?? [:]
        hooks["Stop"] = (hooks["Stop"] as? [[String: Any]] ?? []) + [["hooks": [["type": "command", "command": "echo mío"]]]]
        base["hooks"] = hooks
        let polluted = Self.withPush(base)
        #expect(LegacyPush.hasHook(in: polluted))
        #expect(!LegacyPush.hasHook(in: base))
        let cleaned = LegacyPush.removingHook(from: polluted)
        #expect(!LegacyPush.hasHook(in: cleaned))
        #expect(try ClaudeHookInstaller.serialize(cleaned) == ClaudeHookInstaller.serialize(base))
        #expect(LegacyPush.removingHook(from: Self.withPush([:]))["hooks"] == nil, "sin otros hooks no deja la clave vacía")
    }

    @Test("push.conf: quita solo este dispositivo y se vacía al quitar el último")
    func confEditing() {
        let conf = "https://r.example.com\tidA.sa\nhttps://r.example.com\tidB.sb\tnames=0\nbasura\n"
        #expect(LegacyPush.removingDevice("idA", from: conf) == "https://r.example.com\tidB.sb\tnames=0\nbasura\n")
        #expect(LegacyPush.removingDevice("idA", from: "https://r.example.com\tidA.sa\n") == nil)
        #expect(LegacyPush.removingDevice("idA", from: "") == nil)
    }

    @Test("Las credenciales guardadas por 1.18.8 se siguen leyendo")
    func decodesStoredCredentials() throws {
        let json = #"{"relayURL":"https:\/\/r.example.com","deviceID":"idA","secret":"sa","includesProjectName":false}"#
        let credentials = try JSONDecoder().decode(LegacyPush.Credentials.self, from: Data(json.utf8))
        #expect(credentials.deviceID == "idA" && credentials.relayURL.absoluteString == "https://r.example.com")
    }
}
