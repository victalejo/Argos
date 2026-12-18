//
//  ArgosMenuBarGlyph.swift
//  Argos
//
//  El ojo de Argos para la barra de menús, dibujado como imagen (una etiqueta de
//  `MenuBarExtra` solo admite imágenes y texto). Normal y «en pausa» son imágenes
//  plantilla: macOS las pinta negras en la barra clara y blancas en la oscura. «Te necesita»
//  añade el punto naranja, el único color, con un hueco alrededor para que se lea.
//

import AppKit

enum ArgosMenuBarGlyph {
    enum State {
        case normal
        case attention
        case paused
    }

    /// Alto en puntos; el trazo es de 2 px a este tamaño, como en el diseño.
    private static let height: CGFloat = 18
    private static let scale = height / 24

    static func image(_ state: State) -> NSImage {
        // Con el punto, la caja del diseño pasa de 24 a 26 de ancho.
        let width = (state == .attention ? 26 : 24) * scale
        let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: scale, y: scale)
            draw(state)
            return true
        }
        image.isTemplate = state != .attention
        image.accessibilityDescription = "Argos"
        return image
    }

    private static func draw(_ state: State) {
        let lineWidth = 2 / scale
        let ink = state == .attention ? NSColor.labelColor : NSColor.black
        ink.set()
        switch state {
        case .paused:
            let lid = closedEye()
            lid.lineWidth = lineWidth
            lid.lineCapStyle = .round
            lid.stroke()
        case .normal, .attention:
            let outline = eye()
            outline.lineWidth = lineWidth
            outline.lineJoinStyle = .round
            outline.stroke()
            NSBezierPath(ovalIn: circle(x: 12, y: 12, radius: 1.3)).fill()
        }
        guard state == .attention else { return }
        // Hueco transparente alrededor del punto y el punto encima.
        NSGraphicsContext.current?.compositingOperation = .clear
        NSBezierPath(ovalIn: circle(x: 21.5, y: 5, radius: 4.2 + 1.6)).fill()
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        attentionColor.set()
        NSBezierPath(ovalIn: circle(x: 21.5, y: 5, radius: 4.2)).fill()
    }

    /// #C2410C en claro y #FB923C en oscuro, según la barra en la que se pinta.
    private static var attentionColor: NSColor {
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0xFB / 255, green: 0x92 / 255, blue: 0x3C / 255, alpha: 1)
            : NSColor(srgbRed: 0xC2 / 255, green: 0x41 / 255, blue: 0x0C / 255, alpha: 1)
    }

    private static func eye() -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 2, y: 12))
        path.curve(to: NSPoint(x: 12, y: 4.5), controlPoint1: NSPoint(x: 5, y: 6.5), controlPoint2: NSPoint(x: 8.5, y: 4.5))
        path.curve(to: NSPoint(x: 22, y: 12), controlPoint1: NSPoint(x: 15.5, y: 4.5), controlPoint2: NSPoint(x: 19, y: 6.5))
        path.curve(to: NSPoint(x: 12, y: 19.5), controlPoint1: NSPoint(x: 19, y: 17.5), controlPoint2: NSPoint(x: 15.5, y: 19.5))
        path.curve(to: NSPoint(x: 2, y: 12), controlPoint1: NSPoint(x: 8.5, y: 19.5), controlPoint2: NSPoint(x: 5, y: 17.5))
        path.close()
        path.appendOval(in: circle(x: 12, y: 12, radius: 4))
        return path
    }

    private static func closedEye() -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 3, y: 11))
        path.curve(to: NSPoint(x: 21, y: 11), controlPoint1: NSPoint(x: 6.5, y: 15.5), controlPoint2: NSPoint(x: 17.5, y: 15.5))
        path.move(to: NSPoint(x: 7, y: 14.6))
        path.line(to: NSPoint(x: 5.8, y: 16.6))
        path.move(to: NSPoint(x: 12, y: 15.9))
        path.line(to: NSPoint(x: 12, y: 18))
        path.move(to: NSPoint(x: 17, y: 14.6))
        path.line(to: NSPoint(x: 18.2, y: 16.6))
        return path
    }

    private static func circle(x: CGFloat, y: CGFloat, radius: CGFloat) -> NSRect {
        NSRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
    }
}
