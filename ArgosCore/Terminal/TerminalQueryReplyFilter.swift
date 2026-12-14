//
//  TerminalQueryReplyFilter.swift
//  ArgosCore
//
//  Ajusta las respuestas del terminal a las consultas de capacidades antes de enviarlas
//  al servidor. SwiftTerm contesta a la consulta DA1 (`CSI c`) anunciando, entre otras,
//  «desplazamiento horizontal» (21) y «edición rectangular» (28); con eso tmux activa
//  `margins` y desplaza el texto con márgenes izquierdo/derecho (DECLRMM + DECSLRM).
//  En ese modo SwiftTerm copia CELDA A CELDA todas las filas de la región por cada línea
//  desplazada (filas × columnas por línea), y con salida continua (Claude Code, un
//  `tail -f`) el hilo principal no da abasto: pantalla a tirones y teclas que tardan.
//  Sin esas dos capacidades tmux desplaza con la región vertical normal, que SwiftTerm
//  resuelve moviendo líneas enteras.
//
//  Solo toca una respuesta DA1 completa y bien formada (`ESC [ ? n ; … c`); cualquier
//  otra cosa (teclas, pegados, otras respuestas) pasa intacta.
//

import Foundation

enum TerminalQueryReplyFilter {
    /// Capacidades DA1 que no se anuncian: 21 (desplazamiento horizontal) y 28 (edición
    /// rectangular), las que hacen que tmux active `margins` y `rectfill`.
    static let hiddenPrimaryAttributes: Set<String> = ["21", "28"]

    /// Longitud máxima de una respuesta DA1 que se reconoce (las reales rondan 30 bytes).
    private static let maxReplyLength = 96

    /// `bytes` sin las capacidades ocultas si es una respuesta DA1; si no, tal cual.
    static func filtered(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        guard let parameters = primaryAttributes(in: bytes) else { return bytes }
        let kept = parameters.filter { !hiddenPrimaryAttributes.contains($0) }
        guard kept.count != parameters.count else { return bytes }
        return ArraySlice(Array("\u{1b}[?\(kept.joined(separator: ";"))c".utf8))
    }

    /// ¿Es `bytes` una respuesta DA1 (`ESC [ ? n ; … c`)? Devuelve sus parámetros.
    static func primaryAttributes(in bytes: ArraySlice<UInt8>) -> [String]? {
        guard bytes.count >= 5, bytes.count <= maxReplyLength else { return nil }
        let start = bytes.startIndex
        guard bytes[start] == 0x1b, bytes[start + 1] == UInt8(ascii: "["),
              bytes[start + 2] == UInt8(ascii: "?"), bytes[bytes.endIndex - 1] == UInt8(ascii: "c")
        else { return nil }
        let body = bytes[(start + 3)..<(bytes.endIndex - 1)]
        guard !body.isEmpty,
              body.allSatisfy({ ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || $0 == UInt8(ascii: ";") })
        else { return nil }
        let parameters = String(decoding: body, as: UTF8.self)
            .split(separator: ";", omittingEmptySubsequences: false)
            .map(String.init)
        guard !parameters.contains(where: \.isEmpty) else { return nil }
        return parameters
    }
}
