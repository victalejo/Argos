//
//  TerminalPerfStats.swift
//  ArgosCore
//
//  Medición del rendimiento del terminal en vivo (lógica pura, sin reloj ni hilos).
//
//  - `EchoLatencyTracker`: de la tecla al primer byte que vuelve (red: RTT + servidor)
//    y de ese byte a pintarlo (local: lo que depende de Argos). Es una aproximación:
//    cualquier salida tras la tecla cuenta como su eco.
//  - `TerminalPerfStats`: acumula bytes, bloques, vaciados y tiempo de `feed` en el
//    hilo principal, y cada `window` con actividad devuelve un resumen para el log.
//
//  Tiempos en nanosegundos de reloj monotónico (`DispatchTime.uptimeNanoseconds`).
//

import Foundation

struct EchoSample: Equatable, Sendable {
    /// Tecla → llega el primer byte de respuesta.
    var networkNanos: UInt64
    /// Llega el byte → termina el `feed` que lo pinta.
    var localNanos: UInt64
}

struct EchoLatencyTracker: Equatable, Sendable {
    private(set) var keyAt: UInt64?
    private(set) var arrivedAt: UInt64?

    /// Solo cuenta la primera tecla sin respuesta (teclear rápido no la reinicia).
    mutating func keyPressed(at now: UInt64) {
        guard keyAt == nil else { return }
        keyAt = now
        arrivedAt = nil
    }

    mutating func outputArrived(at now: UInt64) {
        guard keyAt != nil, arrivedAt == nil else { return }
        arrivedAt = now
    }

    mutating func outputDisplayed(at now: UInt64) -> EchoSample? {
        guard let keyAt, let arrivedAt else { return nil }
        self.keyAt = nil
        self.arrivedAt = nil
        return EchoSample(
            networkNanos: arrivedAt &- keyAt,
            localNanos: now >= arrivedAt ? now - arrivedAt : 0
        )
    }
}

struct TerminalPerfSummary: Equatable, Sendable {
    var windowMillis: Int
    var bytes: Int
    var chunks: Int
    var flushes: Int
    var feedMillisTotal: Double
    var feedMillisMax: Double
    var echoCount: Int
    var echoNetworkP50: Double?
    var echoNetworkP95: Double?
    var echoLocalP50: Double?
    var echoLocalP95: Double?

    /// Línea para el log (no se traduce: los logs van en español).
    var logLine: String {
        var line = "perf \(windowMillis) ms: \(bytes) B en \(chunks) bloques, \(flushes) feeds; "
            + "feed total \(Self.format(feedMillisTotal)) ms, máx \(Self.format(feedMillisMax)) ms"
        if echoCount > 0 {
            line += "; eco (n=\(echoCount)) red p50 \(Self.format(echoNetworkP50)) p95 \(Self.format(echoNetworkP95)) ms"
                + ", local p50 \(Self.format(echoLocalP50)) p95 \(Self.format(echoLocalP95)) ms"
        }
        return line
    }

    private static func format(_ value: Double?) -> String {
        guard let value else { return "-" }
        return String(format: "%.1f", value)
    }
}

struct TerminalPerfStats: Equatable, Sendable {
    static let defaultWindowNanos: UInt64 = 5_000_000_000

    let windowNanos: UInt64
    private(set) var windowStart: UInt64?
    private(set) var bytes = 0
    private(set) var chunks = 0
    private(set) var flushes = 0
    private(set) var feedNanos: UInt64 = 0
    private(set) var maxFeedNanos: UInt64 = 0
    private(set) var echoes: [EchoSample] = []

    init(windowNanos: UInt64 = Self.defaultWindowNanos) {
        self.windowNanos = windowNanos
    }

    mutating func recordChunk(byteCount: Int, at now: UInt64) {
        if windowStart == nil { windowStart = now }
        bytes += byteCount
        chunks += 1
    }

    mutating func recordFeed(durationNanos: UInt64, at now: UInt64) {
        if windowStart == nil { windowStart = now }
        flushes += 1
        feedNanos += durationNanos
        maxFeedNanos = max(maxFeedNanos, durationNanos)
    }

    mutating func recordEcho(_ sample: EchoSample) {
        echoes.append(sample)
    }

    /// Resumen de la ventana si ya pasó `windowNanos` desde su primer dato; la reinicia.
    mutating func summaryIfDue(at now: UInt64) -> TerminalPerfSummary? {
        guard let start = windowStart, now >= start, now - start >= windowNanos else { return nil }
        let network = echoes.map { Self.millis($0.networkNanos) }
        let local = echoes.map { Self.millis($0.localNanos) }
        let summary = TerminalPerfSummary(
            windowMillis: Int(Self.millis(now - start)),
            bytes: bytes,
            chunks: chunks,
            flushes: flushes,
            feedMillisTotal: Self.millis(feedNanos),
            feedMillisMax: Self.millis(maxFeedNanos),
            echoCount: echoes.count,
            echoNetworkP50: Self.percentile(network, 0.5),
            echoNetworkP95: Self.percentile(network, 0.95),
            echoLocalP50: Self.percentile(local, 0.5),
            echoLocalP95: Self.percentile(local, 0.95)
        )
        self = TerminalPerfStats(windowNanos: windowNanos)
        return summary
    }

    static func millis(_ nanos: UInt64) -> Double {
        Double(nanos) / 1_000_000
    }

    /// Percentil por rango más cercano; `nil` sin muestras.
    static func percentile(_ values: [Double], _ fraction: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((fraction * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }
}
