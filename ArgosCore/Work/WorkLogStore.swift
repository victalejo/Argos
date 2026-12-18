//
//  WorkLogStore.swift
//  ArgosCore
//
//  Las tareas de Argos 3.0 en el dispositivo: la unión de los eventos leídos de TODOS los
//  servidores (convergen a través del central), plegada en tareas. Lo que se escribe aquí
//  queda en una bandeja local hasta que un servidor lo confirma, así que no se pierde nada
//  sin conexión. Guarda una copia en el dispositivo para abrir con datos al instante.
//

import Foundation

@MainActor
@Observable
final class WorkLogStore {

    /// Tareas plegadas (más recientes primero).
    private(set) var tasks: [WorkTask] = []
    /// Propuestas plegadas (abiertas y cerradas, más recientes primero).
    private(set) var proposals: [WorkProposal] = []
    /// La Bandeja: propuestas abiertas con sus seguimientos.
    private(set) var inbox: [WorkInboxItem] = []
    /// Lo que la oficina dio por resuelto en la última semana (se puede devolver a la Bandeja).
    private(set) var resolved: [WorkProposal] = []
    /// Respuestas por enviar (o que Comunicación está redactando), la más reciente primero.
    private(set) var replies: [WorkReplyItem] = []
    /// Resúmenes del día de la oficina, del más reciente al más antiguo.
    private(set) var summaries: [WorkSummary] = []
    /// Políticas firmadas (`trust.task`), también las quitadas.
    private(set) var policies: [WorkTaskTrust] = []
    /// Políticas firmadas de chats (`trust.source`), también las quitadas.
    private(set) var sourcePolicies: [WorkSourceTrust] = []
    /// Políticas firmadas de respuestas (`trust.reply`), también las quitadas.
    private(set) var replyPolicies: [WorkReplyTrust] = []
    /// Políticas firmadas de avisos (`trust.notify`), también las quitadas.
    private(set) var notifyPolicies: [WorkNotifyTrust] = []
    /// Estado del log en cada servidor según el último sondeo (`nil` = sin `argos-work`).
    private(set) var statuses: [UUID: WorkLogStatus] = [:]
    /// Eventos escritos en este dispositivo que ningún servidor ha confirmado aún.
    private(set) var unsentCount = 0
    /// Último fallo al leer o escribir (para la interfaz), con el servidor que falló.
    private(set) var lastError: String?

    @ObservationIgnored private var events: [ULID: WorkEvent] = [:]
    /// Hasta dónde se leyó el log de cada servidor (seq y época de ese log).
    @ObservationIgnored private var cursors: [UUID: Cursor] = [:]
    @ObservationIgnored private var unsent: [ULID] = []
    @ObservationIgnored private var busy: Set<UUID> = []
    @ObservationIgnored private var clients: [UUID: WorkLogClient] = [:]
    @ObservationIgnored private let fileURL: URL?
    let actor: WorkEvent.Actor

    /// `fileURL` `nil`: sin copia en disco (tests).
    init(actor: WorkEvent.Actor, fileURL: URL? = WorkLogStore.defaultFileURL) {
        self.actor = actor
        self.fileURL = fileURL
        load()
    }

    // MARK: - Lectura

    func task(_ id: ULID) -> WorkTask? { tasks.first { $0.id == id } }

    /// Lo último que hizo la oficina (ver `OfficeActivity`). Lee `tasks` y `proposals`, que cambian
    /// con cada evento nuevo: así la vista se entera.
    func officeActivity(since: Date, limit: Int = 8) -> [OfficeActivityItem] {
        OfficeActivity.recent(Array(events.values), tasks: tasks, proposals: proposals, since: since, limit: limit)
    }

    func proposal(_ id: ULID) -> WorkProposal? { proposals.first { $0.id == id } }

    /// El elemento de la Bandeja de una propuesta abierta (`nil` si ya se aceptó o descartó,
    /// o si va dentro de otra).
    func inboxItem(_ id: ULID) -> WorkInboxItem? { inbox.first { $0.id == id } }

    /// Un servidor tiene el central configurado: lo escrito llega a los demás.
    var hasHub: Bool { statuses.values.contains { $0.hubConfigured } }

    /// Servidor donde vive la oficina (el central, si se instaló): ahí se editan sus fuentes.
    var officeServerID: UUID? {
        statuses.filter { $0.value.hasOffice }.map(\.key).min { $0.uuidString < $1.uuidString }
    }

    // MARK: - Sondeo

    /// Lo que trae el sondeo de un servidor. Lee los eventos nuevos y entrega lo pendiente.
    func absorb(status: WorkLogStatus?, serverID: UUID, client: WorkLogClient?) async {
        if statuses[serverID] != status { statuses[serverID] = status }
        if let client { clients[serverID] = client }
        guard let client, !busy.contains(serverID) else { return }
        busy.insert(serverID)
        defer { busy.remove(serverID) }
        if shouldDeliver(to: serverID) { await deliver(through: client) }
        guard let status else { return }
        await catchUp(serverID: serverID, to: status, client: client)
    }

    /// El servidor ya no está (borrado o editado): se olvida su cursor y su cliente.
    func forget(serverID: UUID) {
        statuses[serverID] = nil
        clients[serverID] = nil
        cursors[serverID] = nil
        save()
    }

    private func catchUp(serverID: UUID, to status: WorkLogStatus, client: WorkLogClient) async {
        var cursor = cursors[serverID] ?? Cursor(seq: 0, epoch: status.epoch)
        // Otro log (rehecho) o uno que retrocede: se relee entero; lo repetido no cambia nada.
        if cursor.epoch != status.epoch || cursor.seq > status.seq { cursor = Cursor(seq: 0, epoch: status.epoch) }
        guard cursor.seq < status.seq else { return }
        do {
            for _ in 0..<50 {
                let page = try await client.page(after: cursor.seq)
                if page.reset {
                    guard cursor.seq != 0 else { break }
                    cursor.seq = 0
                    continue
                }
                if page.epoch != cursor.epoch {
                    // El log cambió entre el estado y la lectura: se relee entero con la época nueva.
                    let restart = cursor.seq != 0
                    cursor = Cursor(seq: 0, epoch: page.epoch)
                    if restart { continue }
                }
                merge(page.events)
                if page.rejected > 0 {
                    Log.store.notice("Log de trabajo: \(page.rejected, privacy: .public) eventos no válidos ignorados")
                }
                guard page.cursor > cursor.seq else { break }
                cursor.seq = page.cursor
                if cursor.seq >= status.seq { break }
            }
            cursors[serverID] = cursor
            save()
            // El servidor vuelve a responder: un fallo anterior ya no vale. Con cambios por
            // entregar se deja, porque solo una entrega que salga bien dice que llegaron.
            if unsent.isEmpty { lastError = nil }
        } catch {
            Log.store.error("Log de trabajo: no se pudo leer: \(error.userMessage, privacy: .public)")
            lastError = error.userMessage
        }
    }

    // MARK: - Escritura

    /// Crea una tarea. Devuelve su id, o `nil` si el borrador no vale.
    @discardableResult
    func create(_ draft: WorkTaskDraft) -> ULID? {
        guard let event = WorkTaskActions.create(draft, by: actor) else { return nil }
        record([event])
        return event.task
    }

    func setState(_ state: WorkTask.State, of task: WorkTask, reason: String? = nil) {
        record(WorkTaskActions.setState(state, of: task, reason: reason, by: actor))
    }

    func edit(_ task: WorkTask, to draft: WorkTaskDraft) {
        guard let event = WorkTaskActions.edit(task, to: draft, by: actor) else { return }
        record([event])
    }

    func comment(_ text: String, on task: WorkTask) {
        guard let event = WorkTaskActions.comment(text, on: task, by: actor) else { return }
        record([event])
    }

    /// Acepta una propuesta de la Bandeja (tal cual o con `draft` editado).
    func accept(_ item: WorkInboxItem, draft: WorkTaskDraft? = nil) {
        record(WorkInbox.accept(item, draft: draft, by: actor))
    }

    func reject(_ item: WorkInboxItem, reason: String? = nil) {
        record(WorkInbox.reject(item, reason: reason, by: actor))
    }

    /// Devuelve a la Bandeja una propuesta que la oficina dio por resuelta.
    func reopen(_ proposal: WorkProposal) {
        record(WorkInbox.reopen(proposal, in: proposals, by: actor))
    }

    /// Anota que la tarea se lanzó con un agente (el encargo ya está en la cola del servidor).
    func launched(_ task: WorkTask, run: ULID, node: String, request: ClaudeTaskRequest) {
        record(WorkTaskLaunch.events(task: task, run: run, node: node, request: request, by: actor))
    }

    /// Anula una ejecución programada que el nodo aún no lanzó.
    func cancelScheduled(_ run: WorkRun, of task: WorkTask) {
        record([WorkLaunchSigning.cancel(run: run.id, of: task, by: actor)])
    }

    /// La política que hace que esta tarea (o la serie de la que sale) se lance sola.
    func trust(covering task: WorkTask) -> WorkTaskTrust? {
        WorkTrustFold.covering(task, tasks: tasks, policies: policies)
    }

    /// Deja de lanzarla sola (no hace falta firma).
    func removeTrust(_ policy: WorkTaskTrust) {
        record([WorkTrustSigning.removal(policy, by: actor)])
    }

    /// La política que hace que lo de ese chat en ese proyecto se acepte y se lance solo.
    func sourceTrust(for source: WorkTask.Source?, project: UUID?) -> WorkSourceTrust? {
        WorkTrustFold.covering(source, project: project, policies: sourcePolicies)
    }

    /// Lo de ese chat vuelve a la Bandeja (no hace falta firma).
    func removeSourceTrust(_ policy: WorkSourceTrust) {
        record([WorkTrustSigning.removal(policy, by: actor)])
    }

    /// La política con la que la oficina responde sola (o acusa recibo) en ese chat y proyecto.
    /// A dónde manda la oficina los avisos (la política vigente).
    var notifyTrust: WorkNotifyTrust? { WorkTrustFold.activeNotify(notifyPolicies) }

    func replyTrust(for source: WorkTask.Source?, project: UUID?) -> WorkReplyTrust? {
        WorkTrustFold.covering(source, project: project, policies: replyPolicies)
    }

    /// Las respuestas de ese chat vuelven a esperar al usuario (no hace falta firma).
    func removeReplyTrust(_ policy: WorkReplyTrust) {
        record([WorkTrustSigning.removal(policy, by: actor)])
    }

    /// Pide a Comunicación (otra) respuesta para quien pidió la tarea.
    func requestReply(for task: WorkTask, hint: String? = nil) {
        record([WorkReplies.request(for: task, hint: hint, by: actor)])
    }

    /// No responder a quien pidió la tarea.
    func dismissReply(for task: WorkTask) {
        record([WorkReplies.dismiss(task, by: actor)])
    }

    /// Guarda en local, repliega y entrega en cuanto haya un servidor.
    func record(_ fresh: [WorkEvent]) {
        guard !fresh.isEmpty else { return }
        for event in fresh { events[event.id] = event }
        unsent.append(contentsOf: fresh.map(\.id))
        unsentCount = unsent.count
        refold()
        save()
        guard let (serverID, client) = deliveryTarget(), !busy.contains(serverID) else { return }
        Task { [weak self] in
            guard let self, !self.busy.contains(serverID) else { return }
            busy.insert(serverID)
            defer { busy.remove(serverID) }
            await deliver(through: client)
        }
    }

    /// Entrega a un servidor con central (llega a todos); sin central en ninguno, al primero.
    private func shouldDeliver(to serverID: UUID) -> Bool {
        guard !unsent.isEmpty else { return false }
        if statuses[serverID]?.hubConfigured == true { return true }
        return !hasHub
    }

    private func deliveryTarget() -> (UUID, WorkLogClient)? {
        let ordered = clients.sorted { lhs, rhs in
            (statuses[lhs.key]?.hubConfigured == true ? 0 : 1, lhs.key.uuidString)
                < (statuses[rhs.key]?.hubConfigured == true ? 0 : 1, rhs.key.uuidString)
        }
        return ordered.first { shouldDeliver(to: $0.key) }.map { ($0.key, $0.value) }
    }

    private func deliver(through client: WorkLogClient) async {
        let batch = unsent.compactMap { events[$0] }
        guard !batch.isEmpty else { return }
        do {
            try await client.append(batch)
            let sent = Set(batch.map(\.id))
            unsent.removeAll { sent.contains($0) }
            unsentCount = unsent.count
            lastError = nil
            save()
            try? await client.sync()
        } catch {
            Log.store.error("Log de trabajo: no se pudo entregar: \(error.userMessage, privacy: .public)")
            lastError = error.userMessage
        }
    }

    // MARK: - Plegado

    private func merge(_ fresh: [WorkEvent]) {
        var changed = false
        for event in fresh where events[event.id] == nil {
            events[event.id] = event
            changed = true
        }
        if changed { refold() }
    }

    private func refold() {
        let all = Array(events.values)
        let folded = WorkFold.tasks(from: all)
        if folded != tasks { tasks = folded }
        let foldedProposals = WorkProposalFold.proposals(from: all)
        if foldedProposals != proposals { proposals = foldedProposals }
        let items = WorkInbox.items(proposals: foldedProposals, tasks: folded)
        if items != inbox { inbox = items }
        let recentlyResolved = WorkInbox.resolved(proposals: foldedProposals)
        if recentlyResolved != resolved { resolved = recentlyResolved }
        let pendingReplies = WorkReplies.items(tasks: folded)
        if pendingReplies != replies { replies = pendingReplies }
        let foldedSummaries = WorkSummaryFold.summaries(from: all)
        if foldedSummaries != summaries { summaries = foldedSummaries }
        let foldedPolicies = WorkTrustFold.policies(from: all)
        if foldedPolicies != policies { policies = foldedPolicies }
        let foldedSources = WorkTrustFold.sourcePolicies(from: all)
        if foldedSources != sourcePolicies { sourcePolicies = foldedSources }
        let foldedReplies = WorkTrustFold.replyPolicies(from: all)
        if foldedReplies != replyPolicies { replyPolicies = foldedReplies }
        let foldedNotify = WorkTrustFold.notifyPolicies(from: all)
        if foldedNotify != notifyPolicies { notifyPolicies = foldedNotify }
    }

    // MARK: - Copia en el dispositivo

    private struct Cursor: Codable, Equatable {
        var seq: Int
        var epoch: String
    }

    private struct Snapshot: Codable {
        var version = 1
        var events: [String]
        var cursors: [String: Cursor]
        var unsent: [String]
    }

    nonisolated static var defaultFileURL: URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else { return nil }
        return base.appendingPathComponent("Argos", isDirectory: true).appendingPathComponent("work-log.json")
    }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data), snapshot.version == 1 else {
            Log.store.error("Log de trabajo: copia local ilegible; se relee de los servidores")
            return
        }
        for line in snapshot.events {
            if case .success(let event) = WorkEvent.decode(Data(line.utf8)) { events[event.id] = event }
        }
        cursors = snapshot.cursors.reduce(into: [:]) { result, entry in
            if let id = UUID(uuidString: entry.key) { result[id] = entry.value }
        }
        unsent = snapshot.unsent.compactMap(ULID.init).filter { events[$0] != nil }
        unsentCount = unsent.count
        refold()
    }

    private func save() {
        guard let fileURL else { return }
        let snapshot = Snapshot(
            events: events.values.sorted(by: WorkEvent.precedes).compactMap { try? $0.encodedLine() },
            cursors: Dictionary(uniqueKeysWithValues: cursors.map { ($0.key.uuidString, $0.value) }),
            unsent: unsent.map(\.string)
        )
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Log.store.error("Log de trabajo: no se pudo guardar la copia local: \(error.userMessage, privacy: .public)")
        }
    }
}
