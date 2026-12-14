//
//  TmuxHistoryScrollTests.swift
//  ArgosTests
//

import Testing
@testable import Argos

@Suite("Desplazar el historial de tmux sin ratón")
struct TmuxHistoryScrollTests {

    @Test func agrupaLoQueLlegaMientrasHayUnaOrdenEnCamino() {
        var queue = TmuxScrollQueue()
        let first = queue.add(3)
        #expect(first == 3)
        let second = queue.add(2)
        #expect(second == nil)
        let third = queue.add(4)
        #expect(third == nil)
        let next = queue.finished()
        #expect(next == 6)
        let none = queue.finished()
        #expect(none == nil)
        #expect(!queue.inFlight)
    }

    @Test func idaYVueltaSeCompensan() {
        var queue = TmuxScrollQueue()
        _ = queue.add(5)
        _ = queue.add(-2)
        _ = queue.add(2)
        let next = queue.finished()
        #expect(next == nil)
        #expect(queue.pending == 0)
    }

    @Test func limitaLasLineasPorOrden() {
        var queue = TmuxScrollQueue()
        let first = queue.add(-1200)
        #expect(first == -TmuxScrollQueue.maxLinesPerCommand)
        let next = queue.finished()
        #expect(next == -TmuxScrollQueue.maxLinesPerCommand)
        let last = queue.finished()
        #expect(last == -200)
    }

    @Test func haciaArribaEntraEnModoCopia() throws {
        let script = try #require(TmuxHistoryScroll.script(session: "web", lines: 4))
        #expect(script.contains("t='=web:'"))
        #expect(script.contains("copy-mode -e -t \"$t\""))
        #expect(script.contains("send-keys -t \"$t\" -X -N 4 scroll-up"))
    }

    @Test func haciaAbajoSoloSiYaEstaEnUnModo() throws {
        let script = try #require(TmuxHistoryScroll.script(session: "web", lines: -3))
        #expect(!script.contains("copy-mode"))
        #expect(script.contains("|| exit 0"))
        #expect(script.contains("-X -N 3 scroll-down"))
    }

    @Test func entrecomillaElNombreYNoHaceNadaConCero() throws {
        #expect(TmuxHistoryScroll.script(session: "a", lines: 0) == nil)
        let script = try #require(TmuxHistoryScroll.script(session: "it's", lines: 1))
        #expect(script.contains("t='=it'\\''s:'"))
    }
}
