//
//  GoldenCatalog+Work.swift
//  ArgosTests
//
//  Goldens del log de trabajo de Argos 3.0 (nodo y central). Android no lo porta: es una
//  función nueva de Mac e iPhone/iPad (`GoldenParityTests.pendingAndroidPort`).
//

import Foundation
@testable import Argos

extension GoldenCatalog {

    static func work() -> [String: String] {
        [
            "work-script": WorkScript.source,
            "work-hub-script": WorkHubScript.source,
            "work-poll": WorkScript.pollCommand,
            "work-list": WorkScript.listCommand(cursor: 42),
        ]
    }
}
