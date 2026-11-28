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
        /// Claude guardó un valor (`argos-secret save`): no entra en la bóveda hasta que el usuario
        /// lo acepte con Face ID. `replacing`: ya hay uno con ese nombre.
        case save(SecretMailboxEntry, replacing: Bool)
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
        case .save(let entry, _): return "\(serverID)|box|\(entry.id)"
        }
    }

    var names: [String] {
        switch kind {
        case .deliver(let request, _), .exec(let request): return request.names
        case .save(let entry, _): return [entry.name]
        }
    }

    var request: SecretRequest? {
        switch kind {
        case .deliver(let request, _), .exec(let request): return request
        case .save: return nil
        }
    }

    var destination: SecretDestination? {
        switch kind {
        case .deliver(_, let destination): return destination
        case .exec: return .exec
        case .save: return nil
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
        case .save(_, let replacing):
            return replacing
                ? String(localized: "Claude quiere reemplazar \(names) en tu bóveda (desde \(serverName))")
                : String(localized: "Claude quiere guardar \(names) en tu bóveda (desde \(serverName))")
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
    /// Dónde escribió ESTE dispositivo cada secreto: lo único que decide rotar y revocar.
    private(set) var deliveries = SecretDeliveryLedger()
    private(set) var activity: [SecretActivity] = []
    var lastError: String?

    // MARK: Dependencias

    let vault: any SecretVaultStoring
    @ObservationIgnored let authenticator: any SecretAuthenticating
    @ObservationIgnored private let approvalStore: SecretApprovalStore
    @ObservationIgnored private let deliveryStore: SecretDeliveryStore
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
        deliveryStore: SecretDeliveryStore = SecretDeliveryStore(),
        isLocked: @escaping @MainActor () -> Bool = { false },
        deviceName: @escaping @MainActor () -> String = { PortForwardDevice.name },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.vault = vault
        self.authenticator = authenticator
        self.approvalStore = approvalStore
        self.deliveryStore = deliveryStore
        self.isLocked = isLocked
        self.deviceName = deviceName
        self.now = now
        approvals = approvalStore.load()
        deliveries = deliveryStore.load()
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

    /// Valores recordados para cada nombre, si TODOS están cubiertos y en la bóveda. `exec`
    /// NUNCA se cumple solo: la orden la describe el servidor y se puede falsificar, así que
    /// siempre pide presencia; lo recordado solo preselecciona el valor (`suggestedChoices`).
    private func rememberedChoices(for item: PendingSecret) -> [String: SecretValueChoice]? {
        guard let request = item.request, request.operation == .request else { return nil }
        let choices = suggestedChoices(for: item)
        return choices.count == item.names.count ? choices : nil
    }

    /// Lo recordado para cada nombre (para preseleccionarlo en la hoja de aprobación).
    func suggestedChoices(for item: PendingSecret) -> [String: SecretValueChoice] {
        guard let destination = item.destination else { return [:] }
        var choices: [String: SecretValueChoice] = [:]
        for name in item.names {
            if let approval = approvals.match(
                serverID: item.serverID, projectRoot: item.projectRoot, name: name, destination: destination.canonical, command: nil
            ), vaultItem(named: approval.vaultName) != nil {
                choices[name] = .vault(approval.vaultName)
            }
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
        // Nada del servidor entra solo en la bóveda (envenenamiento): siempre se acepta con Face ID.
        let project = SecretRequestResolver.locate([entry.workingDirectory, entry.physicalDirectory], in: context.projects)?.project
        let item = PendingSecret(
            serverID: context.serverID, serverName: context.serverName,
            projectName: project?.name ?? entry.workingDirectory, projectRoot: project?.path ?? entry.workingDirectory,
            sessionName: project?.sessionName ?? "", kind: .save(entry, replacing: vaultItem(named: entry.name) != nil)
        )
        pending.append(item)
        onNewPending?(item)
    }

    /// ¿Sustituiría ahora mismo a un secreto de la bóveda? (estado ACTUAL, no el del pendiente).
    func currentlyReplaces(_ entry: SecretMailboxEntry) -> Bool {
        reloadVault()
        return vaultItem(named: entry.name) != nil
    }

    /// Rehace el pendiente de un `save` con el estado actual de la bóveda (y avisa).
    func refreshSavePending(_ item: PendingSecret, entry: SecretMailboxEntry) {
        let fresh = PendingSecret(
            serverID: item.serverID, serverName: item.serverName, projectName: item.projectName,
            projectRoot: item.projectRoot, sessionName: item.sessionName,
            kind: .save(entry, replacing: vaultItem(named: entry.name) != nil)
        )
        if let index = pending.firstIndex(where: { $0.id == item.id }) {
            pending[index] = fresh
        } else {
            pending.append(fresh)
        }
        lastError = String(localized: "La bóveda cambió mientras lo revisabas: vuelve a mirarlo antes de aceptar \(entry.name).")
    }

    /// Recoge el valor, lo guarda en la bóveda y lo borra del servidor (sobrescrito). Justo antes
    /// de escribir vuelve a mirar la bóveda: si `expectReplacing` ya no es cierto, no escribe
    /// nada y deja el pendiente rehecho para que el usuario lo vea otra vez.
    @discardableResult
    func pickUp(_ entry: SecretMailboxEntry, context: SecretServerContext, expectReplacing: Bool) async -> Bool {
        let key = "\(context.serverID)|box|\(entry.id)"
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        do {
            let result = try await context.runner.runSecretOperation(.readMailbox(id: entry.id))
            guard result.succeeded, let data = result.mailboxValue else { throw result.failure ?? .noResponse }
            let value = SecretMailboxValue.decode(data, raw: entry.raw)
            let project = SecretRequestResolver.locate([entry.workingDirectory, entry.physicalDirectory], in: context.projects)?.project
            guard currentlyReplaces(entry) == expectReplacing else {
                handled.remove(key)
                refreshSavePending(PendingSecret(
                    serverID: context.serverID, serverName: context.serverName,
                    projectName: project?.name ?? entry.workingDirectory, projectRoot: project?.path ?? entry.workingDirectory,
                    sessionName: project?.sessionName ?? "", kind: .save(entry, replacing: expectReplacing)
                ), entry: entry)
                return false
            }
            let origin = String(localized: "Claude en \(context.serverName) · \(project?.name ?? entry.workingDirectory)")
            try vault.save(name: entry.name, value: value, note: entry.reason, generated: false, origin: origin)
            _ = try await context.runner.runSecretOperation(.shredMailbox(id: entry.id))
            reloadVault()
            note(context.serverName, String(localized: "\(entry.name) guardado en la bóveda (lo dejó Claude)."), failed: false)
            return true
        } catch {
            note(context.serverName, String(localized: "No se pudo recoger \(entry.name): \(error.userMessage)"), failed: true)
            return false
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

    func saveDeliveries(_ transform: (inout SecretDeliveryLedger) -> Void) {
        transform(&deliveries)
        deliveryStore.save(deliveries)
    }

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

    /// Quita del inventario mostrado la entrada con ese nombre, proyecto y destino.
    func dropPlacement(matching placement: SecretPlacement, serverID: UUID) {
        placements[serverID]?.removeAll {
            $0.name == placement.name && $0.project == placement.project && $0.destination == placement.destination
        }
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
