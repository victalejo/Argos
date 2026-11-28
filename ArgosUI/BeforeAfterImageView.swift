//
//  BeforeAfterImageView.swift
//  ArgosUI
//
//  Visor genérico de «antes y después» de dos imágenes (Mac e iPhone/iPad, sin AppKit ni
//  UIKit): deslizar una sobre otra o verlas lado a lado. Lo usa `argos show --compare` y
//  está pensado como punto de unión para cualquier otra comparación de capturas (p. ej. la
//  captura de la web tras un encargo): recibe solo los datos de las imágenes y sus
//  etiquetas.
//

import ImageIO
import SwiftUI

/// Imagen decodificada con ImageIO (PNG, JPEG, HEIC, GIF…; la primera imagen).
struct DecodedImage: Sendable {
    let cgImage: CGImage

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        cgImage = image
    }

    var image: Image { Image(decorative: cgImage, scale: 1) }
    var aspectRatio: CGFloat {
        cgImage.height == 0 ? 1 : CGFloat(cgImage.width) / CGFloat(cgImage.height)
    }
}

struct BeforeAfterImageView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case slider, sideBySide
        var id: String { rawValue }
    }

    let before: Data
    let after: Data
    var beforeLabel: String = String(localized: "Antes")
    var afterLabel: String = String(localized: "Después")

    @State private var mode: Mode = .slider

    var body: some View {
        if let first = DecodedImage(data: before), let second = DecodedImage(data: after) {
            VStack(spacing: 12) {
                modePicker
                comparison(first, second)
            }
        } else {
            ContentUnavailableView(
                "No se pudieron abrir las imágenes",
                systemImage: "photo.badge.exclamationmark",
                description: Text("Alguna de las dos no es una imagen válida.")
            )
        }
    }

    private var modePicker: some View {
        Picker("Vista", selection: $mode) {
            Text("Deslizar").tag(Mode.slider)
            Text("Lado a lado").tag(Mode.sideBySide)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 320)
    }

    @ViewBuilder
    private func comparison(_ first: DecodedImage, _ second: DecodedImage) -> some View {
        switch mode {
        case .slider:
            BeforeAfterSlider(before: first, after: second, beforeLabel: beforeLabel, afterLabel: afterLabel)
        case .sideBySide:
            BeforeAfterSideBySide(before: first, after: second, beforeLabel: beforeLabel, afterLabel: afterLabel)
        }
    }
}

/// «Después» encima de «Antes», recortada hasta la posición del control.
private struct BeforeAfterSlider: View {
    let before: DecodedImage
    let after: DecodedImage
    let beforeLabel: String
    let afterLabel: String
    @State private var position: CGFloat = 0.5

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                before.image.resizable().scaledToFit()
                after.image.resizable().scaledToFit()
                    .mask(alignment: .leading) { mask }
                labels
            }
            .aspectRatio(before.aspectRatio, contentMode: .fit)
            Slider(value: $position, in: 0...1) { Text("Posición") }
                .accessibilityValue(Text("\(Int(position * 100)) % de \(afterLabel)"))
        }
    }

    private var mask: some View {
        GeometryReader { (proxy: GeometryProxy) in
            Rectangle().frame(width: proxy.size.width * position)
        }
    }

    private var labels: some View {
        HStack {
            BeforeAfterTag(text: afterLabel)
            Spacer()
            BeforeAfterTag(text: beforeLabel)
        }
        .padding(8)
    }
}

private struct BeforeAfterSideBySide: View {
    let before: DecodedImage
    let after: DecodedImage
    let beforeLabel: String
    let afterLabel: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { panes }
            VStack(spacing: 12) { panes }
        }
    }

    @ViewBuilder
    private var panes: some View {
        BeforeAfterPane(image: before, label: beforeLabel)
        BeforeAfterPane(image: after, label: afterLabel)
    }
}

private struct BeforeAfterPane: View {
    let image: DecodedImage
    let label: String

    var body: some View {
        VStack(spacing: 6) {
            image.image.resizable().scaledToFit()
                .accessibilityLabel(Text(label))
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
    }
}

private struct BeforeAfterTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(.black.opacity(0.55)))
            .foregroundStyle(.white)
    }
}
