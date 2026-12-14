//
//  SSHTerminalSession.swift
//  Argos
//
//  Fase 2: abre un PTY sobre SSH (Citadel) y dentro corre `tmux attach -t <sesión>`,
//  conectando el flujo bidireccional entre el PTY remoto y el TerminalView local.
//
//  API REAL de Citadel/NIOSSH utilizada (leída del código fuente de los paquetes):
//   - SSHClient.withPTY(_:environment:perform:)              (Citadel/TTY/Client/TTY.swift)
//        · `inbound: TTYOutput`  -> AsyncSequence de `ExecCommandOutput` (.stdout/.stderr)
//        · `outbound: TTYStdinWriter`
//   - TTYStdinWriter.write(_ buffer: ByteBuffer)             -> escribe en el stdin del PTY
//   - TTYStdinWriter.changeSize(cols:rows:pixelWidth:pixelHeight:)
//        · internamente dispara SSHChannelRequestEvent.WindowChangeRequest (window-change)
//   - SSHChannelRequestEvent.PseudoTerminalRequest(...)      (swift-nio-ssh)
//   - SSHTerminalModes([.ECHO: 1, ...])                      (swift-nio-ssh)
//
//  NOTA macOS 15: `withPTY` y `TTYOutput` están marcados @available(macOS 15.0, *);
//  por eso el deployment target del proyecto es macOS 15.
//

import Foundation
import os
@preconcurrency import Citadel
import NIOCore   // ByteBuffer
import NIOSSH    // SSHChannelRequestEvent, SSHTerminalModes

/// Evento que viaja desde el TerminalView (UI) hacia el PTY remoto.
///
/// Es `Sendable` para poder cruzar la frontera del actor `SSHService` a través de
/// un `AsyncStream`.
enum TerminalControlEvent: Sendable {
    /// Bytes tecleados por el usuario que deben escribirse en el stdin del PTY.
    case input([UInt8])
    /// Nuevo tamaño del terminal (window-change) tras redimensionar el NSView.
    case resize(cols: Int, rows: Int)
}

extension SSHService {

    /// Abre un PTY interactivo sobre SSH y corre `tmux attach -t <sesión>` dentro.
    ///
    /// Conecta el flujo bidireccional:
    ///  - salida del PTY (stdout/stderr) -> `output` (la consume el TerminalView con `feed`)
    ///  - eventos de `control` (teclas / resize) -> stdin del PTY / window-change
    ///
    /// Ciclo de vida (detach, NO kill):
    ///  - Cuando la `Task` que invoca este método se cancela (cambio de sesión / cierre
    ///    del detail), el bucle de lectura termina cooperativamente, el closure de
    ///    `withPTY` retorna y Citadel **cierra el canal**. Al cerrarse el PTY, el
    ///    `tmux attach` remoto recibe SIGHUP y tmux **desengancha a este cliente**; la
    ///    sesión de tmux sigue viva en el servidor (solo `tmux kill-session` la mataría).
    ///  - Si el usuario hace detach desde dentro de tmux, `tmux attach` termina, el shell
    ///    `exec`-utado sale, el PTY emite EOF y el bucle de lectura finaliza igualmente.
    ///
    /// - Parameters:
    ///   - name: nombre de la sesión tmux a la que adjuntarse.
    ///   - initialCols/initialRows: tamaño inicial del PTY (se corrige luego con resize).
    ///   - control: stream de teclas y cambios de tamaño provenientes del TerminalView.
    ///   - output: continuación a la que se entregan los bytes de salida del PTY.
    func attachTerminal(
        session name: String,
        initialCols: Int,
        initialRows: Int,
        control: AsyncStream<TerminalControlEvent>,
        output: AsyncStream<[UInt8]>.Continuation,
        flow: TerminalFlowControl?
    ) async throws {
        try await runPTY(
            launchCommand: TerminalAttach.command(session: name),
            attachingTo: name,
            initialCols: initialCols,
            initialRows: initialRows,
            control: control,
            output: output,
            flow: flow
        )
    }

    /// Abre un PTY y corre un comando arbitrario (no tmux), p. ej. `claude auth login`.
    /// Mismo flujo bidireccional que `attachTerminal`; al salir el comando, el PTY cierra.
    func attachCommand(
        command: String,
        initialCols: Int,
        initialRows: Int,
        control: AsyncStream<TerminalControlEvent>,
        output: AsyncStream<[UInt8]>.Continuation,
        flow: TerminalFlowControl?
    ) async throws {
        try await runPTY(
            launchCommand: command,
            attachingTo: nil,
            initialCols: initialCols,
            initialRows: initialRows,
            control: control,
            output: output,
            flow: flow
        )
    }

    /// Núcleo compartido: abre el PTY, hace `exec` del comando y conecta el flujo
    /// bidireccional PTY <-> UI. Lo usan `attachTerminal` (tmux) y `attachCommand`.
    ///
    /// Con `session` (attach de tmux), si el PTY termina tras decir tmux que esa sesión no
    /// existe, lanza `TerminalSessionMissingError` en lugar del fallo genérico del canal.
    private func runPTY(
        launchCommand: String,
        attachingTo session: String?,
        initialCols: Int,
        initialRows: Int,
        control: AsyncStream<TerminalControlEvent>,
        output: AsyncStream<[UInt8]>.Continuation,
        flow: TerminalFlowControl?
    ) async throws {
        let size = PTYSize.initial(cols: initialCols, rows: initialRows)

        let request = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: "xterm-256color",
            terminalCharacterWidth: size.cols,
            terminalRowHeight: size.rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([.ECHO: 1, .ICRNL: 1])
        )

        // Garantiza que el consumidor de salida (el feeder del TerminalView) termine
        // pase lo que pase con la conexión.
        defer { output.finish() }

        let monitor = OSAllocatedUnfairLock(initialState: TerminalAttachMonitor())
        func sessionWentMissing() -> Bool {
            session != nil && monitor.withLock { $0.sawMissingSession }
        }
        do {
            try await streamPTY(
                request: request,
                launchCommand: launchCommand,
                monitor: session == nil ? nil : monitor,
                control: control,
                output: output,
                flow: flow
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let session, sessionWentMissing() { throw TerminalSessionMissingError(session: session) }
            throw error
        }
        if let session, sessionWentMissing() { throw TerminalSessionMissingError(session: session) }
    }

    /// Abre el PTY en una conexión dedicada y bombea salida y teclas hasta que termina.
    private func streamPTY(
        request: SSHChannelRequestEvent.PseudoTerminalRequest,
        launchCommand: String,
        monitor: OSAllocatedUnfairLock<TerminalAttachMonitor>?,
        control: AsyncStream<TerminalControlEvent>,
        output: AsyncStream<[UInt8]>.Continuation,
        flow: TerminalFlowControl?
    ) async throws {
        // Conexión dedicada: evita agotar el `MaxSessions` de la conexión compartida.
        // La actividad se anota con cada salida: un terminal con tráfico no se sondea.
        let openStart = DispatchTime.now().uptimeNanoseconds
        try await withDedicatedClient { client, activity in
            let connected = DispatchTime.now().uptimeNanoseconds
            Log.terminalSignposter.emitEvent("sshConnected")
            try await client.withPTY(request) { inbound, outbound in
                let ptyReady = DispatchTime.now().uptimeNanoseconds
                Log.terminalSignposter.emitEvent("ptyReady")
                let connectMs = String(format: "%.0f", TerminalPerfStats.millis(connected &- openStart))
                let ptyMs = String(format: "%.0f", TerminalPerfStats.millis(ptyReady &- connected))
                Log.terminal.debug("perf apertura: conexión SSH \(connectMs, privacy: .public) ms, PTY \(ptyMs, privacy: .public) ms")
                // Contrapresión: con la lectura en manual, el canal solo entrega (y renueva
                // su ventana) cuando quien pinta lo pide. Sin canal accesible, se lee sin
                // pausa como antes.
                if let flow, let channel = Self.ptyChannel(of: outbound) {
                    try await channel.setOption(ChannelOptions.autoRead, value: false).get()
                    flow.attach { channel.read() }
                }
                defer { flow?.detach() }
                // `exec` reemplaza el shell del PTY por el comando, para que al terminar este
                // (detach de tmux, o fin de `claude auth login`) el canal se cierre limpiamente.
                let command = "exec \(launchCommand)\n"
                try await outbound.write(ByteBuffer(string: command))

                try await withThrowingTaskGroup(of: Void.self) { group in
                    // PTY -> TerminalView: reenvía cada chunk de salida.
                    group.addTask {
                        for try await chunk in inbound {
                            activity.touch()
                            switch chunk {
                            case .stdout(let buffer), .stderr(let buffer):
                                if let bytes = buffer.getBytes(
                                    at: buffer.readerIndex,
                                    length: buffer.readableBytes
                                ), !bytes.isEmpty {
                                    monitor?.withLock { $0.consume(bytes) }
                                    output.yield(bytes)
                                    flow?.received(byteCount: bytes.count)
                                }
                            }
                        }
                    }

                    // TerminalView -> PTY: teclas a stdin y resize a window-change.
                    // Tragamos errores aquí: si el canal se está cerrando perdiendo la
                    // carrera, no queremos enmascarar la causa real (EOF del lector).
                    group.addTask {
                        do {
                            for await event in control {
                                switch event {
                                case .input(let bytes):
                                    try await outbound.write(ByteBuffer(bytes: bytes))
                                case .resize(let cols, let rows):
                                    // Tamaños transitorios del layout (p. ej. 2x1) tumban zsh.
                                    guard PTYSize.isUsable(cols: cols, rows: rows) else { continue }
                                    try await outbound.changeSize(
                                        cols: cols,
                                        rows: rows,
                                        pixelWidth: 0,
                                        pixelHeight: 0
                                    )
                                }
                            }
                        } catch is CancellationError {
                            // Cancelación cooperativa: fin normal del trabajo de escritura.
                        } catch {
                            // El canal suele estar cerrándose (lo habitual), pero podría ser
                            // un error real de protocolo/backpressure: lo registramos en vez
                            // de tragarlo en silencio para poder diagnosticar un PTY mudo.
                            Log.terminal.debug("Fin de escritura al PTY: \(String(describing: error), privacy: .public)")
                        }
                    }

                    // En cuanto una rama termina (EOF del PTY, o cancelación), paramos la otra.
                    // `withPTY` cerrará el canal al retornar -> detach (la sesión tmux persiste).
                    _ = try await group.next()
                    group.cancelAll()
                }
            }
        }
    }


    /// El canal del PTY: Citadel lo guarda en `TTYStdinWriter.channel` (`internal`). Se lee
    /// por reflexión para poder frenar la lectura; si una versión futura lo renombra, se
    /// devuelve `nil` y el terminal sigue funcionando sin contrapresión.
    static func ptyChannel(of outbound: TTYStdinWriter) -> Channel? {
        let channel = Mirror(reflecting: outbound).children.first { $0.label == "channel" }?.value as? Channel
        if channel == nil {
            Log.terminal.error("Sin acceso al canal del PTY: el terminal funciona sin contrapresión")
        }
        return channel
    }
}
