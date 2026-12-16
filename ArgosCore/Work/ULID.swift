//
//  ULID.swift
//  ArgosCore
//
//  Identificador de los eventos y las tareas del log de trabajo (Argos 3.0): 48 bits de
//  milisegundos y 80 aleatorios en base32 de Crockford (https://github.com/ulid/spec).
//  Se ordena por tiempo comparando el texto y es único sin coordinar dispositivos ni
//  servidores. Lógica pura.
//

import Foundation

struct ULID: Hashable, Comparable, Sendable, CustomStringConvertible {

    static let length = 26
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)
    /// Milisegundos máximos representables (48 bits).
    private static let maxMilliseconds: UInt64 = (1 << 48) - 1

    let string: String

    var description: String { string }

    /// Valida un ULID leído del servidor: 26 caracteres de Crockford en mayúsculas y sin
    /// desbordar los 48 bits de tiempo (el primer carácter va de 0 a 7).
    init?(_ string: String) {
        let bytes = Array(string.utf8)
        guard bytes.count == Self.length,
              bytes.allSatisfy({ Self.alphabet.contains($0) }),
              let first = bytes.first, first <= UInt8(ascii: "7")
        else { return nil }
        self.string = string
    }

    /// ULID nuevo con la hora y la aleatoriedad dadas (inyectables en tests).
    init<G: RandomNumberGenerator>(date: Date = Date(), using generator: inout G) {
        let seconds = max(0, date.timeIntervalSince1970)
        let milliseconds = min(UInt64(seconds * 1000), Self.maxMilliseconds)
        var chars = [UInt8](repeating: 0, count: Self.length)
        for index in 0..<10 {
            let shift = UInt64(5 * (9 - index))
            chars[index] = Self.alphabet[Int((milliseconds >> shift) & 31)]
        }
        // 80 bits aleatorios = 16 grupos de 5 bits.
        var high = UInt64(truncatingIfNeeded: generator.next()) & 0xFFFF
        var low = generator.next()
        for index in stride(from: Self.length - 1, through: 10, by: -1) {
            chars[index] = Self.alphabet[Int(low & 31)]
            low = (low >> 5) | ((high & 31) << 59)
            high >>= 5
        }
        self.string = String(decoding: chars, as: UTF8.self)
    }

    init(date: Date = Date()) {
        var generator = SystemRandomNumberGenerator()
        self.init(date: date, using: &generator)
    }

    /// Momento en que se creó (precisión de milisegundos).
    var date: Date {
        var milliseconds: UInt64 = 0
        for byte in string.utf8.prefix(10) {
            let value = UInt64(Self.alphabet.firstIndex(of: byte) ?? 0)
            milliseconds = (milliseconds << 5) | value
        }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    static func < (lhs: ULID, rhs: ULID) -> Bool { lhs.string < rhs.string }
}

extension ULID: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let value = ULID(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "ULID no válido.")
        }
        self = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}
