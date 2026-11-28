//
//  ClaudeAskReviewTests.swift
//  ArgosTests
//
//  Arreglos de la revisión de ask/notify/show (lógica pura): tope global y de preguntas en
//  la app y su persistencia, saneado de invisibles, validación del contenido de `show`,
//  límite de las imágenes y títulos fijos de las notificaciones.
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Argos

@Suite("argos ask/notify: arreglos de la revisión")
struct ClaudeAskReviewTests {

    private let serverID = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func note(_ index: Int, urgent: Bool, project: String) -> ClaudeNote {
        ClaudeNote(
            id: "\(index)-0a1b2c3d",
            contents: "kind=notice\nlevel=\(urgent ? "urgent" : "normal")\ntext=t\(index)\ntitle=Deploy\ncreated=\(index)\nproject=\(project)",
            serverNow: 100, receivedAt: now
        )!
    }

    private func ask(_ index: Int) -> ClaudeAsk {
        ClaudeAsk(id: "\(1_700_000_000 + index)-0a1b2c3d", meta: "question=q\(index)\ndefault=No\nexpires=9999999999", serverNow: 0, receivedAt: now)!
    }

    @Test("Tope global de la app: no se esquiva con proyectos distintos")
    func globalLimit() {
        var limiter = ClaudeNoteLimiter()
        let deliveries = (0..<7).map { index in
            limiter.admit(note(index, urgent: true, project: String(format: "%08x", index)), serverID: serverID, now: now)
        }
        #expect(deliveries == [.urgent, .urgent, .urgent, .urgent, .urgent, .quiet, .quiet])
        for index in 7..<40 {
            _ = limiter.admit(note(index, urgent: false, project: String(format: "%08x", index)), serverID: serverID, now: now)
        }
        #expect(limiter.admit(note(40, urgent: false, project: "ffffffff"), serverID: serverID, now: now) == .none)
        // Otro servidor, su propio tope.
        #expect(limiter.admit(note(41, urgent: true, project: "ffffffff"), serverID: UUID(), now: now) == .urgent)
    }

    @Test("Preguntas: solo suena la primera de una ráfaga")
    func questionBurst() {
        var limiter = ClaudeNoteLimiter()
        #expect(limiter.admit(ask(1), serverID: serverID, now: now) == .urgent)
        #expect(limiter.admit(ask(2), serverID: serverID, now: now.addingTimeInterval(30)) == .quiet)
        #expect(limiter.admit(ask(3), serverID: serverID, now: now.addingTimeInterval(60)) == .quiet)
        #expect(limiter.admit(ask(4), serverID: serverID, now: now.addingTimeInterval(400)) == .urgent)
        // La misma pregunta otra vez: ya se avisó.
        #expect(limiter.admit(ask(1), serverID: serverID, now: now.addingTimeInterval(500)) == .none)
    }

    @Test("El limitador sobrevive a relanzar la app (UserDefaults)")
    func persistence() throws {
        let defaults = try #require(UserDefaults(suiteName: "argos-tests-\(UUID().uuidString)"))
        var limiter = ClaudeNoteLimiterStore.load(defaults: defaults)
        #expect(limiter.admit(note(1, urgent: true, project: "0a1b2c3d"), serverID: serverID, now: now) == .urgent)
        ClaudeNoteLimiterStore.save(limiter, defaults: defaults)
        var reloaded = ClaudeNoteLimiterStore.load(defaults: defaults)
        #expect(reloaded == limiter)
        // Ya avisado antes de relanzar: no se repite.
        #expect(reloaded.admit(note(1, urgent: true, project: "0a1b2c3d"), serverID: serverID, now: now) == .none)
    }

    @Test("Saneado: fuera bidi, ancho cero, BOM, separadores y UTF-8 roto; recorte de espacios como el script")
    func invisibles() {
        let raw = "  a\u{202E}b\u{200B}c\u{200D}d\u{FEFF}e\u{2028}f\u{2029}g\u{FFFD}\th  "
        #expect(ClaudeAsk.clean(raw, max: 100) == "abcdefg h")
        #expect(ClaudeAsk.clean("\u{3000}x", max: 10) == "\u{3000}x")   // solo espacios ASCII
    }

    @Test("Notificaciones con título fijo; el texto de Claude, solo en el cuerpo")
    func fixedTitles() {
        let note = note(1, urgent: true, project: "0a1b2c3d")
        let content = ClaudeAskNotice.noteContent(note, serverID: serverID, serverName: "dev", place: "web", locked: false)
        #expect(content.title == "Claude · aviso urgente")
        #expect(!content.title.contains("Deploy"))
        #expect(content.body.contains("Claude: «Deploy: t1»"))
        let question = ClaudeAskNotice.content(ask(1), serverID: serverID, serverName: "dev", place: "web", locked: false, now: now)
        #expect(question.title == "Claude pregunta")
        #expect(question.body.contains("Claude: «q1»"))
    }

    @Test("Validación del contenido de show")
    func validator() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])
        #expect(ClaudeShowValidator.problem(png, fileExtension: "png") == nil)
        #expect(ClaudeShowValidator.problem(Data("no".utf8), fileExtension: "png") != nil)
        #expect(ClaudeShowValidator.problem(Data("<svg/>".utf8), fileExtension: "svg") != nil)
        #expect(ClaudeShowValidator.problem(Data("<b>".utf8), fileExtension: "html") != nil)
        #expect(ClaudeShowValidator.problem(Data("hola\n".utf8), fileExtension: "md") == nil)
        #expect(ClaudeShowValidator.problem(Data([0x61, 0x00, 0x62]), fileExtension: "txt") != nil)
        #expect(ClaudeShowValidator.problem(Data("%PDF-1.4 roto".utf8), fileExtension: "pdf") != nil)
        let pdf = try Self.pdf(pages: 2)
        #expect(ClaudeShowValidator.pdfPageCount(pdf) == 2)
        #expect(ClaudeShowValidator.problem(pdf, fileExtension: "pdf") == nil)
        #expect(!ClaudeNoteAttachment.isValidName("1.html") && !ClaudeNoteAttachment.isValidName("1.svg"))
    }

    @Test("Imágenes: se rechaza la de más de 40 MP y se reduce la grande")
    func imageLimits() throws {
        #expect(DecodedImage(data: try Self.png(width: 8000, height: 6000)) == nil)   // 48 MP
        let big = try #require(DecodedImage(data: try Self.png(width: 6000, height: 2000)))
        #expect(max(big.cgImage.width, big.cgImage.height) <= DecodedImage.maxSide)
        #expect(DecodedImage(data: Data("nada".utf8)) == nil)
    }

    // MARK: - Ayudas

    static func png(width: Int, height: Int) throws -> Data {
        let space = CGColorSpaceCreateDeviceGray()
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static func pdf(pages: Int) throws -> Data {
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
