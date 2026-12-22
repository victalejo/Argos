//
//  WorkTaskLaunchModel.swift
//  ArgosCore
//
//  «Lanzar con agente» (Mac e iPhone/iPad): encola en el servidor del proyecto el encargo que
//  hace la tarea, con la conexión del propio dispositivo (es el usuario quien lanza: no hace
//  falta firma), y lo registra en el log de trabajo. El proyecto se vuelve a leer del
//  servidor justo antes, para lanzar en su carpeta de ahora.
//
//  «A una hora»: el nodo la lanzará aunque la app esté cerrada. Por la misma conexión se deja
//  en el nodo la plantilla del proyecto y la clave pública de este dispositivo, y en el log
//  una orden firmada con el texto del encargo (`WorkLaunchOrder`).
//
//  «En cada repetición» (solo recurrentes): igual, pero lo firmado es una política
//  (`WorkTaskTrust`) y antes se confirma con Face ID, Touch ID o el código del dispositivo.
//
//  «Lanzar solo lo de este chat» (desde una propuesta de WhatsApp, con `WorkInbox.task(from:)`
//  como tarea): igual, con una política `WorkSourceTrust` para el chat y el proyecto.
//
//  «Responder al agente» (`answer`): la respuesta del dueño a la última ejecución va al MISMO
//  agente, que sigue en su worktree y su rama (`WorkRunContinuation`); si ya no está, se pide
//  lanzar uno nuevo, que la lee como comentario junto al resumen anterior.
//

import Foundation
import LocalAuthentication
import Observation

/// Lo que hace falta para lanzar una tarea: su servidor (por el nodo del proyecto) y su conexión.
struct WorkTaskLaunchTarget: Identifiable {
    let task: WorkTask
    let serverID: UUID
    let node: String
    let service: any SSHServicing
    /// Para la plantilla y la clave (por defecto, la misma conexión).
    let transport: (any WorkTransport)?
    var id: ULID { task.id }

    init(task: WorkTask, serverID: UUID, node: String, service: any SSHServicing, transport: (any WorkTransport)? = nil) {
        self.task = task
        self.serverID = serverID
        self.node = node
        self.service = service
        self.transport = transport ?? service as? any WorkTransport
    }
}

@MainActor
@Observable
final class WorkTaskLaunchModel {

    let target: WorkTaskLaunchTarget
    var options = WorkTaskLaunch.Options()
    /// Motores que permite el proyecto de la tarea (`projects.json`); todos hasta leerlos.
    private(set) var projectEngines = ProjectEngines.all
    private(set) var launching = false
    private(set) var error: String?
    @ObservationIgnored private let store: WorkLogStore
    @ObservationIgnored private let signer: @MainActor () throws -> any WorkSigner
    @ObservationIgnored private let confirmOwner: @MainActor (String) async -> Bool

    init(target: WorkTaskLaunchTarget, store: WorkLogStore,
         signer: @escaping @MainActor () throws -> any WorkSigner = { try WorkDeviceKey.signer() },
         confirmOwner: @escaping @MainActor (String) async -> Bool = { await WorkOwnerCheck.confirm(reason: $0) }) {
        self.target = target
        self.store = store
        self.signer = signer
        self.confirmOwner = confirmOwner
    }

    var task: WorkTask { target.task }

    /// «Automático» (si el proyecto permite más de un motor) y cada motor permitido.
    var engineOptions: [EngineChoice] { EngineChoice.options(allowed: projectEngines.allowed) }
    /// La elección que vale: la del usuario si el proyecto la permite; si no, la primera opción.
    var currentEngineChoice: EngineChoice { options.engineChoice.effective(allowed: projectEngines.allowed) }

    /// Lee los motores que permite el proyecto, para ofrecerlos (al lanzar se vuelven a leer).
    func loadEngines() async {
        guard let projectID = task.project?.id else { return }
        do {
            let report = try await ConnectionPriority.background { try await self.target.service.loadProjectsReport() }
            projectEngines = report.engines[projectID] ?? .all
        } catch is CancellationError {
            return
        } catch {
            Log.store.error("No se pudieron leer los motores del proyecto: \(error.userMessage, privacy: .public)")
        }
    }

    /// El proyecto de la tarea tal como está ahora en el servidor, y sus motores.
    private func freshProject(_ projectID: UUID) async throws -> Project? {
        let report = try await target.service.loadProjectsReport()
        projectEngines = report.engines[projectID] ?? .all
        return report.projects.first(where: { $0.id == projectID })
    }

    /// Se puede confiar en ella para que se lance sola: se repite y tiene proyecto.
    var canTrust: Bool { task.recurrence != nil && task.project != nil }

    /// Se puede confiar en su chat: viene de una fuente con id de chat y tiene proyecto.
    var canTrustChat: Bool {
        guard let source = task.source else { return false }
        return task.project != nil && WorkSourceTrust.kinds.contains(source.kind) && source.chatID != nil
    }

    /// Confirma con el dueño, deja plantilla y clave en el nodo y anota la política firmada del
    /// chat (y quita la que lo cubría hasta ahora). `true` si quedó anotada.
    func trustChat(now: Date = Date()) async -> Bool {
        guard !launching else { return false }
        launching = true
        error = nil
        defer { launching = false }
        do {
            guard canTrustChat, let projectID = task.project?.id, let chat = task.source?.chat ?? task.source?.chatID else {
                throw WorkSourceTrustError.noChat
            }
            guard let project = try await freshProject(projectID) else {
                error = String(localized: "Ese proyecto ya no está en \(target.node).")
                return false
            }
            let reason = String(localized: "Aceptar y lanzar solo lo que llegue de «\(chat)» en \(project.name)")
            guard await confirmOwner(reason) else { throw WorkTaskTrustError.unconfirmed }
            var options = options
            options.permissionMode = AgentPermissionPreferences.effectiveMode(serverID: target.serverID, workingDirectory: project.path)
            let (variant, signer, _) = try await prepareNode(project: project, options: options)
            let policy = try WorkSourceTrust.make(source: task.source, project: projectID, node: target.node, variant: variant,
                                                  push: options.push, device: store.actor.id, keyID: signer.keyID, now: now)
            var events: [WorkEvent] = []
            if let previous = store.sourceTrust(for: task.source, project: projectID) {
                events.append(WorkTrustSigning.removal(previous, by: store.actor, now: now))
            }
            events.append(try WorkTrustSigning.event(policy, signer: signer, by: store.actor, now: now))
            store.record(events)
            await installRunReporter()
            return true
        } catch {
            self.error = error.userMessage
            Log.store.error("No se pudo confiar en el chat: \(error.userMessage, privacy: .public)")
            return false
        }
    }

    /// Encola el encargo y lo anota. `true` si quedó en la cola del servidor.
    func launch() async -> Bool {
        guard !launching else { return false }
        launching = true
        error = nil
        defer { launching = false }
        guard let projectID = task.project?.id else {
            error = String(localized: "La tarea no tiene proyecto: elige uno antes de lanzarla.")
            return false
        }
        do {
            guard let project = try await freshProject(projectID) else {
                error = String(localized: "Ese proyecto ya no está en \(target.node).")
                return false
            }
            var options = options
            options.permissionMode = AgentPermissionPreferences.effectiveMode(serverID: target.serverID, workingDirectory: project.path)
            if options.everyRepetition {
                try await trust(project: project, options: options)
                return true
            }
            if let date = options.startAt {
                try await schedule(project: project, options: options, at: date)
                return true
            }
            let run = ULID()
            let request = try WorkTaskLaunch.request(for: task, project: project, run: run, options: options,
                                                     allowed: projectEngines.allowed)
            try await target.service.enqueueTask(request, projectPath: project.path)
            store.launched(task, run: run, node: target.node, request: request)
            await installRunReporter()
            return true
        } catch {
            self.error = error.userMessage
            Log.store.error("No se pudo lanzar la tarea: \(error.userMessage, privacy: .public)")
            return false
        }
    }

    /// Cómo acabó «Responder al agente».
    enum AnswerOutcome: Equatable, Sendable {
        /// El mismo agente sigue con la respuesta (otra ejecución de la tarea).
        case continued
        /// Su agente ya no está: hay que lanzar uno nuevo (la respuesta ya es un comentario).
        case relaunch
        /// No se pudo (`error` dice por qué).
        case failed
    }

    /// Lleva la respuesta del dueño al agente de la última ejecución, que sigue con su
    /// conversación en su worktree y su rama. La respuesta queda además como comentario de la
    /// tarea. Al pulsar «Responder» el dueño confirma que el agente siga con sus permisos.
    func answer(_ text: String) async -> AnswerOutcome {
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !launching, !answer.isEmpty else { return .failed }
        launching = true
        error = nil
        defer { launching = false }
        guard let projectID = task.project?.id else {
            error = String(localized: "La tarea no tiene proyecto: elige uno antes de lanzarla.")
            return .failed
        }
        let task = store.task(self.task.id) ?? self.task
        // Si no se puede seguir, la respuesta queda como comentario: el agente nuevo la lee.
        func relaunch() -> AnswerOutcome {
            store.comment(answer, on: task)
            return .relaunch
        }
        guard let previous = WorkRunContinuation.target(task) else { return relaunch() }
        do {
            let projects = try await target.service.loadProjects()
            guard let project = projects.first(where: { $0.id == projectID }) else {
                error = String(localized: "Ese proyecto ya no está en \(target.node).")
                return .failed
            }
            let encargo = WorkRunContinuation.encargo(of: previous, in: try await target.service.listTasks())
            switch WorkRunContinuation.blocker(encargo) {
            case .busy?:
                error = String(localized: "Su encargo anterior sigue en la cola del servidor. Espera a que termine y responde otra vez.")
                return .failed
            case .gone?:
                return relaunch()
            case nil:
                break
            }
            guard let encargo, let check = WorkRunContinuation.checkCommand(encargo),
                  try await target.service.runAgentScript(check).contains(WorkRunContinuation.okReply) else { return relaunch() }
            let mode = AgentPermissionPreferences.effectiveMode(serverID: target.serverID, workingDirectory: project.path)
            let run = ULID()
            guard let request = try WorkRunContinuation.request(for: task, previous: encargo, run: run, answer: answer,
                                                                permissionMode: mode) else { return relaunch() }
            try await target.service.enqueueTask(request, projectPath: project.path)
            store.comment(answer, on: task)
            store.launched(store.task(task.id) ?? task, run: run, node: target.node, request: request)
            await installRunReporter()
            return .continued
        } catch {
            self.error = error.userMessage
            Log.store.error("No se pudo responder al agente: \(error.userMessage, privacy: .public)")
            return .failed
        }
    }

    /// Deja plantilla y clave en el nodo y anota la orden firmada. El nodo la lanzará a esa hora.
    private func schedule(project: Project, options: WorkTaskLaunch.Options, at date: Date, now: Date = Date()) async throws {
        guard date > now.addingTimeInterval(30) else { throw WorkTaskLaunchError.pastTime }
        guard date <= now.addingTimeInterval(WorkLaunchOrder.maxAhead) else { throw WorkTaskLaunchError.tooFar }
        let (variant, signer, engine) = try await prepareNode(project: project, options: options)
        let order = try WorkTaskLaunch.order(for: task, project: project, node: target.node, run: ULID(), variant: variant,
                                             at: date, options: options, device: store.actor.id, keyID: signer.keyID)
        store.record(try WorkLaunchSigning.events(order: order, signer: signer, by: store.actor, engine: engine))
    }

    /// Confirma con el dueño, deja plantilla y clave en el nodo y anota la política firmada (y
    /// quita la que cubría la tarea hasta ahora). El nodo lanzará cada repetición a su hora.
    private func trust(project: Project, options: WorkTaskLaunch.Options, now: Date = Date()) async throws {
        guard task.recurrence != nil else { throw WorkTaskTrustError.notRecurring }
        let reason = String(localized: "Confiar en «\(task.title)» para que se lance sola en cada repetición")
        guard await confirmOwner(reason) else { throw WorkTaskTrustError.unconfirmed }
        let (variant, signer, _) = try await prepareNode(project: project, options: options)
        let policy = try WorkTaskTrust.make(task: task, project: project.id, node: target.node, variant: variant,
                                            push: options.push, device: store.actor.id, keyID: signer.keyID, now: now)
        var events: [WorkEvent] = []
        if let previous = store.trust(covering: task) { events.append(WorkTrustSigning.removal(previous, by: store.actor, now: now)) }
        events.append(try WorkTrustSigning.event(policy, signer: signer, by: store.actor, now: now))
        store.record(events)
    }

    /// Plantilla del proyecto y clave de este dispositivo en el nodo (y `argos-work` al día).
    /// La plantilla lleva los motores elegidos que tiene el nodo; devuelve también el primero.
    private func prepareNode(project: Project, options: WorkTaskLaunch.Options) async throws
        -> (String, any WorkSigner, AgentEngine) {
        guard let transport = target.transport else { throw WorkTaskLaunchError.noTransport(target.node) }
        try await target.service.ensureTaskDispatcher()
        let located = try await target.service.locateEngines(options.engineChoice.candidates(allowed: projectEngines.allowed))
        let files = try WorkLaunchTemplate.make(project: project,
                                                engines: located.map { WorkLaunchTemplate.Engine(engine: $0.engine, path: $0.path) },
                                                permissionMode: options.permissionMode, modelChoice: options.modelChoice)
        let signer = try signer()
        let script = WorkLaunchTemplate.installScript(files: files, projectID: project.id, signer: signer,
                                                      device: store.actor.id, deviceName: WorkDeviceKey.displayName)
        let line = try await transport.runWorkCommand("\(WorkScript.installCommand) && sh -s", input: Data(script.utf8))
        guard line == "ARGOS_WORK_LAUNCH_READY \(files.variant)" else { throw WorkTaskLaunchError.template(target.node) }
        return (files.variant, signer, files.engine)
    }

    /// El servidor del proyecto cuenta en el log cómo acabó el encargo (`argos-work runs`):
    /// se instala o actualiza ahí aunque los eventos se entreguen por otro servidor. Si falla,
    /// el encargo sigue en marcha y se instalará con la próxima entrega a ese servidor.
    private func installRunReporter() async {
        guard let transport = target.service as? any WorkTransport else { return }
        do {
            _ = try await transport.runWorkCommand(WorkScript.installCommand)
        } catch {
            Log.store.error("No se pudo instalar argos-work en el servidor del proyecto: \(error.userMessage, privacy: .public)")
        }
    }
}

enum WorkTaskLaunchError: LocalizedError, Equatable {
    case pastTime
    case tooFar
    case noTransport(String)
    case template(String)

    var errorDescription: String? {
        switch self {
        case .pastTime:
            return String(localized: "Elige una hora a partir de dentro de un minuto.")
        case .tooFar:
            return String(localized: "Solo se puede programar hasta dentro de 14 días.")
        case .noTransport(let node):
            return String(localized: "No se puede programar en \(node) desde este dispositivo.")
        case .template(let node):
            return String(localized: "No se pudo preparar \(node) para lanzarla a esa hora.")
        }
    }
}

/// Confirmación del dueño antes de firmar una política: Face ID, Touch ID o el código (o la
/// contraseña) del dispositivo. Sin ningún método configurado no hay con qué confirmar: no se firma.
enum WorkOwnerCheck {
    @MainActor
    static func confirm(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            Log.store.notice("Tareas: el dispositivo no tiene con qué confirmar al usuario; no se firma la política.")
            return false
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            Log.store.notice("Tareas: confirmación cancelada o fallida: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
