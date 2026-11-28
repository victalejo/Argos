//
//  SecretBroker.swift
//  ArgosCore
//
//  El gestor de secretos en la app (Mac e iPhone/iPad): recibe lo que trae el sondeo de cada
//  servidor (peticiones, buzones de `save` e inventario), cumple solo lo recordado, deja lo
//  demás en «Te necesita» y, al aprobarlo el usuario con Face ID, escribe el valor en el
//  servidor. Ver docs/secretos.md (modelo de amenazas).
//
//  Reglas que se cumplen aquí:
//   - Nada se entrega con la app bloqueada (`isLocked`).
//   - Una petición solo vale si su carpeta está dentro de un proyecto de Argos de ESE
//     servidor; el destino se valida contra él (sin `..`, sin rutas absolutas).
//   - «Recordar» cubre exactamente servidor + proyecto + nombre + destino (+ orden en `exec`).
//   - Límite de peticiones por servidor y hora (`SecretRateLimiter`).
//   - Un `save` de Claude con un nombre que YA existe en la bóveda no lo pisa sin aprobación.
//

import Foundation
import Observation

/// Un servidor tal como lo ve el gestor en esta vuelta.
struct SecretServerContext: Sendable {
    let serverID: UUID
    let serverName: String
    let projects: [Project]
    let runner: any SecretRemoteRunning
}

/// Algo que espera la aprobación del usuario.
struct PendingSecret: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Escribir `request.name` en `destination` (o generarlo, con o sin destino).
        case deliver(SecretRequest, SecretDestination?)
        /// Ejecutar una orden con secretos en su entorno.
        case exec(SecretRequest)
        /// Claude guardó un valor con un nombre que ya está en la bóveda.
        case overwrite(SecretMailboxEntry)
    }

    let serverID: UUID
    let serverName: String
    let projectName: String
    let projectRoot: String
    let sessionName: String
    let kind: Kind

    var id: String {
        switch kind {
        case .deliver(let request, _), .exec(let request): return "\(serverID)|\(request.id)"
        case .overwrite(let entry): return "\(serverID)|box|\(entry.id)"
        }
    }

    var names: [String] {
        switch kind {
        case .deliver(let request, _), .exec(let request): return request.names
        case .overwrite(let entry): return [entry.name]
        }
    }

    var request: SecretRequest? {
        switch kind {
        case .deliver(let request, _), .exec(let request): return request
        case .overwrite: return nil
        }
    }

    var destination: SecretDestination? {
        switch kind {
        case .deliver(_, let destination): return destination
        case .exec: return .exec
        case .overwrite: return nil
        }
    }

    var isGenerate: Bool { request?.operation == .generate }

    /// Título del aviso («Claude pide STRIPE_KEY para web → .env»).
    var title: String {
        let names = self.names.joined(separator: ", ")
        switch kind {
        case .deliver(let request, let destination):
            let target = destination?.canonical ?? String(localized: "la bóveda")
            return request.operation == .generate
                ? String(localized: "Claude quiere generar \(names) para \(projectName) → \(target)")
                : String(localized: "Claude pide \(names) para \(projectName) → \(target)")
        case .exec:
            return String(localized: "Claude quiere ejecutar una orden con \(names) en \(projectName)")
        case .overwrite:
            return String(localized: "Claude quiere reemplazar \(names) en tu bóveda")
        }
    }
}

/// Qué valor se entrega para un nombre.
enum SecretValueChoice: Equatable, Sendable {
    /// Un elemento de la bóveda.
    case vault(String)
    /// Un valor nuevo (pegado): se guarda en la bóveda con el nombre pedido.
    case newValue(String)
    /// Generar uno fuerte en el dispositivo (se guarda en la bóveda).
    case generate(length: Int, alphabet: SecretGenerator.Alphabet)
}

/// Algo que hizo el gestor (para la pantalla Secretos; sin valores).
struct SecretActivity: Identifiable, Equatable, Sendable {
    let id = UUID()
    let date: Date
    let serverName: String
    let text: String
    let failed: Bool
}

@MainActor
@Observable
final class SecretBroker {

    // MARK: Estado visible

    /// Lo que espera al usuario (más antiguo primero).
    private(set) var pending: [PendingSecret] = []
    /// Inventario por servidor (lo trae el sondeo).
    private(set) var placements: [UUID: [SecretPlacement]] = [:]
    /// Avisos de fuga (sin valores).
    private(set) var leaks: [SecretLeak] = []
    /// Elementos de la bóveda (nombres y metadatos).
    private(set) var vaultItems: [SecretVaultItem] = []
    private(set) var approvals = SecretApprovalBook()
    private(set) var activity: [SecretActivity] = []
    var lastError: String?

    // MARK: Dependencias

    let vault: any SecretVaultStoring
    @ObservationIgnored let authenticator: any SecretAuthenticating
    @ObservationIgnored private let approvalStore: SecretApprovalStore
    @ObservationIgnored private let isLocked: @MainActor () -> Bool
    @ObservationIgnored private let deviceName: @MainActor () -> String
    /// Aviso de algo nuevo pendiente (la plataforma decide cómo: notificación, bandeja…).
    @ObservationIgnored var onNewPending: (@MainActor (PendingSecret) -> Void)?

    @ObservationIgnored private(set) var contexts: [UUID: SecretServerContext] = [:]
    @ObservationIgnored private var handled: Set<String> = []
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var rateLimiter = SecretRateLimiter()
    @ObservationIgnored private var installed: Set<UUID> = []
    @ObservationIgnored private var reinjectedAt: [String: Date] = [:]
    @ObservationIgnored private let now: @MainActor () -> Date

    static let reinjectInterval: TimeInterval = 600
    static let activityLimit = 50

    init(
        vault: any SecretVaultStoring = KeychainSecretVault(),
        authenticator: any SecretAuthenticating = DeviceOwnerAuthenticator(),
        approvalStore: SecretApprovalStore = SecretApprovalStore(),
        isLocked: @escaping @MainActor () -> Bool = { false },
        deviceName: @escaping @MainActor () -> String = { PortForwardDevice.name },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.vault = vault
        self.authenticator = authenticator
        self.approvalStore = approvalStore
        self.isLocked = isLocked
        self.deviceName = deviceName
        self.now = now
        approvals = approvalStore.load()
        reloadVault()
    }

    // MARK: - Bóveda

    func reloadVault() {
        do {
            vaultItems = try vault.items()
            let key = try? vault.fingerprintKey()
            var map: [String: String] = [:]
            for item in vaultItems { for fingerprint in item.fingerprints { map[fingerprint] = item.name } }
            SecretFingerprintRedaction.shared.update(fingerprints: map, key: key)
        } catch {
            lastError = error.userMessage
        }
    }

    func vaultItem(named name: String) -> SecretVaultItem? {
        vaultItems.first { $0.name == name }
    }

    // MARK: - Lo que trae el sondeo

    /// Una vuelta del sondeo de un servidor. `reading == nil`: la sección no llegó completa.
    func absorb(_ context: SecretServerContext, reading: SecretPollReading?) async {
        contexts[context.serverID] = context
        await installIfNeeded(context)
        guard let reading else { return }
        placements[context.serverID] = reading.placements
        // Lo que ya no está en el servidor deja de estar pendiente.
        let liveIDs = Set(reading.requests.map { "\(context.serverID)|\($0.id)" } + reading.mailbox.map { "\(context.serverID)|box|\($0.id)" })
        pending.removeAll { $0.serverID == context.serverID && !liveIDs.contains($0.id) }
        handled = handled.filter { !$0.hasPrefix("\(context.serverID)|") || liveIDs.contains($0) }
        guard !isLocked() else { return }
        for request in reading.requests { await consider(request, context: context) }
        for entry in reading.mailbox { await consider(entry, context: context) }
        await reinjectMissing(context)
    }

    /// Un servidor que se borró o se desconectó: fuera su estado.
    func forget(serverID: UUID) {
        contexts[serverID] = nil
        placements[serverID] = nil
        pending.removeAll { $0.serverID == serverID }
        leaks.removeAll { $0.serverID == serverID }
        installed.remove(serverID)
    }

    private func installIfNeeded(_ context: SecretServerContext) async {
        guard !installed.contains(context.serverID) else { return }
        installed.insert(context.serverID)
        do {
            try await context.runner.installSecretTool()
        } catch {
            installed.remove(context.serverID)
            Log.ssh.notice("Secretos: no se pudo instalar argos-secret: \(error.userMessage, privacy: .public)")
        }
    }

    // MARK: - Peticiones

    private func consider(_ request: SecretRequest, context: SecretServerContext) async {
        let key = "\(context.serverID)|\(request.id)"
        guard !handled.contains(key), !inFlight.contains(key), !pending.contains(where: { $0.id == key }) else { return }
        guard rateLimiter.admit(serverID: context.serverID, now: now()) else {
            handled.insert(key)
            await refuse(request, context: context, error: .rateLimited)
            return
        }
        switch SecretRequestResolver.resolve(request, projects: context.projects) {
        case .failure(let error):
            handled.insert(key)
            await refuse(request, context: context, error: error)
        case .success(let resolved):
            let item = PendingSecret(
                serverID: context.serverID, serverName: context.serverName, projectName: resolved.project.name,
                projectRoot: resolved.project.path, sessionName: resolved.project.sessionName,
                kind: request.operation == .exec ? .exec(request) : .deliver(request, resolved.destination)
            )
            if let choices = rememberedChoices(for: item) {
                handled.insert(key)
                await fulfill(item, choices: choices, context: context, automatic: true)
            } else {
                pending.append(item)
                onNewPending?(item)
            }
        }
    }

    /// Valores recordados para cada nombre, si TODOS están cubiertos y en la bóveda.
    private func rememberedChoices(for item: PendingSecret) -> [String: SecretValueChoice]? {
        guard let destination = item.destination, let request = item.request, request.operation != .generate else { return nil }
        var choices: [String: SecretValueChoice] = [:]
        for name in item.names {
            guard let approval = approvals.match(
                serverID: item.serverID, projectRoot: item.projectRoot, name: name,
                destination: destination.canonical, command: request.operation == .exec ? request.command : nil
            ), vaultItem(named: approval.vaultName) != nil else { return nil }
            choices[name] = .vault(approval.vaultName)
        }
        return choices
    }

    private func refuse(_ request: SecretRequest, context: SecretServerContext, error: SecretDeliveryError) async {
        let message = error.errorDescription ?? ""
        let operation = request.operation == .exec
            ? SecretRemoteOperation.refuseExec(requestID: request.id, message: message)
            : SecretRemoteOperation.respond(requestID: request.id, outcome: "error " + message)
        _ = try? await context.runner.runSecretOperation(operation)
        note(context.serverName, String(localized: "Rechazada la petición de \(request.names.joined(separator: ", ")): \(message)"), failed: true)
    }

    // MARK: - Buzones (`argos-secret save`)

    private func consider(_ entry: SecretMailboxEntry, context: SecretServerContext) async {
        let key = "\(context.serverID)|box|\(entry.id)"
        guard !handled.contains(key), !inFlight.contains(key), !pending.contains(where: { $0.id == key }) else { return }
        if vaultItem(named: entry.name) == nil {
            handled.insert(key)
            await pickUp(entry, context: context)
            return
        }
        let project = SecretRequestResolver.locate([entry.workingDirectory, entry.physicalDirectory], in: context.projects)?.project
        let item = PendingSecret(
            serverID: context.serverID, serverName: context.serverName,
            projectName: project?.name ?? entry.workingDirectory, projectRoot: project?.path ?? entry.workingDirectory,
            sessionName: project?.sessionName ?? "", kind: .overwrite(entry)
        )
        pending.append(item)
        onNewPending?(item)
    }

    /// Recoge el valor, lo guarda en la bóveda y lo borra del servidor (sobrescrito).
    func pickUp(_ entry: SecretMailboxEntry, context: SecretServerContext) async {
        let key = "\(context.serverID)|box|\(entry.id)"
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        do {
            let result = try await context.runner.runSecretOperation(.readMailbox(id: entry.id))
            guard result.succeeded, let data = result.mailboxValue else { throw result.failure ?? .noResponse }
            let value = SecretMailboxValue.decode(data, raw: entry.raw)
            let project = SecretRequestResolver.locate([entry.workingDirectory, entry.physicalDirectory], in: context.projects)?.project
            let origin = String(localized: "Claude en \(context.serverName) · \(project?.name ?? entry.workingDirectory)")
            try vault.save(name: entry.name, value: value, note: entry.reason, generated: false, origin: origin)
            _ = try await context.runner.runSecretOperation(.shredMailbox(id: entry.id))
            reloadVault()
            note(context.serverName, String(localized: "\(entry.name) guardado en la bóveda (lo dejó Claude)."), failed: false)
        } catch {
            note(context.serverName, String(localized: "No se pudo recoger \(entry.name): \(error.userMessage)"), failed: true)
        }
    }

    // MARK: - Utilidades

    func note(_ serverName: String, _ text: String, failed: Bool) {
        activity.insert(SecretActivity(date: now(), serverName: serverName, text: text, failed: failed), at: 0)
        if activity.count > Self.activityLimit { activity.removeLast(activity.count - Self.activityLimit) }
        if failed { Log.ssh.notice("Secretos: \(text, privacy: .private)") }
    }

    func removePending(_ item: PendingSecret) {
        pending.removeAll { $0.id == item.id }
        handled.insert(item.id)
    }

    func isInFlight(_ item: PendingSecret) -> Bool { inFlight.contains(item.id) }

    func beginFlight(_ id: String) -> Bool { inFlight.insert(id).inserted }
    func endFlight(_ id: String) { inFlight.remove(id) }

    func saveApprovals(_ transform: (inout SecretApprovalBook) -> Void) {
        transform(&approvals)
        approvalStore.save(approvals)
    }

    var lockedNow: Bool { isLocked() }
    var currentDeviceName: String { deviceName() }
    var currentDate: Date { now() }

    func addLeaks(_ new: [SecretLeak], replacingServer serverID: UUID? = nil, root: String? = nil, kinds: Set<SecretLeak.Kind>? = nil) {
        if let serverID, let root {
            leaks.removeAll { $0.serverID == serverID && $0.projectRoot == root && (kinds?.contains($0.kind) ?? true) }
        }
        for leak in new where !leaks.contains(leak) { leaks.append(leak) }
    }

    func dropPlacement(_ placement: SecretPlacement, serverID: UUID) {
        placements[serverID]?.removeAll { $0 == placement }
    }

    func dismissLeak(_ leak: SecretLeak) {
        leaks.removeAll { $0 == leak }
    }

    func reinjectAllowed(_ key: String) -> Bool {
        if let last = reinjectedAt[key], now().timeIntervalSince(last) < Self.reinjectInterval { return false }
        reinjectedAt[key] = now()
        return true
    }

    func admit(_ serverID: UUID) -> Bool { rateLimiter.admit(serverID: serverID, now: now()) }
}

/// Valor de un buzón: el salto de línea final de `echo … |` se quita salvo `--raw`.
enum SecretMailboxValue {
    static func decode(_ data: Data, raw: Bool) -> String {
        var text = String(decoding: data, as: UTF8.self)
        guard !raw else { return text }
        if text.hasSuffix("\r\n") { text.removeLast() } else if text.hasSuffix("\n") { text.removeLast() }
        return text
    }
}
