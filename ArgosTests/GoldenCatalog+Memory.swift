//
//  GoldenCatalog+Memory.swift
//  ArgosTests
//
//  Golden de la memoria de proyecto: la copia que lee Claude al arrancar. Android aún no la
//  porta (`GoldenParityTests.pendingAndroidPort`).
//

import Foundation
@testable import Argos

extension GoldenCatalog {

    static func memory() -> [String: String] {
        let memory = ProjectMemory.empty
            .upserting(MemoryEntry(id: "a", kind: .trap, text: "No toques dist/\ncon rm"))
            .upserting(MemoryEntry(id: "b", kind: .build, text: "swift build -c release"))
            .upserting(MemoryEntry(id: "c", kind: .convention, text: "Mensajes de commit en español"))
        return ["memory-file": memory.serverFile]
    }
}
