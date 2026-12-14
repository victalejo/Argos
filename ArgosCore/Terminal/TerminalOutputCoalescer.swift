//
//  TerminalOutputCoalescer.swift
//  ArgosCore
//
//  Junta la salida del PTY que llega entre dos vueltas del hilo principal para pintarla
//  con UN `feed` en vez de uno por bloque de red. Sustituye al `AsyncStream` acotado con
//  `.bufferingNewest`, que ante ráfagas DESCARTABA bloques viejos: perder bytes en mitad
//  de una secuencia de escape deja la pantalla corrupta hasta el siguiente repintado.
//
//  Reparto: el lector del PTY (fuera del hilo principal) llama a `append`; solo cuando
//  el búfer pasa de vacío a con datos pide un vaciado, así una ráfaga de N bloques
//  cuesta UN salto al hilo principal. El vaciado toma como mucho `limit` bytes y, si
//  queda más, pide otro: entre medias el hilo principal puede dibujar y atender teclas.
//

import Foundation
import os

/// Lógica pura del búfer (sin cerrojo, para probarla).
struct TerminalOutputBuffer: Sendable {
    /// Tope de seguridad de lo pendiente. Bajo tmux el volumen lo marca el repintado de
    /// la pantalla (no el `cat` de un archivo entero), así que no debería alcanzarse.
    static let defaultMaxPendingBytes = 16 * 1024 * 1024

    struct AppendResult: Equatable, Sendable {
        /// Hay que programar un vaciado (no había ninguno pendiente).
        var scheduleFlush: Bool
        /// Bytes descartados por superar el tope (0 casi siempre).
        var droppedBytes: Int
    }

    let maxPendingBytes: Int
    private var chunks: [[UInt8]] = []
    private var head = 0
    private(set) var pendingBytes = 0
    private(set) var flushScheduled = false

    init(maxPendingBytes: Int = Self.defaultMaxPendingBytes) {
        self.maxPendingBytes = maxPendingBytes
    }

    mutating func append(_ bytes: [UInt8]) -> AppendResult {
        guard !bytes.isEmpty else { return AppendResult(scheduleFlush: false, droppedBytes: 0) }
        var dropped = 0
        if pendingBytes + bytes.count > maxPendingBytes {
            // El consumidor no da abasto: mejor perder lo viejo de golpe (y avisar en el
            // log) que crecer sin tope. Se conserva lo nuevo, que es lo que se ve.
            dropped = pendingBytes
            chunks.removeAll()
            head = 0
            pendingBytes = 0
        }
        chunks.append(bytes)
        pendingBytes += bytes.count
        let schedule = !flushScheduled
        flushScheduled = true
        return AppendResult(scheduleFlush: schedule, droppedBytes: dropped)
    }

    /// Toma bloques enteros hasta `limit` bytes (al menos uno aunque lo supere). Con
    /// `hasMore` el vaciado sigue programado: quien llama debe pedir otro.
    mutating func take(limit: Int) -> (bytes: [UInt8], hasMore: Bool) {
        var out: [UInt8] = []
        out.reserveCapacity(min(pendingBytes, max(limit, 0)))
        while head < chunks.count, out.isEmpty || out.count + chunks[head].count <= limit {
            out.append(contentsOf: chunks[head])
            head += 1
        }
        pendingBytes -= out.count
        if head == chunks.count {
            chunks.removeAll(keepingCapacity: true)
            head = 0
            flushScheduled = false
            return (out, false)
        }
        if head >= 64 {
            chunks.removeFirst(head)
            head = 0
        }
        return (out, true)
    }
}

/// Envoltorio seguro entre hilos de `TerminalOutputBuffer`.
final class TerminalOutputCoalescer: Sendable {
    /// Lo máximo que se pinta de una vez: unos milisegundos de análisis como mucho.
    static let maxBytesPerFeed = 64 * 1024

    private let buffer: OSAllocatedUnfairLock<TerminalOutputBuffer>

    init(maxPendingBytes: Int = TerminalOutputBuffer.defaultMaxPendingBytes) {
        buffer = OSAllocatedUnfairLock(initialState: TerminalOutputBuffer(maxPendingBytes: maxPendingBytes))
    }

    func append(_ bytes: [UInt8]) -> TerminalOutputBuffer.AppendResult {
        buffer.withLock { $0.append(bytes) }
    }

    func take(limit: Int = TerminalOutputCoalescer.maxBytesPerFeed) -> (bytes: [UInt8], hasMore: Bool) {
        buffer.withLock { $0.take(limit: limit) }
    }
}
