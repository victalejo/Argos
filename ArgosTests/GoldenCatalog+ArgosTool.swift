//
//  GoldenCatalog+ArgosTool.swift
//  ArgosTests
//
//  Goldens del script `argos` (crear proyectos desde Claude). Android aún no lo porta
//  (`GoldenParityTests.pendingAndroidPort`).
//

import Foundation
@testable import Argos

extension GoldenCatalog {

    static func argosTool() -> [String: String] {
        [
            "argos-tool-script": ArgosToolFiles.scriptContent,
            "argos-tool-skill": ArgosToolFiles.skillContent,
            "argos-tool-poll": ArgosToolFiles.listRequestsCommand,
            "argos-tool-prepare": ArgosToolFiles.prepareFolderCommand(path: "/home/u/mi proyecto's", initGit: true),
        ]
    }
}
