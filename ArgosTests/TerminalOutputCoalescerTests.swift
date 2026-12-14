//
//  TerminalOutputCoalescerTests.swift
//  ArgosTests
//

import Testing
@testable import Argos

@Suite("Salida del terminal agrupada por ráfaga")
struct TerminalOutputCoalescerTests {

    @Test func soloElPrimerBloqueDeUnaRafagaPideVaciado() {
        var buffer = TerminalOutputBuffer()
        #expect(buffer.append([1, 2]).scheduleFlush)
        #expect(!buffer.append([3]).scheduleFlush)
        #expect(!buffer.append([4, 5]).scheduleFlush)
        let taken = buffer.take(limit: 1024)
        #expect(taken.bytes == [1, 2, 3, 4, 5])
        #expect(!taken.hasMore)
        // Vaciado: el siguiente bloque vuelve a pedir uno.
        #expect(buffer.append([6]).scheduleFlush)
    }

    @Test func noPierdeNiReordenaBytesAunqueLleguenMuchosBloques() {
        var buffer = TerminalOutputBuffer()
        var expected: [UInt8] = []
        for index in 0..<10_000 {
            let chunk = [UInt8(truncatingIfNeeded: index), UInt8(truncatingIfNeeded: index >> 8)]
            expected += chunk
            _ = buffer.append(chunk)
        }
        var received: [UInt8] = []
        var more = true
        while more {
            let taken = buffer.take(limit: 1000)
            received += taken.bytes
            more = taken.hasMore
        }
        #expect(received == expected)
        #expect(buffer.pendingBytes == 0)
        #expect(!buffer.flushScheduled)
    }

    @Test func troceaPorBloquesEnterosYSigueProgramadoSiQuedaAlgo() {
        var buffer = TerminalOutputBuffer()
        _ = buffer.append([1, 1, 1])
        _ = buffer.append([2, 2, 2])
        _ = buffer.append([3, 3, 3])
        let first = buffer.take(limit: 7)
        #expect(first.bytes == [1, 1, 1, 2, 2, 2])
        #expect(first.hasMore)
        #expect(buffer.flushScheduled)
        // Mientras sigue programado, lo nuevo no pide otro vaciado.
        #expect(!buffer.append([4]).scheduleFlush)
        let second = buffer.take(limit: 7)
        #expect(second.bytes == [3, 3, 3, 4])
        #expect(!second.hasMore)
    }

    @Test func unBloqueMayorQueElLimiteSaleEntero() {
        var buffer = TerminalOutputBuffer()
        _ = buffer.append(Array(repeating: 9, count: 100))
        let taken = buffer.take(limit: 10)
        #expect(taken.bytes.count == 100)
        #expect(!taken.hasMore)
    }

    @Test func alSuperarElTopeDescartaLoViejoYConservaLoNuevo() {
        var buffer = TerminalOutputBuffer(maxPendingBytes: 10)
        _ = buffer.append(Array(repeating: 1, count: 6))
        let result = buffer.append(Array(repeating: 2, count: 6))
        #expect(result.droppedBytes == 6)
        #expect(!result.scheduleFlush) // ya había un vaciado en camino
        #expect(buffer.take(limit: 100).bytes == Array(repeating: 2, count: 6))
    }

    @Test func ignoraBloquesVacios() {
        var buffer = TerminalOutputBuffer()
        #expect(buffer.append([]) == .init(scheduleFlush: false, droppedBytes: 0))
        #expect(!buffer.flushScheduled)
        let taken = buffer.take(limit: 10)
        #expect(taken.bytes.isEmpty)
        #expect(!taken.hasMore)
    }

    @Test func elEnvoltorioEsSeguroEntreHilos() async {
        let coalescer = TerminalOutputCoalescer()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<500 { _ = coalescer.append([7]) }
                }
            }
        }
        var total = 0
        var more = true
        while more {
            let taken = coalescer.take(limit: 256)
            total += taken.bytes.count
            more = taken.hasMore
        }
        #expect(total == 4000)
    }
}
