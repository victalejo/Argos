//
//  GoldenCatalog+Dictation.swift
//  ArgosTests
//
//  Goldens del dictado a encargo: el script y la entrada que se le sube. Android aún no los
//  porta (`GoldenParityTests.pendingAndroidPort`): cuando lo haga, usará estas entradas.
//

import Foundation
@testable import Argos

extension GoldenCatalog {

    static func dictation() -> [String: String] {
        [
            "dictation-script": DictationScript.source,
            "dictation-input": DictationBrief.input(
                dictation: "eh arregla el test que falla en el módulo de pagos", projectName: "pagos"
            ),
        ]
    }
}
