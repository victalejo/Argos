//
//  WebShot.swift
//  ArgosCore
//
//  Capturas de la web de un encargo tal como las lista el servidor (lógica pura): el índice
//  `<encargo>/shots/index` que escribe el despachador (ver `WebShotScript`). El servidor no
//  es de fiar: los nombres de archivo los construye la app a partir de campos validados,
//  nunca se usan los que vengan del servidor.
//
//  Líneas del índice (las desconocidas se ignoran):
//      v=1
//      port <fase> <puerto>
//      shot <fase> <tamaño> <página> <bytes> <full|cut|viewport> <ruta>
//      note <fase> <motivo>
//

import Foundation

/// Cuándo se tomó: antes de empezar el encargo o al terminar (antes del revisor y del push).
enum WebShotPhase: String, CaseIterable, Sendable {
    case before = "antes"
    case after = "despues"

    var label: String {
        switch self {
        case .before: return String(localized: "Antes")
        case .after: return String(localized: "Después")
        }
    }
}

enum WebShotSize: String, CaseIterable, Sendable {
    case desktop = "escritorio"
    case mobile = "movil"

    /// Ancho de la ventana del navegador, en píxeles CSS.
    var width: Int { self == .desktop ? 1440 : 390 }
    /// Alto de la ventana (la captura es de la página completa).
    var viewportHeight: Int { self == .desktop ? 900 : 844 }

    var label: String {
        switch self {
        case .desktop: return String(localized: "Escritorio")
        case .mobile: return String(localized: "Móvil")
        }
    }
}

/// Por qué no hay captura de una fase.
enum WebShotNote: String, Sendable {
    case noBrowser = "no-browser"
    case memory
    case noPort = "no-port"
    case busy
    case timeout
    case error
    case tooBig = "too-big"
    /// La página redirigió fuera de localhost: no se guardó.
    case offsite

    var text: String {
        switch self {
        case .noBrowser:
            return String(localized: "No hay navegador en el servidor: instala chromium o google-chrome (o Playwright) para tener capturas. El encargo sigue sin ellas.")
        case .memory: return String(localized: "No se capturó: el servidor iba justo de memoria.")
        case .noPort: return String(localized: "No se capturó: no había ningún servidor web del proyecto escuchando en localhost.")
        case .busy: return String(localized: "No se capturó: otra captura tardaba demasiado.")
        case .timeout: return String(localized: "Alguna captura pasó de su plazo y se dejó.")
        case .error: return String(localized: "El navegador no pudo hacer alguna captura.")
        case .tooBig: return String(localized: "Alguna captura pesaba demasiado y se descartó.")
        case .offsite: return String(localized: "Alguna página salió de localhost (redirigió a otro sitio) y no se guardó.")
        }
    }
}

struct WebShot: Identifiable, Hashable, Sendable {
    /// Cómo de completa es: la página entera, recortada por alto o solo la ventana (sin CDP).
    enum Extent: String, Sendable {
        case full
        case cut
        case viewport
    }

    let phase: WebShotPhase
    let size: WebShotSize
    /// 0 = raíz; 1… = las rutas fijas, en orden.
    let page: Int
    let route: String
    let bytes: Int
    let extent: Extent

    var id: String { fileName }

    /// `antes-escritorio.png`, `despues-movil-2.png`.
    var fileName: String {
        "\(phase.rawValue)-\(size.rawValue)\(page == 0 ? "" : "-\(page)").png"
    }

    /// Mayor tamaño que la app descarga (el despachador ya descarta las más grandes).
    static let maxBytes = 8 * 1024 * 1024
    static let maxPages = WebShotSettings.maxRoutes + 1

    init(phase: WebShotPhase, size: WebShotSize, page: Int, route: String, bytes: Int, extent: Extent) {
        self.phase = phase
        self.size = size
        self.page = page
        self.route = route
        self.bytes = bytes
        self.extent = extent
    }

    /// `shot antes escritorio 0 12345 full /`.
    init?(fields: [Substring]) {
        guard fields.count == 7, fields[0] == "shot",
              let phase = WebShotPhase(rawValue: String(fields[1])),
              let size = WebShotSize(rawValue: String(fields[2])),
              let page = Int(fields[3]), (0..<Self.maxPages).contains(page),
              let bytes = Int(fields[4]), bytes > 0, bytes <= Self.maxBytes,
              let extent = Extent(rawValue: String(fields[5]))
        else { return nil }
        let route = String(fields[6])
        guard route == "/" || WebShotSettings.isValidRoute(route) else { return nil }
        self.init(phase: phase, size: size, page: page, route: route, bytes: bytes, extent: extent)
    }
}

/// Las capturas de un encargo.
struct WebShotSet: Equatable, Sendable {
    var shots: [WebShot] = []
    var notes: [WebShotPhase: WebShotNote] = [:]
    var ports: [WebShotPhase: Int] = [:]

    var isEmpty: Bool { shots.isEmpty && notes.isEmpty }

    /// Líneas del índice (con o sin el prefijo `shots ` del listado de encargos).
    init(lines: [String]) {
        for raw in lines.prefix(200) {
            var line = Substring(raw)
            if line.hasPrefix("shots ") { line = line.dropFirst(6) }
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let kind = fields.first, fields.count >= 3, let phase = WebShotPhase(rawValue: String(fields[1])) else { continue }
            switch kind {
            case "shot":
                if let shot = WebShot(fields: fields), !shots.contains(where: { $0.id == shot.id }) { shots.append(shot) }
            case "note":
                if let note = WebShotNote(rawValue: String(fields[2])), notes[phase] == nil { notes[phase] = note }
            case "port":
                if let port = Int(fields[2]), WebShotSettings.portRange.contains(port) { ports[phase] = port }
            default:
                continue
            }
        }
        shots.sort { ($0.page, $0.size.rawValue, $0.phase.rawValue) < ($1.page, $1.size.rawValue, $1.phase.rawValue) }
    }

    init() {}

    /// Páginas con alguna captura (índice → ruta).
    var pages: [(page: Int, route: String)] {
        var seen: [Int: String] = [:]
        for shot in shots where seen[shot.page] == nil { seen[shot.page] = shot.route }
        return seen.keys.sorted().map { ($0, seen[$0] ?? "/") }
    }

    func shot(_ phase: WebShotPhase, _ size: WebShotSize, page: Int) -> WebShot? {
        shots.first { $0.phase == phase && $0.size == size && $0.page == page }
    }

    /// Ruta (relativa a `$HOME`) de la carpeta de capturas de un encargo.
    static func directoryRelativePath(projectKey: String, folder: String) -> String {
        "\(ClaudeTaskScript.directoryRelativePath)/\(projectKey)/\(folder)/shots"
    }
}
