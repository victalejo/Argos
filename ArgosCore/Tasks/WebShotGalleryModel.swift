//
//  WebShotGalleryModel.swift
//  ArgosCore
//
//  Capturas de la web de un encargo en la app (Mac e iPhone/iPad): las baja por SFTP con
//  tope, confinadas a la carpeta `shots/` del encargo, y las valida con ImageIO (solo PNG
//  que se pueda decodificar). Se piden a medida que se ven y se guardan en memoria.
//

import CoreGraphics
import Foundation
import ImageIO
import Observation

/// Una captura ya decodificada; inmutable, por eso se puede pasar entre hilos.
final class WebShotImage: @unchecked Sendable {
    /// Lado mayor de la miniatura y de la imagen que se enseña dentro de la app.
    static let thumbnailPixelSize = 480
    static let displayPixelSize = 4096

    let data: Data
    let thumbnail: CGImage
    let display: CGImage
    /// Tamaño original, en píxeles.
    let pixelWidth: Int
    let pixelHeight: Int

    private init(data: Data, thumbnail: CGImage, display: CGImage, pixelWidth: Int, pixelHeight: Int) {
        self.data = data
        self.thumbnail = thumbnail
        self.display = display
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    /// `nil` si no es un PNG válido.
    static func decode(_ data: Data) -> WebShotImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetCount(source) == 1,
              (CGImageSourceGetType(source) as String?) == "public.png",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              let thumbnail = reduced(source, maxPixelSize: thumbnailPixelSize),
              let display = reduced(source, maxPixelSize: displayPixelSize)
        else { return nil }
        return WebShotImage(data: data, thumbnail: thumbnail, display: display, pixelWidth: width, pixelHeight: height)
    }

    private static func reduced(_ source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}

@MainActor
@Observable
final class WebShotGalleryModel {

    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    let shots: WebShotSet
    var page = 0
    var size = WebShotSize.desktop
    private(set) var states: [WebShot.ID: LoadState] = [:]
    @ObservationIgnored private(set) var images: [WebShot.ID: WebShotImage] = [:]

    @ObservationIgnored private let service: any SSHServicing
    @ObservationIgnored private let projectKey: String
    @ObservationIgnored private let folder: String
    @ObservationIgnored private var directory: String?

    init(service: any SSHServicing, task: ClaudeTask) {
        self.service = service
        self.projectKey = task.projectKey
        self.folder = task.folder
        self.shots = task.webShots
        self.page = task.webShots.pages.first?.page ?? 0
    }

    func shot(_ phase: WebShotPhase) -> WebShot? { shots.shot(phase, size, page: page) }

    func image(_ shot: WebShot) -> WebShotImage? { images[shot.id] }

    func state(_ shot: WebShot) -> LoadState? { states[shot.id] }

    /// Baja y decodifica la captura (una vez).
    func load(_ shot: WebShot) async {
        guard states[shot.id] == nil || states[shot.id] == .failed(Self.genericFailure) else { return }
        states[shot.id] = .loading
        do {
            let directory = try await resolvedDirectory()
            let content = try await service.readRemoteFile(
                "\(directory)/\(shot.fileName)", root: directory, maxBytes: UInt64(WebShot.maxBytes)
            )
            guard !content.isTruncated else {
                states[shot.id] = .failed(String(localized: "La captura pesa demasiado para verla en la app."))
                return
            }
            let data = content.data
            let decoded = await Task.detached(priority: .userInitiated) { WebShotImage.decode(data) }.value
            guard let decoded else {
                states[shot.id] = .failed(String(localized: "La captura no es una imagen PNG válida."))
                return
            }
            images[shot.id] = decoded
            states[shot.id] = .loaded
        } catch is CancellationError {
            states[shot.id] = nil
        } catch {
            Log.ssh.error("Capturas: \(error.userMessage, privacy: .public)")
            states[shot.id] = .failed(Self.genericFailure)
        }
    }

    /// Copia local de la captura (para abrirla en grande con Vista Rápida).
    func temporaryFile(_ shot: WebShot) -> URL? {
        guard let image = images[shot.id] else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("argos-shots", isDirectory: true)
        let url = folder.appendingPathComponent("\(projectKey.suffix(40))-\(self.folder)-\(shot.fileName)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try image.data.write(to: url, options: .atomic)
            return url
        } catch {
            Log.store.error("Capturas: no se pudo guardar la copia local: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static let genericFailure = String(localized: "No se pudo bajar la captura.")

    private func resolvedDirectory() async throws -> String {
        if let directory { return directory }
        let fresh = try await service.webShotsDirectory(projectKey: projectKey, folder: folder)
        directory = fresh
        return fresh
    }
}
