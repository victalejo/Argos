//
//  TmuxHistoryScroll.swift
//  ArgosCore
//
//  Desplazar el historial de tmux con el dedo cuando tmux NO tiene el ratón activo
//  (`mouse off`). tmux pinta en la pantalla alternativa, así que el terminal local no
//  tiene historial propio y la rueda no llega a tmux: el gesto no hacía nada. En ese
//  caso el iPhone mueve el historial con órdenes de tmux por un canal aparte (modo copia
//  y `scroll-up`/`scroll-down`), sin tocar la configuración del usuario.
//
//  Las órdenes van de una en una: lo que el dedo recorre mientras otra está en camino se
//  acumula y sale en la siguiente, así un arrastre largo no encola decenas de canales.
//

import Foundation

/// Cola de líneas por desplazar (positivo = hacia lo anterior). Lógica pura.
struct TmuxScrollQueue: Equatable, Sendable {
    /// Tope de líneas por orden (un gesto brusco no salta medio historial de golpe).
    static let maxLinesPerCommand = 500

    private(set) var pending = 0
    private(set) var inFlight = false

    /// Suma `lines`; devuelve las líneas a enviar ya si no hay otra orden en camino.
    mutating func add(_ lines: Int) -> Int? {
        pending += lines
        guard !inFlight else { return nil }
        return dispatch()
    }

    /// Terminó la orden en camino: devuelve lo acumulado mientras tanto, si hay.
    mutating func finished() -> Int? {
        inFlight = false
        return dispatch()
    }

    private mutating func dispatch() -> Int? {
        guard pending != 0 else { return nil }
        let lines = max(-Self.maxLinesPerCommand, min(Self.maxLinesPerCommand, pending))
        pending -= lines
        inFlight = true
        return lines
    }
}

enum TmuxHistoryScroll {

    /// Script (sh POSIX) que desplaza `lines` líneas el panel activo de `session`.
    /// Hacia arriba entra en modo copia si hace falta (`-e`: sale solo al volver al
    /// final); hacia abajo solo actúa si ya está en un modo. Nunca falla: si el panel
    /// está en otro modo o la sesión ya no existe, no hace nada.
    static func script(session: String, lines: Int) -> String? {
        guard lines != 0 else { return nil }
        let count = abs(lines)
        let target = "t=" + ShellQuoting.singleQuoted(TerminalPaneTarget(session: session, window: nil).tmuxTarget)
        let inMode = "[ \"$(tmux -u display -p -t \"$t\" '#{pane_in_mode}' 2>/dev/null)\" = 1 ]"
        let enter = lines > 0
            ? "\(inMode) || tmux -u copy-mode -e -t \"$t\" 2>/dev/null || exit 0"
            : "\(inMode) || exit 0"
        let order = lines > 0 ? "scroll-up" : "scroll-down"
        return [
            target,
            enter,
            "tmux -u send-keys -t \"$t\" -X -N \(count) \(order) 2>/dev/null",
            "exit 0",
        ].joined(separator: "\n")
    }
}
