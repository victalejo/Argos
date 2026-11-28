//
//  SecretDeliveryLedger.swift
//  ArgosCore
//
//  Registro LOCAL de dónde escribió Argos cada secreto (servidor, raíz del proyecto, destino,
//  nombre escrito y elemento de la bóveda). Es lo único que decide dónde se ROTA o se REVOCA:
//  el inventario del servidor (`placements.tsv`) no es de fiar (un servidor hostil podría
//  inventarse una entrada para llevarse el valor rotado a otro sitio) y solo sirve para mostrar
//  y detectar diferencias. Vive en el dispositivo (UserDefaults, sin valores); cada dispositivo
//  rota lo que escribió él.
//

import Foundation

struct SecretDeliveryRecord: Codable, Hashable, Identifiable, Sendable {
    let serverID: UUID
    let projectRoot: String
    /// Destino canónico (`env:.env`, `systemd:api.service`, `gh`…; nunca `exec`).
    let destination: String
    /// Nombre escrito en el destino.
    let name: String
    /// Elemento de la bóveda cuyo valor se escribió.
    let vaultName: String
    let date: Date

    var id: String { [serverID.uuidString, projectRoot, destination, name].joined(separator: "\u{0}") }

    var parsedDestination: SecretDestination? {
        guard case .success(let destination) = SecretDestination.parse(self.destination),
              destination.canonical == self.destination, destination != .exec else { return nil }
        return destination
    }

    /// ¿Es la misma entrega que esta entrada del inventario del servidor?
    func matches(_ placement: SecretPlacement, serverID: UUID) -> Bool {
        self.serverID == serverID && projectRoot == placement.project && name == placement.name
            && destination == placement.destination.canonical
    }
}

struct SecretDeliveryLedger: Codable, Equatable, Sendable {
    private(set) var records: [SecretDeliveryRecord] = []

    mutating func record(_ record: SecretDeliveryRecord) {
        records.removeAll { $0.id == record.id }
        records.append(record)
    }

    mutating func remove(id: String) {
        records.removeAll { $0.id == id }
    }

    func records(of vaultName: String) -> [SecretDeliveryRecord] {
        records.filter { $0.vaultName == vaultName }
    }

    func contains(_ placement: SecretPlacement, serverID: UUID) -> Bool {
        records.contains { $0.matches(placement, serverID: serverID) }
    }

    mutating func forget(serverID: UUID) {
        records.removeAll { $0.serverID == serverID }
    }
}

struct SecretDeliveryStore: Sendable {
    static let key = "secrets.deliveries.v1"
    let defaults: @Sendable () -> UserDefaults

    init(defaults: @escaping @Sendable () -> UserDefaults = { .standard }) {
        self.defaults = defaults
    }

    func load() -> SecretDeliveryLedger {
        guard let data = defaults().data(forKey: Self.key),
              let ledger = try? JSONDecoder().decode(SecretDeliveryLedger.self, from: data) else { return SecretDeliveryLedger() }
        return ledger
    }

    func save(_ ledger: SecretDeliveryLedger) {
        if let data = try? JSONEncoder().encode(ledger) { defaults().set(data, forKey: Self.key) }
    }
}
