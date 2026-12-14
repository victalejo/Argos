//
//  TouchTerminalController.swift
//  ArgosiOS
//
//  Versión iOS de `LiveTerminalController`: une el `TerminalView` de SwiftTerm (UIKit)
//  con el PTY remoto (`tmux attach` vía SSHService).
//
//  iOS suspende la app en segundo plano y el SSH muere; la sesión tmux sigue viva en
//  el servidor. Por eso el controlador se puede `reconnect()`ar al volver a primer
//  plano: reabre el PTY y tmux repinta la pantalla tal como estaba. Si la conexión se
//  cae con la app delante, reintenta solo (`ReconnectPolicy`: 1-2-4-8-15-30 s), salvo
//  que el fallo exija una acción del usuario (huella, credenciales, sesión que ya no
//  existe), y en cuanto vuelve la red.
//
//  La salida se pinta como en el Mac: un lector fuera del hilo principal la junta
//  (`TerminalOutputCoalescer`, sin descartes) y se pinta por trozos, con contrapresión
//  hacia el SSH (`TerminalFlowControl`). Cada conexión usa su propio agrupador y control
//  de flujo, para que los bytes de una conexión vieja no se pinten en la nueva.
//

import Foundation
import Observation
import SwiftTerm
import UIKit

@MainActor
@Observable
final class TouchTerminalController: TerminalViewDelegate {

    let terminalView: TerminalView
    private(set) var status: LiveTerminalStatus = .connecting
    /// Aviso breve sobre el terminal («Copiado», un error).
    private(set) var notice: TerminalNotice?
    /// Cola de subidas (imágenes pegadas, fotos y archivos adjuntos) con su progreso.
    let uploads: TerminalUploadQueue
    /// Reintento automático programado tras una caída (`nil` si no hay).
    private(set) var pendingRetry: PendingRetry?

    struct PendingRetry: Equatable {
        /// Número del reintento (1 = el primero).
        let attempt: Int
        let maxAttempts: Int
        let fireDate: Date
    }

    private let service: any SSHServicing
    private let sessionName: String
    /// El último intento dijo que la sesión ya no existe en el servidor (no se reintenta:
    /// la pantalla ofrece iniciar el proyecto).
    private(set) var isSessionMissing = false

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var revealTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    /// Se incrementa en cada `start()`/`stop()`. Una tarea de PTY solo puede tocar el
    /// estado si su generación sigue siendo la actual: así una conexión vieja que
    /// termina tarde (tras `reconnect()`) no marca como caída a la nueva.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var controlStream: AsyncStream<TerminalControlEvent>
    @ObservationIgnored private var controlContinuation: AsyncStream<TerminalControlEvent>.Continuation
    @ObservationIgnored private let policy: ReconnectPolicy
    /// Fallos seguidos desde la última conexión buena.
    @ObservationIgnored private var failedAttempts = 0
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var pendingOutput = TerminalOutputCoalescer()
    @ObservationIgnored private var flow = TerminalFlowControl()
    private let perf = TerminalPerfProbe()
    /// Desplazamiento del historial de tmux sin ratón (una orden en camino a la vez).
    @ObservationIgnored private var historyScroll = TmuxScrollQueue()

    init(
        service: any SSHServicing,
        sessionName: String,
        fontSize: CGFloat = TerminalAppearance.defaultFontSize,
        policy: ReconnectPolicy = .standard
    ) {
        self.service = service
        self.sessionName = sessionName
        self.policy = policy
        self.uploads = TerminalUploadQueue(service: service)
        (controlStream, controlContinuation) = AsyncStream<TerminalControlEvent>.makeStream()
        terminalView = ScrollingTerminalView(frame: .zero, font: TerminalAppearance.font(size: fontSize))
        // Paleta xterm estándar (ver `LiveTerminalController` del Mac): la generada por
        // SwiftTerm a partir del tema rompe el contraste de las TUI con colores absolutos.
        terminalView.getTerminal().ansi256PaletteStrategy = .xterm
        TerminalAppearance.apply(to: terminalView)
        terminalView.terminalDelegate = self
        installKeyBar()
        uploads.onUploaded = { [weak self] remotePath in
            self?.send(Array((remotePath + " ").utf8))
        }
        start()
    }

    /// Barra de teclas propia (sustituye a la de SwiftTerm) y pellizco para la letra.
    private func installKeyBar() {
        let bar = TerminalKeyBar(terminalView: terminalView)
        bar.onSend = { [weak self] bytes in self?.send(bytes) }
        terminalView.inputAccessoryView = bar
        (terminalView as? ScrollingTerminalView)?.onFontSizeChange = { size in
            UserDefaults.standard.set(size, forKey: TerminalAppearance.fontSizeKey)
        }
        (terminalView as? ScrollingTerminalView)?.onHistoryScroll = { [weak self] lines in
            self?.scrollHistory(lines: lines)
        }
    }

    /// Muestra u oculta el teclado del sistema.
    func toggleKeyboard() {
        if terminalView.isFirstResponder {
            _ = terminalView.resignFirstResponder()
        } else {
            _ = terminalView.becomeFirstResponder()
        }
    }

    // MARK: - Ciclo de vida

    private func start() {
        guard task == nil else { return }
        generation += 1
        let current = generation
        status = .connecting
        isSessionMissing = false

        // Sin descartes: perder un bloque en mitad de una secuencia de escape corrompe la
        // pantalla. El lector lo vuelca enseguida en `pendingOutput`, que tiene su tope.
        let (outputStream, outputCont) = AsyncStream<[UInt8]>.makeStream()
        let terminal = terminalView.getTerminal()
        let cols = max(terminal.cols, 20)
        let rows = max(terminal.rows, 5)
        let service = self.service
        let name = self.sessionName
        let control = self.controlStream
        let pendingOutput = TerminalOutputCoalescer()
        let flow = TerminalFlowControl()
        self.pendingOutput = pendingOutput
        self.flow = flow
        let perf = self.perf
        perf.openStarted()

        task = Task { [weak self] in
            // Lector fuera del hilo principal: junta los bloques y solo pide un vaciado
            // cuando no hay otro en camino (un salto y un `feed` por ráfaga).
            let reader = Task.detached(priority: .userInitiated) { [weak self] in
                for await bytes in outputStream {
                    perf.outputArrived(byteCount: bytes.count)
                    let result = pendingOutput.append(bytes)
                    if result.droppedBytes > 0 {
                        flow.painted(byteCount: result.droppedBytes)
                        Log.terminal.error("Salida del terminal descartada por exceso: \(result.droppedBytes, privacy: .public) B")
                    }
                    if result.scheduleFlush {
                        Task { @MainActor [weak self] in self?.flushOutput(generation: current) }
                    }
                }
            }
            do {
                try await service.attachTerminal(
                    session: name, initialCols: cols, initialRows: rows, control: control, output: outputCont, flow: flow
                )
                outputCont.finish()
                await reader.value
                self?.finish(error: nil, generation: current)
            } catch is CancellationError {
                // Parada normal (cerrar el terminal o pasar a segundo plano).
            } catch {
                outputCont.finish()
                await reader.value
                self?.finish(error: error, generation: current)
            }
            reader.cancel()
        }
    }

    /// Pinta lo pendiente (hasta `maxBytesPerFeed`) y, si queda más, se vuelve a encolar:
    /// entre trozo y trozo el hilo principal dibuja y atiende el teclado y los gestos.
    private func flushOutput(generation flushing: Int) {
        guard flushing == generation else { return }
        let (bytes, hasMore) = pendingOutput.take()
        if !bytes.isEmpty {
            perf.measureFeed(byteCount: bytes.count) {
                terminalView.feed(byteArray: bytes[...])
            }
            flow.painted(byteCount: bytes.count)
            scheduleReveal()
        }
        if hasMore {
            Task { @MainActor [weak self] in self?.flushOutput(generation: flushing) }
        }
    }

    /// Mueve el historial de tmux `lines` líneas (positivo = hacia lo anterior). Se usa
    /// cuando tmux no tiene el ratón activo y la rueda no le llega.
    private func scrollHistory(lines: Int) {
        guard let next = historyScroll.add(lines) else { return }
        runHistoryScroll(lines: next)
    }

    private func runHistoryScroll(lines: Int) {
        guard let script = TmuxHistoryScroll.script(session: sessionName, lines: lines) else { return }
        let service = self.service
        Task { @MainActor [weak self] in
            do {
                _ = try await service.runTerminalCommand(script)
            } catch {
                Log.terminal.error("No se pudo desplazar el historial de tmux: \(error.userMessage, privacy: .public)")
            }
            guard let self, let next = self.historyScroll.finished() else { return }
            self.runHistoryScroll(lines: next)
        }
    }

    /// Detach: cierra el canal (tmux desengancha este cliente; la sesión sigue viva).
    func stop() {
        _ = detach()
    }

    /// Como `stop()`, pero espera a que el canal se cierre de verdad (segundo plano:
    /// el FIN debe salir antes de que iOS congele la app).
    func stopAndWait() async {
        await detach()?.value
    }

    private func detach() -> Task<Void, Never>? {
        generation += 1
        cancelRetry()
        controlContinuation.finish()
        revealTask?.cancel()
        revealTask = nil
        let running = task
        running?.cancel()
        task = nil
        return running
    }

    /// Reabre el PTY (tras volver de segundo plano, «Reconectar» o un reintento).
    func reconnect() {
        reopen(resettingAttempts: true)
    }

    /// Botón «Reconectar»: además levanta el bloqueo de la conexión (credenciales o host
    /// key), que la reconexión automática respeta.
    func reconnectManually() {
        Task {
            await service.resetConnectionHealth()
            reconnect()
        }
    }

    /// Volvió la red: si el terminal estaba caído (o esperando un reintento), se
    /// reintenta ya, sin esperar al plazo.
    func networkDidReturn() {
        guard pendingRetry != nil || needsReconnect else { return }
        if case .ended = status { return }   // sesión cerrada en el servidor: nada que hacer
        Log.terminal.info("Volvió la red: se reconecta el terminal de \(self.sessionName, privacy: .public)")
        reconnect()
    }

    private func reopen(resettingAttempts: Bool) {
        if resettingAttempts { failedAttempts = 0 }
        stop()
        (controlStream, controlContinuation) = AsyncStream<TerminalControlEvent>.makeStream()
        terminalView.getTerminal().resetToInitialState()
        start()
        let terminal = terminalView.getTerminal()
        controlContinuation.yield(.resize(cols: terminal.cols, rows: terminal.rows))
    }

    /// `true` si el PTY ya no está vivo y hay que reconectar al volver a primer plano.
    var needsReconnect: Bool {
        switch status {
        case .ended, .failed: return true
        case .connecting, .connected: return task == nil
        }
    }

    /// Envía texto o secuencias (p. ej. desde la barra de atajos) al PTY.
    func send(_ bytes: [UInt8]) {
        controlContinuation.yield(.input(bytes))
    }

    /// Pega texto respetando el modo «bracketed paste» de la app remota: así un texto
    /// con saltos de línea no se ejecuta línea a línea en el shell.
    func paste(_ text: String) {
        let bytes = Array(text.utf8)
        if terminalView.getTerminal().bracketedPasteMode {
            send(Array("\u{1B}[200~".utf8) + bytes + Array("\u{1B}[201~".utf8))
        } else {
            send(bytes)
        }
    }

    // MARK: - Portapapeles, imágenes y archivos

    /// Pega lo que haya en el portapapeles: una imagen se sube al servidor y se escribe
    /// su ruta (como al pegar en el Mac); el texto se pega tal cual.
    func pasteFromClipboard() {
        let pasteboard = UIPasteboard.general
        if pasteboard.hasImages, let image = pasteboard.image, let png = image.pngData() {
            uploads.enqueue([.pastedImage(png, fileExtension: "png")])
        } else if let text = pasteboard.string {
            paste(text)
        } else {
            show(.failed(String(localized: "El portapapeles está vacío.")))
        }
    }

    /// Sube un archivo o foto al servidor (ruta privada en /tmp) y escribe su ruta en el
    /// prompt, para que la app remota (p. ej. Claude Code) la lea.
    /// Si hay otra subida en curso, espera su turno en la cola.
    func attach(data: Data, fileName: String) {
        uploads.enqueue([.attachment(data, fileName: fileName)])
    }

    /// Texto del panel activo con su historial, para seleccionarlo con iOS.
    func capturedText() async throws -> String {
        try await service.capturePaneText(session: sessionName)
    }

    func show(_ newNotice: TerminalNotice) {
        notice = newNotice
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: newNotice.duration)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    private func scheduleReveal() {
        guard status == .connecting, revealTask == nil else { return }
        let current = generation
        revealTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.generation == current, self.status == .connecting else { return }
            self.status = .connected
            self.failedAttempts = 0
            self.perf.revealed()
        }
    }

    private func finish(error: Error?, generation finished: Int) {
        guard finished == generation else { return }
        task = nil
        guard let error else {
            status = .ended
            return
        }
        isSessionMissing = error is TerminalSessionMissingError
        status = .failed(error.userMessage)
        switch policy.decision(after: error, attempt: failedAttempts) {
        case .retry(let delay):
            scheduleRetry(after: delay)
        case .giveUp(let reason):
            Log.terminal.notice("Terminal de \(self.sessionName, privacy: .public) sin reintento automático (\(String(describing: reason), privacy: .public)): \(error.userMessage, privacy: .public)")
        }
    }

    // MARK: - Reintento automático

    private func scheduleRetry(after delay: Duration) {
        cancelRetry()
        failedAttempts += 1
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        pendingRetry = PendingRetry(
            attempt: failedAttempts, maxAttempts: policy.maxAttempts, fireDate: Date().addingTimeInterval(seconds)
        )
        retryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, self.pendingRetry != nil else { return }
            self.retryTask = nil
            self.reopen(resettingAttempts: false)
        }
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
        pendingRetry = nil
    }

    // MARK: - TerminalViewDelegate

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        // Sin los atributos DA1 que harían a tmux desplazar con márgenes (lento en
        // SwiftTerm); ver `TerminalQueryReplyFilter`.
        let bytes = Array(TerminalQueryReplyFilter.filtered(data))
        if TerminalQueryReplyFilter.primaryAttributes(in: data) == nil { perf.keyPressed() }
        MainActor.assumeIsolated { controlContinuation.yield(.input(bytes)) }
    }

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { controlContinuation.yield(.resize(cols: newCols, rows: newRows)) }
    }

    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        MainActor.assumeIsolated {
            UIPasteboard.general.string = text
            show(.copied)
        }
    }

    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        MainActor.assumeIsolated { UIApplication.shared.open(url) }
    }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// Aviso breve que se muestra sobre el terminal.
enum TerminalNotice: Equatable {
    case copied
    case failed(String)

    var text: String {
        switch self {
        case .copied: return String(localized: "Copiado")
        case .failed(let message): return message
        }
    }

    var symbolName: String {
        switch self {
        case .copied: return "doc.on.doc.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    var duration: Duration {
        switch self {
        case .failed: return .seconds(5)
        case .copied: return .seconds(2)
        }
    }
}

/// Tipografía y colores del terminal en iPhone/iPad.
enum TerminalAppearance {
    static let defaultFontSize: CGFloat = 12
    static let fontSizeKey = "terminal.fontSize"

    static func font(size: CGFloat) -> UIFont {
        UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func apply(to view: TerminalView) {
        view.nativeBackgroundColor = UIColor(white: 0.07, alpha: 1)
        view.nativeForegroundColor = UIColor(white: 0.92, alpha: 1)
        view.backgroundColor = view.nativeBackgroundColor
        view.keyboardAppearance = .dark
        view.optionAsMetaKey = UserDefaults.standard.bool(forKey: optionAsMetaKey)
    }

    /// «Opción como Meta» (teclado físico). Desactivado por defecto: con un teclado
    /// español `@ # [ ] { } \ | ~` van con Opción, y como Meta no se podrían escribir.
    static let optionAsMetaKey = "terminal.optionAsMeta"
}
