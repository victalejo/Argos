//
//  VaultClient.swift
//  ArgosCore
//
//  Operaciones de la bóveda de un servidor. Los valores se cifran y descifran SIEMPRE en
//  el dispositivo: al servidor solo llegan el texto cifrado y, al desbloquear, las claves
//  de trabajo por stdin. La frase maestra nunca sale del dispositivo.
//

import Foundation

struct VaultClient: Sendable {

    /// Desbloqueo por defecto: 8 horas.
    static let defaultUnlockDuration: TimeInterval = 8 * 3600
    static let minimumPassphraseLength = 12

    let service: any VaultTransport

    init(service: any VaultTransport) {
        self.service = service
    }

    // MARK: - Cabecera y frase maestra

    func header() async throws -> VaultHeader? {
        try VaultHeader.parse(try await service.readVaultFile(VaultScript.headerRelativePath))
    }

    /// Crea la bóveda del servidor e instala `argos-secret`. Devuelve la clave maestra
    /// (para guardarla en el llavero del dispositivo tras la biometría).
    func create(passphrase: String, now: Date = Date(),
                iterations: UInt32 = VaultCrypto.passphraseIterations) async throws -> Data {
        guard passphrase.count >= Self.minimumPassphraseLength else { throw VaultError.weakPassphrase }
        let created = try VaultHeader.create(passphrase: passphrase, createdAt: Int(now.timeIntervalSince1970), iterations: iterations)
        guard try await service.writeVaultHeader(try created.header.serialized(), onlyIfAbsent: true) else {
            throw VaultError.alreadyInitialized
        }
        try await service.installVaultScript()
        return created.master
    }

    /// Clave maestra a partir de la frase.
    func master(passphrase: String) async throws -> Data {
        guard let header = try await header() else { throw VaultError.notInitialized }
        guard let master = try header.unlock(passphrase: passphrase) else { throw VaultError.wrongPassphrase }
        return master
    }

    /// ¿Sigue valiendo una clave maestra guardada en el dispositivo? (la bóveda pudo
    /// recrearse desde otro dispositivo).
    func matches(master: Data) async throws -> Bool {
        guard let header = try await header() else { throw VaultError.notInitialized }
        return VaultKeys(master: master).keyID == header.keyID
    }

    func changePassphrase(master: Data, to passphrase: String) async throws {
        guard passphrase.count >= Self.minimumPassphraseLength else { throw VaultError.weakPassphrase }
        guard let header = try await header() else { throw VaultError.notInitialized }
        guard VaultKeys(master: master).keyID == header.keyID else { throw VaultError.wrongPassphrase }
        _ = try await service.writeVaultHeader(try header.changingPassphrase(master: master, to: passphrase).serialized(),
                                               onlyIfAbsent: false)
    }

    // MARK: - Desbloqueo en el servidor

    func status() async throws -> VaultLockState {
        let output = try await service.runVaultCommand(VaultCommands.status())
        try Self.checkCommon(output)
        guard let state = VaultLockState.parse(output.stdout) else { throw Self.serverError(output) }
        return state
    }

    /// Deja la clave de trabajo en el servidor hasta `now + duration` (también reinstala
    /// el script, por si es de otra versión). Devuelve la caducidad (segundos Unix).
    @discardableResult
    func unlock(master: Data, duration: TimeInterval = defaultUnlockDuration, now: Date = Date()) async throws -> Int {
        let expires = Int(now.addingTimeInterval(max(60, duration)).timeIntervalSince1970)
        try await service.installVaultScript()
        try await service.installVaultHooks()
        let payload = VaultCrypto.unlockPayload(keys: VaultKeys(master: master), expiresAt: expires)
        let reply = try await service.runVaultCommand(VaultCommands.unlock(), input: payload)
        guard reply.hasPrefix(VaultCommands.okPrefix + " ") || reply == VaultCommands.okPrefix else { throw Self.replyError(reply) }
        return expires
    }

    /// Desbloqueo largo de puesto (30 días). Relee los secretos justo antes para no dejar
    /// abierto un mes nada que no sea de oficina.
    @discardableResult
    func unlockLong(master: Data, now: Date = Date()) async throws -> Int {
        switch VaultLongUnlock.eligibility(try await list()) {
        case .allowed: break
        case .empty: throw VaultError.longUnlockNotAllowed([])
        case .notOffice(let names): throw VaultError.longUnlockNotAllowed(names)
        }
        return try await unlock(master: master, duration: VaultLongUnlock.duration, now: now)
    }

    func lock() async throws {
        let output = try await service.runVaultCommand(VaultCommands.lock())
        try Self.checkCommon(output)
        guard output.exitCode == 0 else { throw Self.serverError(output) }
    }

    // MARK: - Secretos

    func list() async throws -> [VaultSecretSummary] {
        let output = try await service.runVaultCommand(VaultCommands.dump())
        try Self.checkCommon(output)
        guard output.exitCode == 0, let secrets = VaultSecretSummary.parseDump(output.stdout) else {
            throw Self.serverError(output)
        }
        return secrets
    }

    /// Crea (`isNew`) o reemplaza un secreto. El valor se cifra aquí.
    func store(name: String, value: Data, meta: VaultSecretMeta, master: Data, isNew: Bool) async throws {
        guard VaultSecretName.isValid(name) else { throw VaultError.invalidName(name) }
        guard meta.isWritable else { throw VaultError.invalidMeta }
        let valueFile = try VaultCrypto.sealValue(value, keys: VaultKeys(master: master))
        try await storeSealed(name: name, valueFile: valueFile, meta: meta, isNew: isNew)
    }

    /// Cambia solo la meta (alcance, aprobación…) conservando el valor cifrado tal cual.
    func updateMeta(name: String, meta: VaultSecretMeta) async throws {
        guard VaultSecretName.isValid(name) else { throw VaultError.invalidName(name) }
        guard meta.isWritable else { throw VaultError.invalidMeta }
        let valueFile = try await service.readVaultFile(VaultScript.valueRelativePath(name))
        guard valueFile.hasPrefix(VaultCrypto.valueHeader) else { throw VaultError.corruptValue(name) }
        try await storeSealed(name: name, valueFile: valueFile, meta: meta, isNew: false)
    }

    /// Valor en claro, para mostrárselo al usuario (tras la biometría, en la UI).
    func reveal(name: String, master: Data) async throws -> Data {
        guard VaultSecretName.isValid(name) else { throw VaultError.invalidName(name) }
        let valueFile = try await service.readVaultFile(VaultScript.valueRelativePath(name))
        do {
            return try VaultCrypto.openValue(valueFile, keys: VaultKeys(master: master))
        } catch {
            throw VaultError.corruptValue(name)
        }
    }

    func delete(name: String) async throws {
        guard VaultSecretName.isValid(name) else { throw VaultError.invalidName(name) }
        let output = try await service.runVaultCommand(VaultCommands.delete(name: name))
        try Self.checkCommon(output)
        guard output.exitCode == 0 else { throw Self.serverError(output) }
    }

    // MARK: - Aprobaciones

    /// Concede a un agente el uso de un secreto que pide aprobación: una vez (10 minutos
    /// para usarla) o durante `duration`. La concesión va firmada con la clave del MAC.
    func approve(_ request: VaultApprovalRequest, master: Data, uses: VaultGrantUses,
                 duration: TimeInterval = 3600, now: Date = Date()) async throws {
        guard VaultSecretName.isValid(request.name) else { throw VaultError.invalidName(request.name) }
        let validity = uses == .once ? VaultGrantUses.onceValidity : max(60, duration)
        let expires = Int(now.addingTimeInterval(validity).timeIntervalSince1970)
        let signature = VaultCrypto.grantSignature(keys: VaultKeys(master: master), name: request.name,
                                                   expiresAt: expires, uses: uses)
        let output = try await service.runVaultCommand(
            VaultCommands.grant(name: request.name, expiresAt: expires, uses: uses, signature: signature, requestID: request.id)
        )
        guard output.exitCode == 0, output.stdout.contains(VaultCommands.okPrefix) else { throw Self.serverError(output) }
    }

    /// Solicitudes pendientes (la misma lectura que la sección `vault` del sondeo).
    func pendingRequests() async throws -> [VaultApprovalRequest] {
        let output = try await service.runVaultCommand(VaultCommands.pollCommand)
        guard output.exitCode == 0 else { throw Self.serverError(output) }
        return VaultApprovalRequest.parse(lines: output.stdout.split(separator: "\n").map(String.init))
    }

    /// Concesiones vigentes (nombre, caducidad y usos; nunca la firma).
    func grants() async throws -> [VaultGrant] {
        let output = try await service.runVaultCommand(VaultGrants.listCommand)
        guard output.exitCode == 0, let grants = VaultGrants.parse(output.stdout) else { throw Self.serverError(output) }
        return grants
    }

    /// Retira una concesión antes de que caduque.
    func revokeGrant(_ name: String) async throws {
        guard let command = VaultGrants.revokeCommand(name: name) else { throw VaultError.invalidName(name) }
        let output = try await service.runVaultCommand(command)
        guard output.exitCode == 0, output.stdout.contains("ARGOS_VAULT_GRANT_REVOKED") else { throw Self.serverError(output) }
    }

    func deny(_ request: VaultApprovalRequest) async throws {
        let output = try await service.runVaultCommand(VaultCommands.deny(requestID: request.id))
        guard output.exitCode == 0 else { throw Self.serverError(output) }
    }

    func audit(limit: Int = 200) async throws -> [VaultAuditEntry] {
        let output = try await service.runVaultCommand(VaultCommands.audit(limit: limit))
        try Self.checkCommon(output)
        guard output.exitCode == 0 else { throw Self.serverError(output) }
        return VaultAuditEntry.parse(output.stdout)
    }

    private func storeSealed(name: String, valueFile: String, meta: VaultSecretMeta, isNew: Bool) async throws {
        let reply = try await service.runVaultCommand(
            VaultCommands.store(name: name, isNew: isNew), input: VaultCommands.storeInput(meta: meta, valueFile: valueFile)
        )
        if reply.contains("ARGOS_VAULT_EXISTS") { throw VaultError.exists(name) }
        guard reply.hasPrefix(VaultCommands.okPrefix + " ") || reply == VaultCommands.okPrefix else { throw Self.replyError(reply) }
    }

    // MARK: - Errores del script

    static func checkCommon(_ output: VaultCommandOutput) throws {
        if output.stderr.contains("ARGOS_VAULT_NO_OPENSSL") { throw VaultError.noOpenSSL }
    }

    static func serverError(_ output: VaultCommandOutput) -> VaultError {
        let detail = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .server(detail.isEmpty ? String(output.exitCode) : String(detail.prefix(300)))
    }

    static func replyError(_ reply: String) -> VaultError {
        if reply.contains("ARGOS_VAULT_NO_OPENSSL") { return .noOpenSSL }
        let detail = reply.replacingOccurrences(of: "argos-secret:", with: "")
            .replacingOccurrences(of: "ARGOS_VAULT_ERROR", with: "").trimmingCharacters(in: .whitespaces)
        return .server(detail.isEmpty ? reply : detail)
    }
}
