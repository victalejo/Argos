//
//  OfficeServerMemory.swift
//  ArgosCore
//
//  Qué servidor tiene la oficina, recordado en el dispositivo. Mac e iPhone/iPad conectan los
//  servidores a demanda (el que se abre), y el de la oficina —el central, a menudo sin
//  proyectos— se quedaba sin conectar: sin él no se editan Fuentes ni Avisos. Al abrir la app se
//  conecta el último servidor donde se vio la oficina.
//

import Foundation

enum OfficeServerMemory {

    static let key = "office.serverID"

    static func remembered(in defaults: UserDefaults = .standard) -> UUID? {
        defaults.string(forKey: key).flatMap(UUID.init(uuidString:))
    }

    /// Solo anota: un sondeo que falla deja la oficina sin servidor un momento y no por eso
    /// se olvida.
    static func remember(_ id: UUID?, in defaults: UserDefaults = .standard) {
        guard let id, remembered(in: defaults) != id else { return }
        defaults.set(id.uuidString, forKey: key)
    }

    /// El servidor recordado, si sigue en la lista.
    static func server(in servers: [Server], defaults: UserDefaults = .standard) -> Server? {
        guard let id = remembered(in: defaults) else { return nil }
        return servers.first { $0.id == id }
    }
}
