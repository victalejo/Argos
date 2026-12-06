//
//  GoldenCatalog+Push.swift
//  ArgosTests
//
//  Goldens de los avisos push: el script del servidor, su hook y una línea de push.conf.
//  Android aún no los porta (`GoldenParityTests.pendingAndroidPort`).
//

import Foundation
@testable import Argos

extension GoldenCatalog {

    static func push() throws -> [String: String] {
        let url = try PushRelayRules.validatedURL("https://relay.example.com")
        let credentials = PushRelayCredentials(relayURL: url, deviceID: "idA", secret: "sa", includesProjectName: false)
        return [
            "push-script": PushScript.source,
            "push-hook": PushHookInstaller.command,
            "push-conf": PushRelayRules.addingDevice(credentials, to: ""),
        ]
    }
}
