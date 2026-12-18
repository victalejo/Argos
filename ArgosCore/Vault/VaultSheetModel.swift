//
//  VaultSheetModel.swift
//  ArgosCore
//
//  Estado de la hoja «Bóveda de secretos» de un servidor (Mac; iPhone/iPad en la fase 3):
//  crearla, abrirla en este dispositivo (frase maestra o clave recordada tras Touch ID /
//  Face ID), desbloquearla en el servidor para los agentes, y los secretos (alta, edición,
//  borrado y ver el valor). La clave maestra solo vive en memoria mientras la hoja está
//  abierta.
//

import Foundation
import Observation

enum VaultSheetPhase: Equatable {
    case loading
    case unavailable(String)
    /// El servidor no tiene bóveda.
    case needsCreation
    /// Hay bóveda pero este dispositivo aún no tiene su clave en memoria.
    case needsKey(hasDeviceKey: Bool)
    case ready
    case failed(String)
}

/// Lo que se edita en el formulario de un secreto.
struct VaultSecretDraft: Equatable {
    var name: String
    /// Vacío al editar = conservar el valor actual.
    var value: String
    var isGlobal: Bool
    var projects: Set<String>
    var requiresApproval: Bool
    var description: String
    /// De oficina: cuenta para el desbloqueo largo (`VaultLongUnlock`).
    var isOffice = false
    let original: VaultSecretMeta?

    var isNew: Bool { original == nil }

    static func new(projects: Set<String> = []) -> VaultSecretDraft {
        VaultSecretDraft(name: "", value: "", isGlobal: projects.isEmpty, projects: projects,
                         requiresApproval: false, description: "", original: nil)
    }

    static func editing(_ secret: VaultSecretSummary) -> VaultSecretDraft {
        VaultSecretDraft(name: secret.name, value: "", isGlobal: secret.meta.scope == .global,
                         projects: Set(secret.meta.projectPaths), requiresApproval: secret.meta.requiresApproval,
                         description: secret.meta.description, isOffice: secret.meta.isOffice, original: secret.meta)
    }

    /// Qué falta para poder guardar (`nil` = listo).
    var problem: String? {
        if !VaultSecretName.isValid(name) { return VaultError.invalidName(name).errorDescription }
        if isNew && value.isEmpty { return String(localized: "Escribe el valor o genera uno.") }
        if !isGlobal && projects.isEmpty { return String(localized: "Elige al menos un proyecto o hazlo global.") }
        if description.contains(where: \.isNewline) { return VaultError.invalidMeta.errorDescription }
        return nil
    }

    func meta(now: Int) -> VaultSecretMeta {
        var meta = original ?? VaultSecretMeta(scope: .global, createdAt: now)
        meta.scope = isGlobal ? .global : .projects(projects.sorted())
        meta.requiresApproval = requiresApproval
        meta.description = description.trimmingCharacters(in: .whitespaces)
        meta.isOffice = isOffice
        meta.updatedAt = now
        if original == nil { meta.createdBy = "user" }
        return meta
    }
}

@MainActor
@Observable
final class VaultSheetModel {

    static let unlockChoices: [Double] = [1, 8, 24]

    let serverID: UUID
    private let client: VaultClient?
    private let keyStore: any VaultMasterKeyStoring
    private let confirmPresence: VaultPresenceCheck
    private var master: Data?
    private var keyID: String?

    private(set) var phase: VaultSheetPhase = .loading
    private(set) var secrets: [VaultSecretSummary] = []
    private(set) var lockState: VaultLockState = .locked
    private(set) var audit: [VaultAuditEntry] = []
    /// Agentes que esperan aprobación para usar un secreto.
    private(set) var requests: [VaultApprovalRequest] = []
    /// Concesiones vigentes, por nombre de secreto.
    private(set) var grants: [VaultGrant] = []
    private(set) var isBusy = false
    var errorMessage: String?

    init(serverID: UUID, transport: (any VaultTransport)?, keyStore: any VaultMasterKeyStoring = VaultKeychainStore(),
         confirmPresence: @escaping VaultPresenceCheck = { await VaultUserPresence.confirm(reason: $0) }) {
        self.serverID = serverID
        self.client = transport.map(VaultClient.init(service:))
        self.keyStore = keyStore
        self.confirmPresence = confirmPresence
    }

    var isServerUnlocked: Bool {
        if case .unlocked = lockState { return true }
        return false
    }

    var serverUnlockedUntil: Date? {
        if case .unlocked(let expires, _) = lockState { return Date(timeIntervalSince1970: TimeInterval(expires)) }
        return nil
    }

    // MARK: - Abrir

    func load() async {
        guard let client else {
            phase = .unavailable(VaultError.unavailable.errorDescription ?? "")
            return
        }
        phase = .loading
        await perform {
            guard let header = try await client.header() else {
                self.phase = .needsCreation
                return
            }
            self.keyID = header.keyID
            if let stored = self.keyStore.master(for: self.serverID), VaultKeys(master: stored).keyID != header.keyID {
                // La bóveda se recreó desde otro dispositivo: la clave recordada ya no vale.
                try? self.keyStore.setMaster(nil, for: self.serverID)
            }
            if let master = self.master, VaultKeys(master: master).keyID == header.keyID {
                self.phase = .ready
                try await self.reload(client)
            } else {
                self.master = nil
                self.phase = .needsKey(hasDeviceKey: self.keyStore.master(for: self.serverID) != nil)
            }
        }
    }

    func create(passphrase: String, confirmation: String) async {
        guard passphrase == confirmation else {
            errorMessage = String(localized: "Las dos frases no coinciden.")
            return
        }
        guard let client else { return }
        await perform {
            let master = try await client.create(passphrase: passphrase)
            try self.keyStore.setMaster(master, for: self.serverID)
            self.master = master
            self.keyID = VaultKeys(master: master).keyID
            try await client.unlock(master: master)
            self.phase = .ready
            try await self.reload(client)
        }
    }

    func open(passphrase: String, remember: Bool) async {
        guard let client else { return }
        await perform {
            let master = try await client.master(passphrase: passphrase)
            if remember { try self.keyStore.setMaster(master, for: self.serverID) }
            self.master = master
            self.phase = .ready
            try await self.reload(client)
        }
    }

    func openWithDeviceKey() async {
        guard let client, let stored = keyStore.master(for: serverID) else { return }
        guard await confirmPresence(String(localized: "abrir la bóveda de secretos")) else { return }
        await perform {
            self.master = stored
            self.phase = .ready
            try await self.reload(client)
        }
    }

    /// Olvida la clave en este dispositivo (la bóveda del servidor no se toca).
    func forgetDeviceKey() {
        do {
            try keyStore.setMaster(nil, for: serverID)
        } catch {
            errorMessage = error.userMessage
        }
        master = nil
        if case .ready = phase { phase = .needsKey(hasDeviceKey: false) }
    }

    /// Al cerrar la hoja: la clave sale de memoria.
    func close() {
        master = nil
    }

    // MARK: - Servidor

    func refresh() async {
        guard let client, case .ready = phase else { return }
        await perform { try await self.reload(client) }
    }

    func unlockServer(hours: Double) async {
        guard let client, let master else { return }
        await perform {
            try await client.unlock(master: master, duration: hours * 3600)
            try await self.reload(client)
        }
    }

    /// ¿Admite esta bóveda el desbloqueo largo de puesto?
    var longUnlock: VaultLongUnlock.Eligibility { VaultLongUnlock.eligibility(secrets) }

    /// Desbloqueo largo de puesto (30 días), con confirmación biométrica.
    func unlockServerLong() async {
        guard let client, let master else { return }
        guard await confirmPresence(String(localized: "dejar la bóveda desbloqueada 30 días para la oficina")) else {
            errorMessage = VaultError.presenceDenied.errorDescription
            return
        }
        await perform {
            try await client.unlockLong(master: master)
            try await self.reload(client)
        }
    }

    func lockServer() async {
        guard let client else { return }
        await perform {
            try await client.lock()
            try await self.reload(client)
        }
    }

    // MARK: - Aprobaciones

    func approve(_ request: VaultApprovalRequest, choice: VaultGrantChoice) async {
        guard let client, let master else { return }
        guard await confirmPresence(String(localized: "permitir que un agente use \(request.name)")) else { return }
        await perform {
            try await client.approve(request, master: master, uses: choice.uses, duration: choice.duration)
            try await self.reload(client)
        }
    }

    func revokeGrant(_ grant: VaultGrant) async {
        guard let client else { return }
        await perform {
            try await client.revokeGrant(grant.name)
            try await self.reload(client)
        }
    }

    func grant(for name: String) -> VaultGrant? {
        grants.first { $0.name == name }
    }

    func deny(_ request: VaultApprovalRequest) async {
        guard let client else { return }
        await perform {
            try await client.deny(request)
            try await self.reload(client)
        }
    }

    // MARK: - Secretos

    /// Guarda el borrador. Devuelve si se guardó (para cerrar el formulario).
    func save(_ draft: VaultSecretDraft, now: Date = Date()) async -> Bool {
        if let problem = draft.problem {
            errorMessage = problem
            return false
        }
        guard let client, let master else { return false }
        let meta = draft.meta(now: Int(now.timeIntervalSince1970))
        return await perform {
            if draft.isNew || !draft.value.isEmpty {
                try await client.store(name: draft.name, value: Data(draft.value.utf8), meta: meta,
                                       master: master, isNew: draft.isNew)
            } else {
                try await client.updateMeta(name: draft.name, meta: meta)
            }
            try await self.reload(client)
        }
    }

    func delete(_ name: String) async {
        guard let client else { return }
        await perform {
            try await client.delete(name: name)
            try await self.reload(client)
        }
    }

    /// Valor en claro (tras confirmar al usuario), o `nil` si no se confirmó o falló.
    func reveal(_ name: String) async -> String? {
        guard let client, let master else { return nil }
        guard await confirmPresence(String(localized: "ver el valor de \(name)")) else { return nil }
        var value: String?
        await perform {
            value = String(decoding: try await client.reveal(name: name, master: master), as: UTF8.self)
        }
        return value
    }

    /// Valor aleatorio (letras y números) para el formulario.
    nonisolated static func generateValue(length: Int = 32) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var result = ""
        while result.count < length {
            guard let bytes = try? VaultCrypto.randomBytes(64) else { break }
            // 248 = 4 × 62: sin sesgo de módulo.
            for byte in bytes where byte < 248 && result.count < length {
                result.append(alphabet[Int(byte) % alphabet.count])
            }
        }
        return result
    }

    // MARK: - Interno

    private func reload(_ client: VaultClient) async throws {
        secrets = try await client.list()
        lockState = try await client.status()
        audit = (try? await client.audit(limit: 100))?.reversed() ?? []
        requests = (try? await client.pendingRequests()) ?? []
        do {
            grants = try await client.grants()
        } catch {
            Log.store.error("Bóveda: no se pudieron leer las concesiones: \(error.userMessage, privacy: .private)")
            grants = []
        }
    }

    @discardableResult
    private func perform(_ body: @MainActor () async throws -> Void) async -> Bool {
        isBusy = true
        defer { isBusy = false }
        do {
            try await body()
            errorMessage = nil
            return true
        } catch {
            Log.store.error("Bóveda: \(error.userMessage, privacy: .public)")
            errorMessage = error.userMessage
            if case .loading = phase { phase = .failed(error.userMessage) }
            return false
        }
    }
}

/// Aprobar o rechazar desde la bandeja «Te necesita» (sin abrir la hoja).
enum VaultApprovalAction {
    @MainActor
    static func approve(_ request: VaultApprovalRequest, serverID: UUID, transport: any VaultTransport,
                        choice: VaultGrantChoice, keyStore: any VaultMasterKeyStoring = VaultKeychainStore(),
                        confirmPresence: VaultPresenceCheck = { await VaultUserPresence.confirm(reason: $0) }) async throws {
        guard let master = keyStore.master(for: serverID) else { throw VaultError.noDeviceKey }
        guard await confirmPresence(String(localized: "permitir que un agente use \(request.name)")) else {
            throw VaultError.presenceDenied
        }
        try await VaultClient(service: transport).approve(request, master: master, uses: choice.uses, duration: choice.duration)
    }

    static func deny(_ request: VaultApprovalRequest, transport: any VaultTransport) async throws {
        try await VaultClient(service: transport).deny(request)
    }
}
