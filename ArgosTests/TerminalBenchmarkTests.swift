//
//  TerminalBenchmarkTests.swift
//  ArgosTests
//
//  Banco de pruebas del terminal en vivo del Mac contra el sshd REAL de pruebas y tmux:
//  el `LiveTerminalController` de la app, con su `TerminalView` de SwiftTerm en una
//  ventana, conectado por SSH a una sesión tmux. Mide apertura, eco de teclas (en reposo
//  y con salida a chorro), una carga de salida masiva y los tirones del hilo principal
//  (un latido cada 1 ms: cada hueco grande es un fotograma o una tecla que esperan).
//
//  Solo corre si se pide (además del entorno de `IntegrationSSHD`):
//    eval "$(scripts/sshd-test-start.sh | sed 's/^/export TEST_RUNNER_/')"
//    TEST_RUNNER_ARGOS_TERMINAL_BENCH=1 xcodebuild test -scheme Argos \
//      -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
//      -only-testing:ArgosTests/TerminalBenchmarkTests
//  Los resultados salen en líneas «BENCH …» del log de xcodebuild.
//

import AppKit
import Foundation
import Testing
@testable import Argos

enum TerminalBench {
    static var enabled: Bool {
        IntegrationSSHD.enabled && ProcessInfo.processInfo.environment["ARGOS_TERMINAL_BENCH"] != nil
    }

    static func nowNanos() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func millis(_ nanos: UInt64) -> Double { Double(nanos) / 1_000_000 }

    static func format(_ value: Double) -> String { String(format: "%.1f", value) }

    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        let rank = Int((fraction * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }

    static func report(_ line: String) {
        print("BENCH \(line)")
    }
}

/// Lo que va llegando al terminal (ya pintado: `onOutput` se llama tras el `feed`).
@MainActor
final class TerminalBenchOutput {
    private(set) var firstOutputAt: UInt64?
    private(set) var bytes = 0
    private var recent: [UInt8] = []
    private var watched: String?
    private(set) var seenAt: UInt64?

    func ingest(_ chunk: [UInt8]) {
        let now = TerminalBench.nowNanos()
        if firstOutputAt == nil { firstOutputAt = now }
        bytes += chunk.count
        guard let watched, seenAt == nil else { return }
        recent.append(contentsOf: chunk)
        if recent.count > 16_384 { recent.removeFirst(recent.count - 8_192) }
        if String(decoding: recent, as: UTF8.self).contains(watched) { seenAt = now }
    }

    /// Empieza a vigilar `marker` (olvida lo anterior).
    func watch(_ marker: String) {
        watched = marker
        recent.removeAll(keepingCapacity: true)
        seenAt = nil
    }
}

/// Latido del hilo principal cada 1 ms: los huecos miden cuánto se bloquea.
@MainActor
final class MainThreadHeartbeat {
    private var timer: DispatchSourceTimer?
    private var last: UInt64 = 0
    private(set) var gaps: [Double] = []

    func start() {
        gaps.removeAll()
        last = TerminalBench.nowNanos()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(1), leeway: .microseconds(100))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = TerminalBench.nowNanos()
                self.gaps.append(TerminalBench.millis(now - self.last))
                self.last = now
            }
        }
        timer.resume()
        self.timer = timer
    }

    func stop() -> String {
        timer?.cancel()
        timer = nil
        let over16 = gaps.filter { $0 > 16.7 }.count
        let over50 = gaps.filter { $0 > 50 }.count
        return "hilo principal: hueco máx \(TerminalBench.format(gaps.max() ?? 0)) ms, "
            + "p99 \(TerminalBench.format(TerminalBench.percentile(gaps, 0.99))) ms, "
            + "huecos >16.7 ms: \(over16), >50 ms: \(over50)"
    }
}

@Suite("Banco de pruebas del terminal (sshd real)", .enabled(if: TerminalBench.enabled), .serialized)
@MainActor
struct TerminalBenchmarkTests {

    private static let session = "bench-\(UUID().uuidString.prefix(6).lowercased())"

    @Test("Apertura, eco, salida masiva y tirones del hilo principal", .timeLimit(.minutes(10)))
    func benchmark() async throws {
        IntegrationSSHD.forgetHostKey()
        let service = IntegrationSSHD.service()
        defer {
            Task {
                _ = try? await service.runAgentScript("tmux kill-session -t \(Self.session) 2>/dev/null; true")
                await service.disconnect()
                IntegrationSSHD.forgetHostKey()
            }
        }
        _ = try await service.runAgentScript("tmux -u new-session -d -s \(Self.session) -x 140 -y 45 sh")

        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 40, y: 40, width: 1100, height: 760),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.title = "Argos · banco del terminal"
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        // 1) Apertura (3 veces): primera salida y terminal visible.
        var firstOutput: [Double] = []
        var visible: [Double] = []
        for _ in 0..<3 {
            let output = TerminalBenchOutput()
            let start = TerminalBench.nowNanos()
            let controller = LiveTerminalController(service: service, sessionName: Self.session)
            controller.onOutput = { output.ingest($0) }
            window.contentView = controller.terminalView
            let ok = await waitUntil(.seconds(20)) { controller.status == .connected }
            #expect(ok, "El terminal no llegó a conectarse")
            if let first = output.firstOutputAt { firstOutput.append(TerminalBench.millis(first - start)) }
            visible.append(TerminalBench.millis(TerminalBench.nowNanos() - start))
            controller.stop()
            try await Task.sleep(for: .milliseconds(300))
        }
        TerminalBench.report("apertura: primera salida \(firstOutput.map(TerminalBench.format)) ms; "
            + "visible \(visible.map(TerminalBench.format)) ms")

        // Terminal para el resto de medidas.
        let output = TerminalBenchOutput()
        let controller = LiveTerminalController(service: service, sessionName: Self.session)
        controller.onOutput = { output.ingest($0) }
        window.contentView = controller.terminalView
        #expect(await waitUntil(.seconds(20)) { controller.status == .connected })
        defer { controller.stop() }
        try await Task.sleep(for: .milliseconds(500))

        // 2) Eco en reposo: `cat` devuelve cada tecla (el TTY hace el eco).
        controller.sendText("cat > /dev/null\r")
        try await Task.sleep(for: .milliseconds(400))
        let idle = await measureEcho(controller, output, count: 40)
        TerminalBench.report("eco en reposo: " + idle)
        controller.sendText("\u{3}")
        try await Task.sleep(for: .milliseconds(300))

        // 3) Salida masiva: tiempo hasta ver la marca final, con el latido del hilo principal.
        let heartbeat = MainThreadHeartbeat()
        output.watch("BENCH-42END")
        let bytesBefore = output.bytes
        let loadStart = TerminalBench.nowNanos()
        heartbeat.start()
        controller.sendText("seq 1 400000; echo BENCH-$((40+2))END\r")
        let finished = await waitUntil(.seconds(120)) { output.seenAt != nil }
        let main = heartbeat.stop()
        #expect(finished, "No llegó la marca final de la salida masiva")
        let loadMillis = TerminalBench.millis((output.seenAt ?? TerminalBench.nowNanos()) - loadStart)
        TerminalBench.report("salida masiva (seq 1 400000): \(TerminalBench.format(loadMillis)) ms, "
            + "\(output.bytes - bytesBefore) B recibidos; \(main)")

        // 4) Eco con salida a chorro (lo que pasa mientras Claude Code escribe): un panel
        //    nuevo, sin el foco, inunda de salida; se teclea en el de `cat`, donde el eco
        //    se queda en pantalla (en el mismo panel la inundación lo sacaría de la vista).
        controller.sendText("cat > /dev/null\r")
        try await Task.sleep(for: .milliseconds(300))
        _ = try await service.runAgentScript(
            "tmux split-window -d -v -t \(Self.session) 'while :; do seq 1 3000; done'"
        )
        try await Task.sleep(for: .milliseconds(800))
        heartbeat.start()
        let busy = await measureEcho(controller, output, count: 40)
        let busyMain = heartbeat.stop()
        TerminalBench.report("eco con salida a chorro: \(busy); \(busyMain)")
        _ = try? await service.runAgentScript("tmux kill-pane -t \(Self.session).1 2>/dev/null; true")
        controller.sendText("\u{3}")
        try await Task.sleep(for: .milliseconds(300))
    }

    /// Teclea `%` (no aparece en secuencias de escape ni en la salida de `seq`) y mide
    /// hasta verlo pintado. Cada tecla espera a la anterior; las que no vuelven en 2 s
    /// cuentan como perdidas.
    private func measureEcho(
        _ controller: LiveTerminalController,
        _ output: TerminalBenchOutput,
        count: Int
    ) async -> String {
        var samples: [Double] = []
        var lost = 0
        for _ in 0..<count {
            output.watch("%")
            let start = TerminalBench.nowNanos()
            controller.sendText("%")
            if await waitUntil(.seconds(2), { output.seenAt != nil }), let seen = output.seenAt {
                samples.append(TerminalBench.millis(seen - start))
            } else {
                lost += 1
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return "p50 \(TerminalBench.format(TerminalBench.percentile(samples, 0.5))) ms, "
            + "p95 \(TerminalBench.format(TerminalBench.percentile(samples, 0.95))) ms, "
            + "máx \(TerminalBench.format(samples.max() ?? .nan)) ms, perdidas \(lost)/\(count)"
    }

    private func waitUntil(_ timeout: Duration, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return true
    }
}
