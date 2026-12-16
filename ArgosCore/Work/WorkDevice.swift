//
//  WorkDevice.swift
//  ArgosCore
//
//  Quién firma los eventos que escribe este dispositivo: un id estable por instalación
//  (no identifica a la persona; solo distingue un dispositivo de otro en el historial).
//

import Foundation

enum WorkDevice {

    private static let key = "argos.work.deviceID"

    /// `mac-<8 hex>` o `ios-<8 hex>`, creado la primera vez y guardado en el dispositivo.
    static func actor(platform: String, defaults: UserDefaults = .standard) -> WorkEvent.Actor {
        if let saved = defaults.string(forKey: key), WorkEventRules.isClean(saved, limit: 128) {
            return WorkEvent.Actor(kind: "device", id: saved)
        }
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        let id = "\(platform)-\(suffix)"
        defaults.set(id, forKey: key)
        return WorkEvent.Actor(kind: "device", id: id)
    }
}
