//
//  TerminalQueryReplyFilterTests.swift
//  ArgosTests
//

import Testing
@testable import Argos

@Suite("Respuesta DA1 sin márgenes para tmux")
struct TerminalQueryReplyFilterTests {

    private func bytes(_ text: String) -> ArraySlice<UInt8> { ArraySlice(Array(text.utf8)) }

    @Test func quitaDesplazamientoHorizontalYEdicionRectangular() {
        // Respuesta real de SwiftTerm 1.18 con nombre «xterm-256color».
        let reply = bytes("\u{1b}[?65;1;2;6;21;22;17;28c")
        #expect(TerminalQueryReplyFilter.filtered(reply) == bytes("\u{1b}[?65;1;2;6;22;17c"))
    }

    @Test func conservaElRestoYElSixel() {
        let reply = bytes("\u{1b}[?65;4;1;2;6;21;22;17;28c")
        #expect(TerminalQueryReplyFilter.filtered(reply) == bytes("\u{1b}[?65;4;1;2;6;22;17c"))
    }

    @Test func respuestasSinEsasCapacidadesPasanIntactas() {
        let reply = bytes("\u{1b}[?1;2c")
        #expect(TerminalQueryReplyFilter.filtered(reply) == reply)
    }

    @Test(arguments: [
        "a",                               // tecla
        "\u{1b}[A",                        // flecha
        "\u{1b}[>65;20;1c",                // DA2: no se toca
        "\u{1b}[?21c ",                    // con resto: no es una respuesta completa
        "\u{1b}[?;21c",                    // parámetro vacío
        "\u{1b}[?21;x28c",                 // basura
        "texto pegado con \u{1b}[?21;28c", // no empieza por ESC
    ])
    func loQueNoEsUnaRespuestaDA1PasaIntacto(_ text: String) {
        #expect(TerminalQueryReplyFilter.filtered(bytes(text)) == bytes(text))
    }

    @Test func funcionaConRodajasQueNoEmpiezanEnCero() {
        let whole = Array("xx\u{1b}[?65;21;28c".utf8)
        let slice = whole[2...]
        #expect(TerminalQueryReplyFilter.filtered(slice) == bytes("\u{1b}[?65c"))
    }
}
