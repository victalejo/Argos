//
//  ServerHub.swift
//  ArgosiOS
//
//  Estado compartido de la app de iPhone/iPad: los servidores (`ServerStore`), un
//  `SessionsViewModel` por servidor (lista de proyectos y sesiones) y los terminales
//  vivos. Reutilizar el view model mantiene UNA conexión SSH por servidor; reutilizar
//  el controlador hace que volver a un terminal sea instantáneo: al cambiar a Archivos,
//  Cambios o Agentes (o al girar) el terminal se aparca unos minutos en vez de cerrarse
//  (`TerminalKeepAlivePool`).
//

import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class ServerHub {
    let store: ServerStore
    /// Ignorado por Observation: se rellena perezosamente desde las vistas, y escribir
    /// estado observado durante `body` provoca invalidaciones en bucle.
    @ObservationIgnored private var viewModels: [Server.ID: SessionsViewModel] = [:]
    @ObservationIgnored private var terminals: [SessionHandle: TouchTerminalController] = [:]
    /// Cuáles están en pantalla y cuáles aparcados (y desde cuándo).
    @ObservationIgnored private var keepAlive = TerminalKeepAlivePool<SessionHandle>()
    @ObservationIgnored private var keepAliveSweep: Task<Void, Never>?
    /// Vistas que muestran cada terminal. Al girar o redimensionar, la vista nueva puede
    /// aparecer antes de que desaparezca la vieja: solo se aparca cuando no queda ninguna.
    @ObservationIgnored private var terminalViewers: [SessionHandle: Int] = [:]
    @ObservationIgnored private let reachability = NetworkReachability()
    /// Paso real por segundo plano (no por `.inactive`).
    @ObservationIgnored private var lifecycle = BackgroundTransitionTracker()
    @ObservationIgnored private var detachTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var agents: [String: (server: Server.ID, session: PersistentAgentSession)] = [:]
    /// Agentes que estaban enganchados al pasar a segundo plano (se reenganchan al volver).
    @ObservationIgnored private var suspendedAgents: [(server: Server.ID, session: PersistentAgentSession)] = []

    /// Destino pedido al tocar una notificación. Lo consume la vista que lo resuelve.
    var pendingRoute: NotificationRoute?
    /// Chat de agente persistente que abrir en cuanto su proyecto muestre los agentes (lo
    /// consume `AgentsView`).
    var pendingAgentID: String?
    @ObservationIgnored private var routeExpiry: Task<Void, Never>?
    /// Con la app bloqueada (Face ID) los avisos tocados esperan aquí al desbloqueo. Arranca
    /// bloqueada si el bloqueo está activo (como `AppLock`): un atajo o aviso que llegue
    /// antes de pintar la interfaz no se abre sin la cara.
    @ObservationIgnored private var isLocked = UserDefaults.standard.bool(forKey: AppLockPolicy.enabledKey)
    @ObservationIgnored private var deferredRoute: NotificationRoute?
    /// Terminal (sesión y ventana) que hay en pantalla: de esa ventana no se avisa con la
    /// app delante. Con dueño: al girar, la vista nueva aparece antes de que se vaya la
    /// vieja, y la vieja no debe borrar el foco de la nueva.
    @ObservationIgnored private(set) var terminalFocus: TerminalFocus?
    @ObservationIgnored private var terminalFocusOwner: UUID?
    /// ¿Tiene cada servidor los hooks de Claude de Argos? (`nil`: sin comprobar).
    private(set) var claudeHooks: [Server.ID: Bool] = [:]
    @ObservationIgnored private var activityPoll: Task<Void, Never>?
    /// Cambia al arrancar y al parar el sondeo: una respuesta que llega tarde no avisa.
    @ObservationIgnored private var pollGeneration = 0

    /// Sincronización de servidores y huellas con el Mac y otros iPhone/iPad (iCloud).
    @ObservationIgnored private(set) var cloudSync: CloudServerSync?
    /// Bandeja «Te necesita» (se alimenta del sondeo de Claude y del de agentes).
    let attention = AttentionCenter()
    /// Tareas de Argos 3.0: unión del log de trabajo de todos los servidores.
    let workLog = WorkLogStore(actor: WorkDevice.actor(platform: "ios"))

    init(store: ServerStore = ServerStore(), syncWithICloud: Bool = true) {
        self.store = store
        guard syncWithICloud else { return }
        let sync = CloudServerSync(store: store)
        // Borrado en otro dispositivo: limpiar lo de este (conexiones, secretos, clave).
        sync.onRemoteRemoval = { [weak self] server in self?.forgetLocally(server) }
        sync.start()
        cloudSync = sync
    }

    /// Vigila la red para reintentar en el acto los terminales caídos.
    func startNetworkMonitoring() {
        reachability.onRestored = { [weak self] in
            self?.terminals.values.forEach { $0.networkDidReturn() }
        }
        reachability.start()
    }

    // MARK: - Servidores

    /// Guarda un servidor nuevo o editado, con su secreto (contraseña o passphrase).
    func save(_ server: Server, secret: String?, isNew: Bool) throws {
        switch server.authMethod {
        case .password:
            try KeychainStore.setPassword(secret, for: server.id)
            KeychainStore.deletePassphrase(for: server.id)
            ImportedKeyStore.remove(for: server.id)
        case .key:
            try KeychainStore.setPassphrase(server.requiresPassphrase ? secret : nil, for: server.id)
            KeychainStore.deletePassword(for: server.id)
        }
        if isNew { store.add(server) } else { store.update(server) }
        disconnect(server.id)
    }

    /// Servidor del QR del Mac: guarda su clave dedicada y fija la huella de host key que
    /// verificó el Mac. Si ese servidor ya está (llegó por iCloud), le pone la clave en vez
    /// de duplicarlo.
    @discardableResult
    func importTransfer(_ transfer: ServerTransfer) throws -> Server {
        guard !transfer.conflictsWithTrustedHostKey() else {
            throw ServerTransfer.HostKeyConflictError(endpoint: "\(transfer.host):\(transfer.port)")
        }
        let existing = transfer.matchingServer(in: store.servers) { ImportedKeyStore.needsImport($0) }
        let id = existing?.id ?? UUID()
        let pem = Data(try transfer.privateKeyPEM().utf8)
        let path = try ImportedKeyStore.store(pem, for: id)
        var server = existing ?? Server(
            id: id,
            name: transfer.name,
            host: transfer.host,
            port: transfer.port,
            username: transfer.username,
            authMethod: .key,
            privateKeyPath: path
        )
        server.privateKeyPath = path
        server.requiresPassphrase = false // la clave dedicada del QR no lleva passphrase
        do {
            try save(server, secret: nil, isNew: existing == nil)
        } catch {
            ImportedKeyStore.remove(for: id) // el servidor no tenía clave antes del QR
            throw error
        }
        if let fingerprint = transfer.hostKeyFingerprint {
            TOFUHostKeyValidator.trustIfUnknown(fingerprint: fingerprint, host: transfer.host, port: transfer.port)
        }
        return server
    }

    /// Borra el servidor con TODO lo suyo: secretos, clave importada, conexiones y su
    /// huella de host key (si ningún otro servidor usa el mismo host y puerto).
    func remove(_ server: Server) {
        forgetLocally(server)
        store.remove(server)
        let shared = store.servers.contains { $0.host == server.host && $0.port == server.port }
        if !shared { TOFUHostKeyValidator.forget(host: server.host, port: server.port) }
    }

    /// Lo propio de este dispositivo de un servidor que ya no está.
    private func forgetLocally(_ server: Server) {
        disconnect(server.id)
        KeychainStore.deletePassword(for: server.id)
        KeychainStore.deletePassphrase(for: server.id)
        ImportedKeyStore.remove(for: server.id)
        DetailModePreferences.forget(serverID: server.id)
        attention.forget(serverID: server.id)
        workLog.forget(serverID: server.id)
    }

    /// Proyectos de los servidores ya abiertos, para las tareas.
    /// Hoja de fuentes de la oficina de un proyecto (por la conexión con el servidor de la oficina).
    func officeSourcesTarget(project: Project, server: Server) -> OfficeSourcesTarget? {
        guard let officeID = workLog.officeServerID, let office = store.server(withID: officeID),
              let transport = viewModel(for: office).service as? any WorkTransport
        else { return nil }
        return OfficeSourcesTarget(project: WorkTask.ProjectRef(id: project.id, node: server.name, name: project.name),
                                   transport: transport)
    }

    /// Conexión con el servidor de la oficina (el que lee WhatsApp), para enviar respuestas.
    func officeReplyTransport() -> (any WorkTransport)? {
        guard let officeID = workLog.officeServerID, let office = store.server(withID: officeID) else { return nil }
        return viewModel(for: office).service as? any WorkTransport
    }

    var workProjects: [WorkTask.ProjectRef] {
        WorkTaskListing.projectRefs(store.servers.compactMap { server in
            viewModels[server.id].map { (node: server.name, projects: $0.projects) }
        })
    }

    /// Servidor del proyecto de la tarea (por su nodo) y su conexión, para lanzarla con un agente.
    func workLaunchTarget(for task: WorkTask) -> WorkTaskLaunchTarget? {
        guard let node = task.project?.node, let server = store.servers.first(where: { $0.name == node }) else { return nil }
        return WorkTaskLaunchTarget(task: task, serverID: server.id, node: node, service: viewModel(for: server).service)
    }

    /// Servidores ya abiertos que pueden hacer de central o de nodo de las tareas.
    func workHubCandidates() -> [WorkHubCandidate] {
        store.servers.compactMap { server in
            guard let transport = viewModels[server.id]?.service as? any WorkTransport else { return nil }
            return WorkHubCandidate(
                id: server.id, name: server.name, host: server.host, port: server.port, user: server.username,
                fingerprint: TOFUHostKeyValidator.trustedFingerprint(host: server.host, port: server.port), transport: transport
            )
        }
    }

    // MARK: - Sesiones

    /// Uso de Claude en un servidor ya abierto (no abre ninguno).
    func claudeLimits(for serverID: Server.ID) -> ClaudeLimitsStatus? {
        viewModels[serverID]?.claudeLimits
    }

    func viewModel(for server: Server) -> SessionsViewModel {
        if let existing = viewModels[server.id] { return existing }
        let viewModel = SessionsViewModel(service: server.makeService())
        viewModels[server.id] = viewModel
        let serverID = server.id
        let client = (viewModel.service as? any WorkTransport).map(WorkLogClient.init(transport:))
        viewModel.onWorkStatus = { [weak self] status in
            guard let self else { return }
            Task {
                await self.workLog.absorb(status: status, serverID: serverID, client: client)
                OfficeServerMemory.remember(self.workLog.officeServerID)
            }
        }
        return viewModel
    }

    /// Conecta el servidor donde se vio la oficina la última vez (`OfficeServerMemory`): los
    /// servidores se abren a demanda y sin él no se editan Fuentes ni Avisos.
    func loadRememberedOffice() {
        guard let server = OfficeServerMemory.server(in: store.servers), !ImportedKeyStore.needsImport(server) else { return }
        let viewModel = self.viewModel(for: server)
        if case .idle = viewModel.state { Task { await viewModel.load() } }
    }

    /// «Conectar servidores» de la oficina: abre los que aún no se abrieron, para encontrar
    /// cuál la tiene.
    func connectIdleServers() {
        connectAttempts &+= 1
        for server in store.servers where !ImportedKeyStore.needsImport(server) {
            let viewModel = self.viewModel(for: server)
            if case .idle = viewModel.state { Task { await viewModel.load() } }
        }
    }

    /// Sube con cada «Conectar servidores». `viewModels` no se observa: leerlo en
    /// `officeServerReach` hace que la vista vuelva a mirar los view models recién creados.
    private var connectAttempts = 0

    /// Qué puede hacer ahora «Conectar servidores» (`OfficeServerReach`). Un servidor sin
    /// view model aún no se ha abierto; los que esperan su clave no se pueden conectar.
    var officeServerReach: OfficeServerReach {
        _ = connectAttempts
        let states = store.servers
            .filter { !ImportedKeyStore.needsImport($0) }
            .map { (server: Server) -> SessionsLoadState in viewModels[server.id]?.state ?? .idle }
        return OfficeServerReach.of(states)
    }

    /// La app se bloquea o se desbloquea (`AppLockPolicy.shouldDeferIncoming`). Al
    /// desbloquear se atiende el último aviso tocado mientras estaba bloqueada.
    func setLocked(_ locked: Bool) {
        isLocked = locked
        guard !locked, let route = deferredRoute else { return }
        deferredRoute = nil
        follow(route)
    }

    /// Aviso tocado: pide abrir su destino, si su servidor sigue existiendo.
    func follow(_ route: NotificationRoute) {
        if isLocked {
            deferredRoute = route
            return
        }
        routeExpiry?.cancel()
        guard store.server(withID: route.serverID) != nil else {
            pendingRoute = nil
            return
        }
        pendingRoute = route
        routeExpiry = Task { @MainActor [weak self] in await self?.expire(route) }
    }

    /// Olvida el destino si no se pudo abrir: el plazo corre desde que la conexión con su
    /// servidor se resolvió (no desde el toque; conectar tras volver de segundo plano
    /// puede tardar), con un tope. Que la app saltara a esa sesión minutos después, al
    /// reconectar, sería desconcertante.
    private func expire(_ route: NotificationRoute) async {
        let clock = ContinuousClock()
        let tapped = clock.now
        var settledAt: ContinuousClock.Instant?
        while pendingRoute == route {
            let now = clock.now
            if settledAt == nil, isSettled(route.serverID) { settledAt = now }
            if NotificationRouteExpiry.shouldExpire(elapsed: now - tapped, sinceSettled: settledAt.map { now - $0 }) {
                pendingRoute = nil
                return
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    /// La conexión con el servidor ya se resolvió (cargada o con un error a la vista).
    private func isSettled(_ serverID: Server.ID) -> Bool {
        guard let state = viewModels[serverID]?.state else { return false }
        switch state {
        case .idle, .verifying, .installing, .configuring, .loading: return false
        case .loaded, .tmuxMissing, .hostKeyChanged, .failed: return true
        }
    }

    /// View models ya creados, con su servidor tal como está guardado ahora.
    func loadedViewModels() -> [(server: Server, viewModel: SessionsViewModel)] {
        viewModels.compactMap { id, viewModel in
            store.server(withID: id).map { ($0, viewModel) }
        }
    }

    // MARK: - Estado de Claude en tmux

    /// Cada cuánto se lee el estado de Claude Code de los servidores conectados.
    private static let activityPollInterval: Duration = .seconds(5)

    /// Con la app delante: sondea el estado de Claude Code en las ventanas tmux de los
    /// servidores conectados (insignia en la lista y aviso al terminar o pedir permiso).
    /// Vive aquí y no en una vista porque en iPhone la lista de proyectos desaparece al
    /// entrar en el terminal, que es justo cuando hace falta.
    func startActivityPolling() {
        guard activityPoll == nil else { return }
        loadRememberedOffice()
        pollGeneration += 1
        let generation = pollGeneration
        startAgentWatch()
        activityPoll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // Una tarea por servidor: uno con la conexión colgada no retrasa a los demás.
                let polls = self.loadedViewModels().map { server, viewModel in
                    Task { @MainActor [weak self] in
                        let transitions = await ConnectionPriority.background { await viewModel.refreshClaudeActivity() }
                        // Parado mientras respondía (paso a segundo plano): no se avisa.
                        guard let self, self.pollGeneration == generation else { return }
                        if viewModel.claudeActivity != .empty { AgentNotifier.shared.didSeeClaude(on: server) }
                        self.attention.absorb(serverID: server.id, transitions: transitions, snapshot: viewModel.claudeActivity)
                        let notices = ClaudeNoticeSuppression.notices(
                            transitions, serverID: server.id, focus: self.terminalFocus
                        )
                        AgentNotifier.shared.postClaude(notices, server: server)
                        // Memoria, límites, presupuestos, peticiones y el log de trabajo (que
                        // entrega las tareas y trae lo de la oficina) también fuera de la lista de
                        // proyectos. El modelo las espacia (`memoryReadInterval`): la lista no
                        // las repite.
                        let budgetBlocks = await viewModel.refreshServerReadings()
                        guard self.pollGeneration == generation else { return }
                        AgentNotifier.shared.postBudget(budgetBlocks, server: server, projects: viewModel.projects)
                    }
                }
                for poll in polls { await poll.value }
                WidgetPublisher.shared.publish(self.loadedViewModels())
                self.attention.updateBadge(self.attentionItems())
                do { try await Task.sleep(for: Self.activityPollInterval) } catch { return }
            }
        }
    }

    func stopActivityPolling() {
        pollGeneration += 1
        activityPoll?.cancel()
        activityPoll = nil
        attention.watch.stop()
    }

    // MARK: - Bandeja «Te necesita»

    /// Lo que espera al usuario ahora, en los servidores conectados.
    func attentionItems() -> [AttentionItem] {
        let attached = Set(agents.values.filter(\.session.isAttached).map(\.session.id))
        return attention.items(servers: loadedViewModels(), attachedAgents: attached)
    }

    /// Abre un elemento de la bandeja por el mismo camino que un aviso tocado.
    func openAttention(_ item: AttentionItem) {
        attention.resolve(item)
        follow(attention.route(for: item, servers: loadedViewModels()))
    }

    /// CI vigilados que terminaron (los lee la lista de proyectos).
    func noteCI(_ results: [CIResult], server: Server) {
        guard let viewModel = viewModels[server.id] else { return }
        attention.absorbCI(results, serverID: server.id, snapshot: viewModel.claudeActivity)
    }

    /// Agentes persistentes de los servidores conectados (solo con la app delante; el
    /// chat abierto de un agente no cuenta: ya se está mirando).
    private func startAgentWatch() {
        attention.watch.viewing = { [weak self] in
            guard let self else { return [:] }
            return Dictionary(grouping: self.agents.values.filter(\.session.isAttached), by: \.server)
                .mapValues { Set($0.map(\.session.id)) }
        }
        attention.watch.start { [weak self] in
            guard let self else { return [] }
            return self.loadedViewModels().compactMap { server, viewModel -> (Server.ID, any SSHServicing)? in
                guard case .loaded = viewModel.state else { return nil }
                return (server.id, viewModel.service)
            }
        }
    }

    // MARK: - Secretos

    private static let secretsMigratedKey = "keychain.sshSecrets.afterFirstUnlock"

    /// Una vez: pasa los secretos SSH ya guardados a la política que permite leerlos en
    /// segundo plano (ver `KeychainStore`). Si falla (dispositivo bloqueado), se
    /// reintenta la próxima vez que la app pase a primer plano.
    func migrateSecretAccessibilityIfNeeded(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: Self.secretsMigratedKey) else { return }
        if KeychainStore.applyCurrentAccessibility(toSSHSecretsOf: store.servers.map(\.id)) {
            defaults.set(true, forKey: Self.secretsMigratedKey)
        }
    }

    /// Olvida la huella del servidor y reconecta (tras una reinstalación legítima).
    func forgetHostKey(of server: Server) {
        TOFUHostKeyValidator.forgetExplicitly(host: server.host, port: server.port)
        disconnect(server.id)
    }

    // MARK: - Terminal en pantalla

    /// El terminal `owner` muestra esa sesión y ventana (se llama también al cambiar de
    /// ventana).
    func focusTerminal(_ focus: TerminalFocus, owner: UUID) {
        terminalFocus = focus
        terminalFocusOwner = owner
    }

    /// El terminal `owner` deja la pantalla (solo borra el foco si sigue siendo suyo).
    func unfocusTerminal(owner: UUID) {
        guard terminalFocusOwner == owner else { return }
        terminalFocus = nil
        terminalFocusOwner = nil
    }

    // MARK: - Indicador de Claude (hooks)

    /// Comprueba (una vez por ejecución) si el servidor tiene los hooks de Argos.
    func checkClaudeHooks(of server: Server) async {
        guard claudeHooks[server.id] == nil else { return }
        do {
            claudeHooks[server.id] = try await viewModel(for: server).service.claudeHooksInstalled()
        } catch {
            Log.ssh.notice("No se pudo comprobar el indicador de Claude: \(error.userMessage, privacy: .public)")
        }
    }

    /// Instala los hooks de Claude en el servidor. Devuelve el mensaje para el usuario.
    func installClaudeHooks(on server: Server) async -> String {
        let service = viewModel(for: server).service
        do {
            if try await service.claudeHooksInstalled() {
                claudeHooks[server.id] = true
                return String(localized: "El indicador ya estaba activo en \(server.name).")
            }
            try await service.installClaudeHooks()
            claudeHooks[server.id] = true
            return String(localized: "Indicador activado en \(server.name). Reinicia las sesiones de Claude Code que ya estuvieran abiertas para que empiecen a reportar su estado.")
        } catch {
            Log.ssh.error("Instalar hooks de Claude: \(error.userMessage, privacy: .public)")
            return String(localized: "No se pudo activar el indicador: \(error.userMessage)")
        }
    }

    // MARK: - Terminales

    func terminal(for server: Server, sessionName: String) -> TouchTerminalController {
        let handle = SessionHandle(serverID: server.id, sessionID: sessionName)
        keepAlive = keepAlive.showing(handle)
        terminalViewers[handle, default: 0] += 1
        if let existing = terminals[handle] { return existing }
        let size = UserDefaults.standard.object(forKey: TerminalAppearance.fontSizeKey) as? Double
        let controller = TouchTerminalController(
            service: viewModel(for: server).service,
            sessionName: sessionName,
            fontSize: size.map { CGFloat($0) } ?? TerminalAppearance.defaultFontSize
        )
        terminals[handle] = controller
        sweepKeepAlive()   // con el nuevo puede sobrar un aparcado
        return controller
    }

    /// Hay un terminal de Argos abierto (en pantalla o aparcado) para esa sesión.
    func hasTerminal(server: Server.ID, sessionName: String) -> Bool {
        terminals[SessionHandle(serverID: server, sessionID: sessionName)] != nil
    }

    /// El terminal sale de la pantalla (otra pestaña, girar, volver a la lista): sigue
    /// vivo unos minutos por si se vuelve a él.
    func parkTerminal(server: Server.ID, sessionName: String) {
        let handle = SessionHandle(serverID: server, sessionID: sessionName)
        let viewers = max(0, (terminalViewers[handle] ?? 0) - 1)
        terminalViewers[handle] = viewers == 0 ? nil : viewers
        guard viewers == 0 else { return }
        keepAlive = keepAlive.parking(handle, at: .now)
        sweepKeepAlive()
    }

    /// Cierra (detach) el terminal de una sesión; la sesión tmux sigue viva.
    func closeTerminal(server: Server.ID, sessionName: String) {
        let handle = SessionHandle(serverID: server, sessionID: sessionName)
        keepAlive = keepAlive.removing(handle)
        terminalViewers[handle] = nil
        terminals.removeValue(forKey: handle)?.stop()
    }

    /// Cierra los aparcados caducados o sobrantes y programa la próxima limpieza.
    private func sweepKeepAlive() {
        for handle in keepAlive.evictions(at: .now) {
            Log.terminal.info("Se cierra un terminal aparcado de \(handle.sessionID, privacy: .public)")
            closeTerminal(server: handle.serverID, sessionName: handle.sessionID)
        }
        keepAliveSweep?.cancel()
        guard let next = keepAlive.nextExpiry else { return }
        keepAliveSweep = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
            self?.sweepKeepAlive()
        }
    }

    /// Reabre los PTY de un servidor (o de todos) que murieron con la suspensión.
    func reconnectTerminals(of serverID: Server.ID? = nil) {
        for (handle, controller) in terminals where serverID == nil || handle.serverID == serverID {
            if controller.needsReconnect { controller.reconnect() }
        }
    }

    /// Al pasar a segundo plano: detach limpio antes de que iOS congele la app. Se pide
    /// tiempo extra al sistema para que el cierre del canal llegue al servidor; si no,
    /// queda un cliente tmux fantasma que condiciona el tamaño de ventana de los demás.
    /// Los aparcados se cierran del todo; los que están en pantalla se reabren al volver.
    func suspendTerminals() {
        let (pool, dropped) = keepAlive.droppingParked()
        keepAlive = pool
        keepAliveSweep?.cancel()
        let parked = dropped.compactMap { terminals.removeValue(forKey: $0) }
        guard !terminals.isEmpty || !parked.isEmpty, detachTask == .invalid else { return }
        detachTask = UIApplication.shared.beginBackgroundTask(withName: "argos.detach") { [weak self] in
            MainActor.assumeIsolated { self?.endDetachTask() }
        }
        let controllers = Array(terminals.values) + parked
        Task { @MainActor [weak self] in
            for controller in controllers { await controller.stopAndWait() }
            self?.endDetachTask()
        }
    }

    private func endDetachTask() {
        guard detachTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(detachTask)
        detachTask = .invalid
    }

    // MARK: - Segundo plano y vuelta

    /// La escena pasó a segundo plano (no basta con `.inactive`).
    func didEnterBackground() {
        lifecycle.enteredBackground()
        stopActivityPolling()
        suspendTerminals()
        suspendAgents()
    }

    /// La escena vuelve a estar activa. Solo si se viene de segundo plano: se comprueba
    /// cada conexión compartida (la de antes puede estar muerta sin saberlo), se refresca
    /// la lista SIN vaciarla y se reabren terminales y agentes.
    func didBecomeActive() {
        startActivityPolling()
        guard lifecycle.becameActive() else { return }
        for (id, viewModel) in viewModels {
            Task { @MainActor [weak self] in
                await Self.revalidate(viewModel)
                self?.reconnectTerminals(of: id)
                self?.resumeAgents(of: id)
            }
        }
        // Terminales de servidores sin view model (no debería haberlos) y agentes sueltos.
        let known = Set(viewModels.keys)
        for handle in terminals.keys where !known.contains(handle.serverID) {
            reconnectTerminals(of: handle.serverID)
        }
    }

    /// Sondea la conexión con plazo y refresca. Con la lista cargada usa `refresh()`
    /// (no pasa por «Conectando…»); si no estaba cargada, carga desde cero.
    private static func revalidate(_ viewModel: SessionsViewModel) async {
        guard case .loaded = viewModel.state else {
            if !viewModel.state.isBusy, case .failed = viewModel.state { await viewModel.load() }
            return
        }
        // Sondeo con plazo corto; si no responde se descarta SOLO la compartida (sin cerrar
        // túneles ni terminales, que revisa su propio vigilante) y el refresco reconecta.
        if await !viewModel.service.checkConnectionNow() {
            Log.ssh.notice("Al volver de segundo plano la conexión no respondía: se reconecta")
        }
        await viewModel.refresh()
    }

    // MARK: - Agentes persistentes

    /// Sesión cliente del agente (reutilizada mientras dure la app).
    func agentSession(for info: PersistentAgentInfo, server: Server) -> PersistentAgentSession {
        if let existing = agents[info.id]?.session { return existing }
        let session = PersistentAgentSession(service: viewModel(for: server).service, info: info)
        agents[info.id] = (server.id, session)
        return session
    }

    func register(_ session: PersistentAgentSession, server: Server) {
        agents[session.id] = (server.id, session)
    }

    /// Sesiones de agente abiertas en esta ejecución (para los avisos).
    func agentSessions() -> [(Server.ID, PersistentAgentSession)] {
        agents.values.map { ($0.server, $0.session) }
    }

    /// Segundo plano: deja de leer los logs (los agentes siguen en el servidor).
    private func suspendAgents() {
        let attached = agents.values.filter(\.session.isAttached)
        suspendedAgents += attached.map { ($0.server, $0.session) }
        attached.forEach { $0.session.detach() }
    }

    /// Reengancha los agentes de un servidor (tras comprobar su conexión).
    private func resumeAgents(of serverID: Server.ID) {
        let resumed = suspendedAgents.filter { $0.server == serverID }
        suspendedAgents.removeAll { $0.server == serverID }
        resumed.forEach { $0.session.attach() }
    }

    private func disconnect(_ serverID: Server.ID) {
        for (id, entry) in agents where entry.server == serverID {
            entry.session.detach()
            agents.removeValue(forKey: id)
        }
        suspendedAgents.removeAll { $0.server == serverID }
        for handle in terminals.keys where handle.serverID == serverID {
            closeTerminal(server: serverID, sessionName: handle.sessionID)
        }
        if let viewModel = viewModels.removeValue(forKey: serverID) {
            Task { await viewModel.service.disconnect() }
        }
    }
}
