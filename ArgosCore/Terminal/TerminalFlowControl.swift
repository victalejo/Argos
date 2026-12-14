//
//  TerminalFlowControl.swift
//  ArgosCore
//
//  Contrapresión del terminal en vivo: como un terminal nativo, Argos deja de leer del
//  canal SSH cuando aún no ha pintado lo recibido. Con la lectura parada no se renueva la
//  ventana del canal (128 KiB en swift-nio-ssh), el servidor deja de mandar, tmux ve que
//  su cliente va lento y SE SALTA lo intermedio para repintar solo el estado final, en
//  vez de mandarlo todo y que las teclas esperen detrás de segundos de salida atrasada.
//
//  Reparto: el lector del PTY llama a `received` con cada bloque y solo pide otra lectura
//  si lo pendiente no pasa de `highWater`; quien pinta llama a `painted`, y al bajar de
//  `lowWater` se reanuda la lectura aparcada. `read` lo pone el lector (pide una lectura
//  al canal; ver `SSHTerminalSession`).
//

import Foundation
import os

/// Lógica pura de la ventana (sin cerrojo ni canal, para probarla).
struct TerminalFlowWindow: Equatable, Sendable {
    static let defaultHighWater = 16 * 1024
    static let defaultLowWater = 4 * 1024

    let highWater: Int
    let lowWater: Int
    /// Bytes recibidos que aún no se han pintado.
    private(set) var outstanding = 0
    /// La lectura está parada esperando a que se pinte.
    private(set) var parked = false

    init(highWater: Int = Self.defaultHighWater, lowWater: Int = Self.defaultLowWater) {
        self.highWater = max(1, highWater)
        self.lowWater = min(max(0, lowWater), self.highWater - 1)
    }

    /// Llegó un bloque. Devuelve si se puede pedir la siguiente lectura ya.
    mutating func received(_ byteCount: Int) -> Bool {
        outstanding += max(0, byteCount)
        guard outstanding < highWater else {
            parked = true
            return false
        }
        return !parked
    }

    /// Se pintaron (o descartaron) bytes. Devuelve si hay que reanudar la lectura.
    mutating func painted(_ byteCount: Int) -> Bool {
        outstanding = max(0, outstanding - max(0, byteCount))
        guard parked, outstanding <= lowWater else { return false }
        parked = false
        return true
    }
}

/// Envoltorio seguro entre hilos; la lectura se pide FUERA del cerrojo.
final class TerminalFlowControl: Sendable {
    private struct State: Sendable {
        var window: TerminalFlowWindow
        var read: (@Sendable () -> Void)?
    }

    private let state: OSAllocatedUnfairLock<State>

    init(highWater: Int = TerminalFlowWindow.defaultHighWater, lowWater: Int = TerminalFlowWindow.defaultLowWater) {
        state = OSAllocatedUnfairLock(initialState: State(window: TerminalFlowWindow(highWater: highWater, lowWater: lowWater)))
    }

    /// El lector engancha cómo pedir una lectura (y la pide una vez para arrancar).
    func attach(read: @escaping @Sendable () -> Void) {
        state.withLock { $0.read = read }
        read()
    }

    /// El canal se cerró: no se piden más lecturas.
    func detach() {
        state.withLock { $0.read = nil }
    }

    func received(byteCount: Int) {
        let read: (@Sendable () -> Void)? = state.withLock { state in
            state.window.received(byteCount) ? state.read : nil
        }
        read?()
    }

    func painted(byteCount: Int) {
        let read: (@Sendable () -> Void)? = state.withLock { state in
            state.window.painted(byteCount) ? state.read : nil
        }
        read?()
    }

    var isParked: Bool { state.withLock { $0.window.parked } }
    var outstandingBytes: Int { state.withLock { $0.window.outstanding } }
}
