//
//  WidgetSnapshot.swift
//  ArgosCore/Widgets/Shared
//
//  Lo que ven los widgets y la Live Activity de iPhone/iPad (pantalla de inicio y de
//  bloqueo): agentes en curso, lo que «te necesita» y el último estado del CI. La app lo
//  deja en el contenedor del grupo de apps y la extensión solo lo lee. Este archivo se
//  compila TAMBIÉN en la extensión: sin dependencias del resto del núcleo. Solo nombres de
//  proyecto y de servidor, nunca contenido de Claude; con el bloqueo de Face ID activo van
//  ocultos (`hidesNames`), como en Siri y Spotlight.
//

import Foundation

struct WidgetSnapshot: Codable, Equatable, Sendable {

    struct Entry: Codable, Equatable, Identifiable, Sendable {
        enum Kind: String, Codable, Sendable {
            /// Claude espera permiso o respuesta.
            case needsYou
            /// Claude está trabajando.
            case running
            case ciFailed
            case ciPassed
        }

        let kind: Kind
        /// Proyecto (o sesión). Vacío si los nombres están ocultos.
        let project: String
        /// Servidor. Vacío si los nombres están ocultos.
        let server: String

        var id: String { "\(kind.rawValue)|\(server)|\(project)" }
    }

    var updatedAt: Date
    var hidesNames: Bool
    var entries: [Entry]

    static let empty = WidgetSnapshot(updatedAt: .distantPast, hidesNames: false, entries: [])
    /// Un widget con datos más viejos que esto se enseña como «sin actualizar».
    static let staleAfter: TimeInterval = 15 * 60
    /// CI recordados.
    static let maxCIEntries = 4

    func entries(_ kind: Entry.Kind) -> [Entry] { entries.filter { $0.kind == kind } }
    var needsYou: [Entry] { entries(.needsYou) }
    var running: [Entry] { entries(.running) }
    var ci: [Entry] { entries.filter { $0.kind == .ciFailed || $0.kind == .ciPassed } }

    func isStale(now: Date = Date()) -> Bool { now.timeIntervalSince(updatedAt) > Self.staleAfter }
}

/// Estado de la Live Activity (lo que cabe en la pantalla de bloqueo y la Dynamic Island).
struct AgentActivityState: Codable, Hashable, Sendable {
    var running: Int
    var needsYou: Int
    /// Primer proyecto que te necesita (o el primero en curso); `nil` con nombres ocultos.
    var headline: String?
    var ciFailed: Int

    var isIdle: Bool { running == 0 && needsYou == 0 }

    init(running: Int, needsYou: Int, headline: String?, ciFailed: Int) {
        self.running = running
        self.needsYou = needsYou
        self.headline = headline
        self.ciFailed = ciFailed
    }

    /// Resumen para la actividad; `nil` si no hay nada que enseñar (la actividad termina).
    init?(snapshot: WidgetSnapshot) {
        let state = AgentActivityState(
            running: snapshot.running.count, needsYou: snapshot.needsYou.count,
            headline: snapshot.hidesNames ? nil : (snapshot.needsYou.first ?? snapshot.running.first).map(\.project),
            ciFailed: snapshot.entries(.ciFailed).count
        )
        guard !state.isIdle else { return nil }
        self = state
    }
}
