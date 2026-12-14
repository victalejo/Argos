//
//  TerminalPerfProbe.swift
//  ArgosCore
//
//  Sonda de rendimiento de UN terminal en vivo: alimenta `TerminalPerfStats` y
//  `EchoLatencyTracker` desde los distintos hilos (teclas y pintado en el principal,
//  llegada de bytes en el lector del PTY) y emite signposts para Instruments.
//
//  Ver los números sin Instruments:
//    log stream --level debug --predicate \
//      'subsystem == "com.iaportafolio.argos" AND category == "terminal"'
//  En Instruments: plantilla «os_signpost» o «Points of Interest», categoría
//  `terminal.perf` (intervalo `feed`, eventos `chunk`, `key`, `firstOutput`, `visible`).
//

import Foundation
import os

final class TerminalPerfProbe: Sendable {
    private struct State: Sendable {
        var stats = TerminalPerfStats()
        var echo = EchoLatencyTracker()
        var openedAt: UInt64?
        var firstOutputAt: UInt64?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let clock: @Sendable () -> UInt64

    init(clock: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.clock = clock
    }

    /// Empieza a abrir el terminal (conexión + PTY + attach).
    func openStarted() {
        let now = clock()
        state.withLock {
            $0.openedAt = now
            $0.firstOutputAt = nil
        }
    }

    /// El usuario tecleó (hilo principal).
    func keyPressed() {
        let now = clock()
        state.withLock { $0.echo.keyPressed(at: now) }
        Log.terminalSignposter.emitEvent("key")
    }

    /// Llegó un bloque del PTY (hilo del lector).
    func outputArrived(byteCount: Int) {
        let now = clock()
        let first: UInt64? = state.withLock {
            $0.stats.recordChunk(byteCount: byteCount, at: now)
            $0.echo.outputArrived(at: now)
            guard $0.firstOutputAt == nil, let opened = $0.openedAt else { return nil }
            $0.firstOutputAt = now
            return now &- opened
        }
        Log.terminalSignposter.emitEvent("chunk", "\(byteCount) B")
        if let first {
            Log.terminalSignposter.emitEvent("firstOutput")
            Log.terminal.debug("perf apertura: primera salida a los \(String(format: "%.0f", TerminalPerfStats.millis(first)), privacy: .public) ms")
        }
    }

    /// Mide un `feed` (hilo principal) y registra el eco si había una tecla pendiente.
    func measureFeed(byteCount: Int, _ body: () -> Void) {
        let signposter = Log.terminalSignposter
        let interval = signposter.beginInterval("feed", id: signposter.makeSignpostID(), "\(byteCount) B")
        let start = clock()
        body()
        let end = clock()
        signposter.endInterval("feed", interval)
        let summary: TerminalPerfSummary? = state.withLock {
            $0.stats.recordFeed(durationNanos: end &- start, at: end)
            if let echo = $0.echo.outputDisplayed(at: end) { $0.stats.recordEcho(echo) }
            return $0.stats.summaryIfDue(at: end)
        }
        if let summary {
            Log.terminal.debug("\(summary.logLine, privacy: .public)")
        }
    }

    /// El terminal se muestra (se retira el velo de carga).
    func revealed() {
        let now = clock()
        let elapsed: UInt64? = state.withLock { state in state.openedAt.map { now &- $0 } }
        Log.terminalSignposter.emitEvent("visible")
        if let elapsed {
            Log.terminal.debug("perf apertura: visible a los \(String(format: "%.0f", TerminalPerfStats.millis(elapsed)), privacy: .public) ms")
        }
    }
}
