//
//  WebShotCompareView.swift
//  ArgosUI
//
//  Antes y después de una captura de la web: lado a lado, con un deslizador que descubre el
//  después sobre el antes, o alternando. Cada imagen se baja al verse (ver
//  `WebShotGalleryModel`); tocarla la abre en grande.
//

import SwiftUI

enum WebShotCompareMode: CaseIterable, Hashable {
    case sideBySide
    case slider
    case toggle

    var label: String {
        switch self {
        case .sideBySide: return String(localized: "Lado a lado")
        case .slider: return String(localized: "Deslizador")
        case .toggle: return String(localized: "Alternar")
        }
    }
}

struct WebShotCompareView: View {
    let model: WebShotGalleryModel
    let mode: WebShotCompareMode
    let onOpen: (WebShot) -> Void

    @State private var fraction = 0.5
    @State private var showsAfter = true

    /// Alto máximo de la zona de comparación (la página completa se recorre con scroll).
    static let maxHeight: CGFloat = 460

    var body: some View {
        switch mode {
        case .sideBySide: sideBySide
        case .slider: slider
        case .toggle: toggle
        }
    }

    private var sideBySide: some View {
        ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 8) {
                WebShotTile(model: model, phase: .before, onOpen: onOpen)
                WebShotTile(model: model, phase: .after, onOpen: onOpen)
            }
        }
        .frame(maxHeight: Self.maxHeight)
    }

    private var slider: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.vertical) {
                WebShotSliderStack(model: model, fraction: fraction, onOpen: onOpen)
            }
            .frame(maxHeight: Self.maxHeight)
            Slider(value: $fraction, in: 0...1) {
                Text("Antes y después")
            } minimumValueLabel: {
                Text(WebShotPhase.before.label).font(.caption)
            } maximumValueLabel: {
                Text(WebShotPhase.after.label).font(.caption)
            }
        }
    }

    private var toggle: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Ver", selection: $showsAfter) {
                Text(WebShotPhase.before.label).tag(false)
                Text(WebShotPhase.after.label).tag(true)
            }
            .pickerStyle(.segmented)
            ScrollView(.vertical) {
                WebShotTile(model: model, phase: showsAfter ? .after : .before, onOpen: onOpen)
            }
            .frame(maxHeight: Self.maxHeight)
        }
    }
}

/// Una captura con su título; se baja al aparecer.
struct WebShotTile: View {
    let model: WebShotGalleryModel
    let phase: WebShotPhase
    let onOpen: (WebShot) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if let shot = model.shot(phase) {
                WebShotImageView(model: model, shot: shot, onOpen: onOpen)
            } else {
                Text("Sin captura").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var caption: String {
        switch (phase, model.shot(phase)?.extent) {
        case (.before, .cut?): return String(localized: "Antes (recortada)")
        case (.after, .cut?): return String(localized: "Después (recortada)")
        case (.before, .viewport?): return String(localized: "Antes (solo la primera pantalla)")
        case (.after, .viewport?): return String(localized: "Después (solo la primera pantalla)")
        default: return phase.label
        }
    }
}

/// La imagen (o su estado de carga). Tocarla la abre en grande.
struct WebShotImageView: View {
    let model: WebShotGalleryModel
    let shot: WebShot
    let onOpen: (WebShot) -> Void

    var body: some View {
        Group {
            if let image = model.image(shot) {
                Button { onOpen(shot) } label: {
                    Image(decorative: image.display, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("\(shot.phase.label), \(shot.size.label), \(shot.route)"))
                .accessibilityHint(Text("Abre la captura en grande"))
            } else if case .failed(let message)? = model.state(shot) {
                Text(message).font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
            }
        }
        .task(id: shot.id) { await model.load(shot) }
    }
}

/// El después encima del antes, descubierto hasta `fraction` del ancho.
private struct WebShotSliderStack: View {
    let model: WebShotGalleryModel
    let fraction: Double
    let onOpen: (WebShot) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            layer(.before)
            layer(.after)
                .mask(alignment: .leading) {
                    GeometryReader { (proxy: GeometryProxy) in
                        Rectangle().frame(width: proxy.size.width * fraction)
                    }
                }
        }
    }

    @ViewBuilder
    private func layer(_ phase: WebShotPhase) -> some View {
        if let shot = model.shot(phase) {
            WebShotImageView(model: model, shot: shot, onOpen: onOpen)
        } else {
            Color.clear.frame(height: 60)
        }
    }
}
