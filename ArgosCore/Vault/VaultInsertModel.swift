//
//  VaultInsertModel.swift
//  ArgosCore
//
//  «Insertar secreto» en el terminal (iPhone/iPad y Mac): para cuando un programa pide una
//  contraseña de forma interactiva (sudo, ssh, una base de datos). Lista los nombres de la
//  bóveda y, tras Touch ID / Face ID, descifra el elegido EN EL DISPOSITIVO y lo devuelve
//  para teclearlo en el terminal. Usa la clave recordada en este dispositivo: si no la hay,
//  hay que abrir antes la bóveda con su frase.
//

import Foundation
import Observation

@MainActor
@Observable
final class VaultInsertModel {

    enum Phase: Equatable {
        case loading
        /// Sin bóveda en el servidor, o sin clave en este dispositivo (con el motivo).
        case unavailable(String)
        case ready
    }

    let serverID: UUID
    private let client: VaultClient?
    private let keyStore: any VaultMasterKeyStoring
    private let confirmPresence: VaultPresenceCheck

    private(set) var phase: Phase = .loading
    private(set) var names: [String] = []
    private(set) var isBusy = false
    var errorMessage: String?

    init(serverID: UUID, transport: (any VaultTransport)?, keyStore: any VaultMasterKeyStoring = VaultKeychainStore(),
         confirmPresence: @escaping VaultPresenceCheck = { await VaultUserPresence.confirm(reason: $0) }) {
        self.serverID = serverID
        self.client = transport.map(VaultClient.init(service:))
        self.keyStore = keyStore
        self.confirmPresence = confirmPresence
    }

    func load() async {
        guard let client else {
            phase = .unavailable(VaultError.unavailable.errorDescription ?? "")
            return
        }
        guard let master = keyStore.master(for: serverID) else {
            phase = .unavailable(VaultError.noDeviceKey.errorDescription ?? "")
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            guard try await client.matches(master: master) else {
                phase = .unavailable(VaultError.noDeviceKey.errorDescription ?? "")
                return
            }
            names = try await client.list().map(\.name)
            phase = .ready
        } catch {
            phase = .unavailable(error.userMessage)
        }
    }

    /// Valor del secreto para teclearlo, o `nil` si no se confirmó o falló.
    func value(of name: String) async -> String? {
        guard let client, let master = keyStore.master(for: serverID) else { return nil }
        guard await confirmPresence(String(localized: "escribir \(name) en el terminal")) else { return nil }
        isBusy = true
        defer { isBusy = false }
        do {
            return String(decoding: try await client.reveal(name: name, master: master), as: UTF8.self)
        } catch {
            errorMessage = error.userMessage
            return nil
        }
    }

    /// Bytes que se escriben en el terminal: el valor y, si se pide, Intro.
    nonisolated static func keystrokes(for value: String, pressReturn: Bool) -> [UInt8] {
        Array(value.utf8) + (pressReturn ? [13] : [])
    }
}
