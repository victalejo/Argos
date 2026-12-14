//
//  TerminalPerfStatsTests.swift
//  ArgosTests
//

import Foundation
import os
import Testing
@testable import Argos

@Suite("Medición del rendimiento del terminal")
struct TerminalPerfStatsTests {

    private let ms: UInt64 = 1_000_000

    @Test func elEcoSeparaRedYPintadoLocal() {
        var echo = EchoLatencyTracker()
        echo.keyPressed(at: 0)
        echo.keyPressed(at: 5 * ms) // teclear rápido no reinicia la medida
        echo.outputArrived(at: 40 * ms)
        echo.outputArrived(at: 45 * ms) // solo cuenta el primer byte
        let sample = echo.outputDisplayed(at: 43 * ms + 500_000)
        #expect(sample == EchoSample(networkNanos: 40 * ms, localNanos: 3 * ms + 500_000))
        // Tras medir, queda limpio.
        #expect(echo.outputDisplayed(at: 50 * ms) == nil)
    }

    @Test func sinTeclaNoHayEco() {
        var echo = EchoLatencyTracker()
        echo.outputArrived(at: 10)
        #expect(echo.outputDisplayed(at: 20) == nil)
        echo.keyPressed(at: 30)
        // Pintar antes de que llegue nada no cuenta.
        #expect(echo.outputDisplayed(at: 35) == nil)
        #expect(echo.keyAt == 30)
    }

    @Test func resumeCadaVentanaYSeReinicia() throws {
        var stats = TerminalPerfStats(windowNanos: 1_000 * ms)
        stats.recordChunk(byteCount: 100, at: 0)
        stats.recordChunk(byteCount: 50, at: 10 * ms)
        stats.recordFeed(durationNanos: 2 * ms, at: 20 * ms)
        stats.recordFeed(durationNanos: 6 * ms, at: 30 * ms)
        stats.recordEcho(EchoSample(networkNanos: 40 * ms, localNanos: 1 * ms))
        #expect(stats.summaryIfDue(at: 999 * ms) == nil)

        let due = stats.summaryIfDue(at: 1_000 * ms)
        let summary = try #require(due)
        #expect(summary.bytes == 150)
        #expect(summary.chunks == 2)
        #expect(summary.flushes == 2)
        #expect(summary.feedMillisTotal == 8)
        #expect(summary.feedMillisMax == 6)
        #expect(summary.echoCount == 1)
        #expect(summary.echoNetworkP50 == 40)
        #expect(summary.echoLocalP95 == 1)
        #expect(summary.logLine.contains("150 B en 2 bloques, 2 feeds"))
        #expect(summary.logLine.contains("eco (n=1) red p50 40.0"))

        #expect(stats.windowStart == nil)
        #expect(stats.summaryIfDue(at: 5_000 * ms) == nil) // sin actividad no hay resumen
    }

    @Test func percentilPorRangoMasCercano() {
        let values: [Double] = (1...20).map(Double.init)
        #expect(TerminalPerfStats.percentile(values, 0.5) == 10)
        #expect(TerminalPerfStats.percentile(values, 0.95) == 19)
        #expect(TerminalPerfStats.percentile([7], 0.95) == 7)
        #expect(TerminalPerfStats.percentile([], 0.5) == nil)
    }

    @Test func laSondaMideElFeedConUnRelojInyectado() {
        let now = OSAllocatedUnfairLock(initialState: UInt64(0))
        let probe = TerminalPerfProbe(clock: { now.withLock { $0 } })
        probe.openStarted()
        probe.keyPressed()
        now.withLock { $0 = 30 * ms }
        probe.outputArrived(byteCount: 3)
        var ran = false
        probe.measureFeed(byteCount: 3) {
            ran = true
            now.withLock { $0 = 32 * ms }
        }
        #expect(ran)
    }
}
