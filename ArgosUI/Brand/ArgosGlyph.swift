//
//  ArgosGlyph.swift
//  ArgosUI
//
//  El glifo de Argos (Mac e iPhone/iPad): el ojo con pupila de anillo y punto, la versión
//  mínima del ícono de la app para la barra lateral, la barra de menús y los avisos. Un solo
//  color; con «Pausar todo» activo, el ojo cerrado. Medidas en una caja de 24 × 24.
//

import SwiftUI

/// Contorno del ojo y anillo de la pupila (se trazan).
struct ArgosEyeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let p = ArgosGlyphGeometry(rect: rect)
        var path = Path()
        path.move(to: p.point(2, 12))
        path.addCurve(to: p.point(12, 4.5), control1: p.point(5, 6.5), control2: p.point(8.5, 4.5))
        path.addCurve(to: p.point(22, 12), control1: p.point(15.5, 4.5), control2: p.point(19, 6.5))
        path.addCurve(to: p.point(12, 19.5), control1: p.point(19, 17.5), control2: p.point(15.5, 19.5))
        path.addCurve(to: p.point(2, 12), control1: p.point(8.5, 19.5), control2: p.point(5, 17.5))
        path.closeSubpath()
        path.addEllipse(in: p.circle(12, 12, radius: 4))
        return path
    }
}

/// El punto de la pupila (se rellena).
struct ArgosPupilShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path(ellipseIn: ArgosGlyphGeometry(rect: rect).circle(12, 12, radius: 1.3))
    }
}

/// El ojo cerrado, con tres pestañas (se traza con puntas redondas).
struct ArgosClosedEyeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let p = ArgosGlyphGeometry(rect: rect)
        var path = Path()
        path.move(to: p.point(3, 11))
        path.addCurve(to: p.point(21, 11), control1: p.point(6.5, 15.5), control2: p.point(17.5, 15.5))
        path.move(to: p.point(7, 14.6))
        path.addLine(to: p.point(5.8, 16.6))
        path.move(to: p.point(12, 15.9))
        path.addLine(to: p.point(12, 18))
        path.move(to: p.point(17, 14.6))
        path.addLine(to: p.point(18.2, 16.6))
        return path
    }
}

/// Pasa de la caja de 24 × 24 del diseño a un rectángulo cualquiera (centrado, sin deformar).
struct ArgosGlyphGeometry {
    let scale: CGFloat
    let origin: CGPoint

    init(rect: CGRect) {
        scale = min(rect.width, rect.height) / 24
        origin = CGPoint(x: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
    }

    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
    }

    func circle(_ x: CGFloat, _ y: CGFloat, radius: CGFloat) -> CGRect {
        CGRect(x: origin.x + (x - radius) * scale, y: origin.y + (y - radius) * scale,
               width: radius * 2 * scale, height: radius * 2 * scale)
    }
}

/// El glifo a un tamaño. El trazo va en unidades de la caja de 24: más grueso cuanto más
/// pequeño, para que a 16 px no se pierda.
struct ArgosGlyph: View {
    var size: CGFloat = 18
    var isPaused = false

    private var lineWidth: CGFloat {
        let units: CGFloat = size <= 16 ? 2.2 : (size <= 22 ? 2 : 1.8)
        return units * size / 24
    }

    var body: some View {
        ZStack {
            if isPaused {
                ArgosClosedEyeShape()
                    .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            } else {
                ArgosEyeShape()
                    .stroke(style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))
                ArgosPupilShape()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// La marca plana (desde 32 px): fondo azul marino y trazo cian, como en el diseño.
struct ArgosBrandMark: View {
    var size: CGFloat = 32

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(ArgosBrand.navy)
            .overlay {
                ArgosGlyph(size: size * 0.72)
                    .foregroundStyle(ArgosBrand.cyan)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Colores de la marca (los de la app y los botones viven en el catálogo de colores).
enum ArgosBrand {
    static let navy = Color(red: 0x0B / 255, green: 0x25 / 255, blue: 0x45 / 255)
    static let cyan = Color(red: 0x22 / 255, green: 0xD3 / 255, blue: 0xEE / 255)
    /// Acento de botones y enlaces: el cian oscuro, que sobre blanco sí se lee.
    static let accent = Color(red: 0x0E / 255, green: 0x74 / 255, blue: 0x90 / 255)
    /// El único color de «te necesita».
    static let attention = Color(red: 0xC2 / 255, green: 0x41 / 255, blue: 0x0C / 255)
}
