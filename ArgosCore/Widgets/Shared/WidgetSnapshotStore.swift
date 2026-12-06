//
//  WidgetSnapshotStore.swift
//  ArgosCore/Widgets/Shared
//
//  Lee y escribe el `WidgetSnapshot` en un archivo del contenedor del grupo de apps (la app
//  lo escribe, la extensión lo lee). Compartido con la extensión.
//

import Foundation

struct WidgetSnapshotStore: Sendable {
    static let appGroup = "group.com.iaportafolio.argos"
    static let fileName = "widget-snapshot.json"

    let url: URL

    init(url: URL) { self.url = url }

    /// El del grupo de apps; `nil` si la app no lo tiene (p. ej. sin perfil que lo incluya).
    static func shared() -> WidgetSnapshotStore? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            .map { WidgetSnapshotStore(url: $0.appendingPathComponent(fileName)) }
    }

    func read() -> WidgetSnapshot {
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? Self.decoder.decode(WidgetSnapshot.self, from: data)
        else { return .empty }
        return snapshot
    }

    @discardableResult
    func write(_ snapshot: WidgetSnapshot) -> Bool {
        guard let data = try? Self.encoder.encode(snapshot) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
