//
//  ClaudeShowValidator.swift
//  ArgosCore
//
//  Antes de enseñar un archivo de `argos show` (lógica pura): el contenido tiene que ser lo
//  que dice su extensión (primeros bytes de PNG, JPEG, GIF, WebP, HEIC, TIFF, BMP, PDF, MP4/
//  MOV; texto sin NUL y en UTF-8) y un PDF, de un número de páginas razonable. El script ya
//  lo comprueba en el servidor, pero el servidor no es de fiar. HTML y SVG no se admiten
//  (podrían ejecutar contenido en Vista Rápida); el texto se enseña como texto.
//

import CoreGraphics
import Foundation

enum ClaudeShowValidator {

    enum Kind: Equatable, Sendable {
        case image
        case pdf
        case video
        case text
    }

    static let maxPDFPages = 300

    static func kind(ofExtension ext: String) -> Kind? {
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp": return .image
        case "pdf": return .pdf
        case "mov", "mp4": return .video
        case "txt", "md", "log", "csv", "json": return .text
        default: return nil
        }
    }

    /// `nil` si se puede enseñar; si no, por qué.
    static func problem(_ data: Data, fileExtension ext: String) -> String? {
        guard let kind = kind(ofExtension: ext) else { return String(localized: "tipo no admitido.") }
        guard data.count <= ClaudeNoteAttachment.maxBytes else { return String(localized: "es demasiado grande.") }
        guard matchesSignature(data, ext: ext) else { return String(localized: "el contenido no corresponde a su tipo.") }
        if kind == .pdf, let pages = pdfPageCount(data), pages > maxPDFPages {
            return String(localized: "el PDF tiene demasiadas páginas.")
        }
        if kind == .pdf, pdfPageCount(data) == nil { return String(localized: "el PDF no se puede abrir.") }
        return nil
    }

    static func matchesSignature(_ data: Data, ext: String) -> Bool {
        let bytes = [UInt8](data.prefix(12))
        func starts(_ prefix: [UInt8]) -> Bool { bytes.count >= prefix.count && Array(bytes.prefix(prefix.count)) == prefix }
        func ftyp() -> Bool { bytes.count >= 8 && Array(bytes[4..<8]) == Array("ftyp".utf8) }
        switch ext {
        case "png": return starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        case "jpg", "jpeg": return starts([0xFF, 0xD8, 0xFF])
        case "gif": return starts(Array("GIF87a".utf8)) || starts(Array("GIF89a".utf8))
        case "webp": return starts(Array("RIFF".utf8)) && bytes.count >= 12 && Array(bytes[8..<12]) == Array("WEBP".utf8)
        case "heic", "mov", "mp4": return ftyp()
        case "tiff": return starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A])
        case "bmp": return starts([0x42, 0x4D])
        case "pdf": return starts(Array("%PDF-".utf8))
        case "txt", "md", "log", "csv", "json": return !data.contains(0) && String(data: data, encoding: .utf8) != nil
        default: return false
        }
    }

    static func pdfPageCount(_ data: Data) -> Int? {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else { return nil }
        return document.numberOfPages
    }
}
