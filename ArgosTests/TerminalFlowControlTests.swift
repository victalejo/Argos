//
//  TerminalFlowControlTests.swift
//  ArgosTests
//

import os
import Testing
@testable import Argos

@Suite("Contrapresión del terminal")
struct TerminalFlowControlTests {

    @Test func pideLecturaMientrasNoSeAcumuleDemasiado() {
        var window = TerminalFlowWindow(highWater: 100, lowWater: 20)
        let r1 = window.received(40)
        #expect(r1)
        let r2 = window.received(40)
        #expect(r2)
        // 120 ≥ 100: se para.
        let r3 = window.received(40)
        #expect(!r3)
        #expect(window.parked)
        // Mientras está parada, otro bloque (ya en camino) no la reanuda.
        let r4 = window.received(10)
        #expect(!r4)
        #expect(window.outstanding == 130)
    }

    @Test func reanudaSoloAlBajarDelUmbralInferior() {
        var window = TerminalFlowWindow(highWater: 100, lowWater: 20)
        _ = window.received(120)
        let r5 = window.painted(50)
        #expect(!r5) // quedan 70
        let r6 = window.painted(40)
        #expect(!r6) // quedan 30
        let r7 = window.painted(10)
        #expect(r7)  // quedan 20: reanuda
        #expect(!window.parked)
        let r8 = window.painted(20)
        #expect(!r8) // ya no estaba parada
        #expect(window.outstanding == 0)
    }

    @Test func nuncaQuedaNegativoNiAceptaUmbralesAlReves() {
        var window = TerminalFlowWindow(highWater: 10, lowWater: 50)
        #expect(window.lowWater < window.highWater)
        let r9 = window.painted(99)
        #expect(!r9)
        #expect(window.outstanding == 0)
        let r10 = window.received(-5)
        #expect(r10)
        #expect(window.outstanding == 0)
    }

    @Test func elEnvoltorioPideLecturasYReanuda() {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let flow = TerminalFlowControl(highWater: 100, lowWater: 20)
        flow.attach { reads.withLock { $0 += 1 } }
        #expect(reads.withLock { $0 } == 1) // la lectura de arranque
        flow.received(byteCount: 50)
        #expect(reads.withLock { $0 } == 2)
        flow.received(byteCount: 60)
        #expect(flow.isParked)
        #expect(reads.withLock { $0 } == 2)
        flow.painted(byteCount: 100)
        #expect(!flow.isParked)
        #expect(reads.withLock { $0 } == 3)
        flow.detach()
        flow.received(byteCount: 1)
        #expect(reads.withLock { $0 } == 3)
    }
}
