//
//  SecretApprovals.swift
//  ArgosCore
//
//  «Recordar por proyecto» y el límite de peticiones (lógica pura + persistencia local).
//
//  Una aprobación recordada cubre EXACTAMENTE el mismo servidor + proyecto + nombre + destino
//  (y, para `exec`, la misma orden salvo que el usuario eligiera «cualquier orden»). Se guarda
//  solo en ESTE dispositivo (UserDefaults, sin valores): aprobar en el Mac no aprueba en el
//  iPhone. Se revoca desde la pantalla Secretos.
//

import Foundation

struct SecretApproval: Codable, Hashable, Identifiable, Sendable {
    let serverID: UUID
    let projectRoot: String
    /// Nombre pedido (la variable en el destino).
    let name: String
    /// Destino canónico (`env:.env`, `tmux`, `exec`…).
    let destination: String
    /// Orden exacta de `exec`; `nil` = cualquier orden (o no es `exec`).
    let command: String?
    /// Elemento de la bóveda que se entrega (puede llamarse distinto).
    let vaultName: String
    let createdAt: Date

    var id: String { [serverID.uuidString, projectRoot, name, destination, command ?? "*"].joined(separator: "\u{0}") }

    func covers(serverID: UUID, projectRoot: String, name: String, destination: String, command: String?) -> Bool {
        guard self.serverID == serverID, self.projectRoot == projectRoot, self.name == name, self.destination == destination
        else { return false }
        guard destination == SecretDestination.exec.canonical else { return true }
        return self.command == nil || self.command == command
    }
}

struct SecretApprovalBook: Codable, Equatable, Sendable {
    private(set) var approvals: [SecretApproval] = []

    func match(serverID: UUID, projectRoot: String, name: String, destination: String, command: String?) -> SecretApproval? {
        approvals.first { $0.covers(serverID: serverID, projectRoot: projectRoot, name: name, destination: destination, command: command) }
    }

    mutating func remember(_ approval: SecretApproval) {
        approvals.removeAll { $0.id == approval.id }
        approvals.append(approval)
    }

    mutating func revoke(id: String) {
        approvals.removeAll { $0.id == id }
    }

    /// Al borrar un secreto de la bóveda, lo recordado que lo entregaba deja de valer.
    mutating func revoke(vaultName: String) {
        approvals.removeAll { $0.vaultName == vaultName }
    }

    mutating func forget(serverID: UUID) {
        approvals.removeAll { $0.serverID == serverID }
    }
}

/// Persistencia del libro de aprobaciones (local; sin valores).
struct SecretApprovalStore: Sendable {
    static let key = "secrets.approvals.v1"
    let defaults: @Sendable () -> UserDefaults

    init(defaults: @escaping @Sendable () -> UserDefaults = { .standard }) {
        self.defaults = defaults
    }

    func load() -> SecretApprovalBook {
        guard let data = defaults().data(forKey: Self.key),
              let book = try? JSONDecoder().decode(SecretApprovalBook.self, from: data) else { return SecretApprovalBook() }
        return book
    }

    func save(_ book: SecretApprovalBook) {
        if let data = try? JSONEncoder().encode(book) { defaults().set(data, forKey: Self.key) }
    }
}

/// Límite de peticiones por servidor y hora (un prompt inyectado no puede inundar al usuario
/// de avisos ni sacar secretos en bucle aunque haya cosas recordadas).
struct SecretRateLimiter: Sendable, Equatable {
    static let perHour = 30
    private var events: [UUID: [Date]] = [:]

    /// Anota una petición; `false` si el servidor ya pasó el límite en la última hora.
    mutating func admit(serverID: UUID, now: Date = Date(), limit: Int = SecretRateLimiter.perHour) -> Bool {
        let recent = (events[serverID] ?? []).filter { now.timeIntervalSince($0) < 3600 && now >= $0 }
        guard recent.count < limit else {
            events[serverID] = recent
            return false
        }
        events[serverID] = recent + [now]
        return true
    }
}
