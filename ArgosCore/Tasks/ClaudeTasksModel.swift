//
//  ClaudeTasksModel.swift
//  ArgosCore
//
//  Pantalla «Encargos» de un proyecto (Mac e iPhone/iPad): la cola de ese proyecto, añadir
//  un encargo y cancelar o reintentar. La cola avanza sola en el servidor (despachador +
//  hooks); aquí solo se lee cada pocos segundos mientras la pantalla está abierta.
//

import Foundation
import Observation

@MainActor
@Observable
final class ClaudeTasksModel {

    private(set) var tasks: [ClaudeTask] = []
    private(set) var isLoading = true
    private(set) var isWorking = false
    private(set) var errorMessage: String?
    /// Los hooks del indicador no están puestos: sin ellos la cola no avanza sola.
    private(set) var needsHooks = false
    /// Deshacer lo que hizo un agente en curso (vista previa, confirmación y resultado).
    private(set) var undo: CheckpointsModel?

    // Borrador del encargo nuevo.
    var draft = ""
    var window: Int
    var cleanContext = false
    var commit = false
    /// En un agente aparte, en su propio worktree y rama (no en la terminal).
    var inAgent = false
    /// Modelo y esfuerzo del encargo (por defecto, los de Claude Code).
    var modelChoice = ClaudeTaskModelChoice.default
    /// Con qué CLI trabaja el agente aparte (la terminal es siempre la de Claude): uno concreto
    /// o «Automático» (vale `currentEngineChoice`, que respeta los motores del proyecto).
    var engineChoice = EngineChoice.automatic
    /// Motores que permite el proyecto (`projects.json`); todos hasta leerlos.
    private(set) var projectEngines = ProjectEngines.all
    private(set) var savingEngines = false
    private(set) var enginesError: String?

    /// Ventanas del proyecto con Claude (índice → estado), para elegir dónde.
    let claudeWindows: [Int: ClaudeActivity]
    /// Apartado «Presupuesto» del proyecto.
    @ObservationIgnored let budget: ClaudeBudgetModel
    /// Apartado «Memoria del proyecto».
    @ObservationIgnored let memory: ProjectMemoryModel
    /// Biblioteca de encargos del proyecto (los suyos y los comunes), para elegir uno.
    let savedPrompts: [SavedPrompt]

    @ObservationIgnored private let service: any SSHServicing
    @ObservationIgnored let project: Project
    @ObservationIgnored private let serverID: Server.ID
    @ObservationIgnored private let refreshInterval: Duration

    /// Cada cuánto se relee la cola con la pantalla abierta.
    static let refreshInterval: Duration = .seconds(5)
    /// Terminados que se enseñan.
    static let visibleFinished = 10

    init(
        service: any SSHServicing,
        serverID: Server.ID,
        project: Project,
        claudeWindows: [Int: ClaudeActivity],
        savedPrompts: [SavedPrompt] = [],
        refreshInterval: Duration = ClaudeTasksModel.refreshInterval
    ) {
        self.savedPrompts = savedPrompts
        self.service = service
        self.serverID = serverID
        self.project = project
        self.claudeWindows = claudeWindows
        self.refreshInterval = refreshInterval
        self.window = Self.suggestedWindow(claudeWindows)
        self.budget = ClaudeBudgetModel(service: service, projectKey: ClaudeUsageProjects.key(forPath: project.path))
        self.memory = ProjectMemoryModel(service: service, project: project)
    }

    /// La ventana libre (Claude terminó) con número más bajo; si no, la primera con Claude.
    static func suggestedWindow(_ windows: [Int: ClaudeActivity]) -> Int {
        windows.filter { $0.value == .done }.keys.min() ?? windows.keys.min() ?? 0
    }

    private var key: String { ClaudeUsageProjects.key(forPath: project.path) }

    var openTasks: [ClaudeTask] { tasks.filter { $0.state?.isOpen ?? false } }
    var finishedTasks: [ClaudeTask] {
        Array(tasks.filter { !($0.state?.isOpen ?? false) }.reversed().prefix(Self.visibleFinished))
    }
    var canAdd: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isWorking }

    var engineOptions: [EngineChoice] { EngineChoice.options(allowed: projectEngines.allowed) }
    /// La elección que vale: la del usuario si el proyecto la permite; si no, la primera opción.
    var currentEngineChoice: EngineChoice { engineChoice.effective(allowed: projectEngines.allowed) }

    /// Lee la cola y la relee mientras la tarea viva (se cancela al cerrar la pantalla).
    func watch() async {
        do {
            needsHooks = try await !ConnectionPriority.background { try await self.service.claudeHooksInstalled() }
        } catch {
            Log.ssh.notice("Encargos: no se pudo comprobar el indicador: \(error.userMessage, privacy: .public)")
        }
        await loadEngines()
        while !Task.isCancelled {
            await reload()
            try? await Task.sleep(for: refreshInterval)
        }
    }

    func reload() async {
        do {
            let all = try await ConnectionPriority.background { try await self.service.listTasks() }
            tasks = all.filter { $0.projectKey == key }
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            Log.ssh.error("Encargos: \(error.userMessage, privacy: .public)")
            errorMessage = error.userMessage
        }
        isLoading = false
    }

    func add() async {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        var request = ClaudeTaskRequest(
            prompt: prompt, session: project.sessionName, window: window, cleanContext: cleanContext, commit: commit
        )
        request.modelChoice = modelChoice
        if inAgent {
            request.target = ClaudeTaskRequest.agentTarget(projectPath: project.path, taskID: request.taskID)
            request.permissionMode = AgentPermissionPreferences.effectiveMode(serverID: serverID, workingDirectory: project.path)
            let candidates = currentEngineChoice.candidates(allowed: projectEngines.allowed)
            request.engine = candidates.first ?? .claude
            request.engines = candidates.count > 1 ? candidates : []
            // El modelo de la lista es de Claude, y solo si se eligió a mano.
            if request.engine != .claude || request.isAutomatic { request.modelChoice = .default }
        }
        await perform {
            try await self.service.enqueueTask(request, projectPath: self.project.path)
            self.draft = ""
        }
    }

    // MARK: - Motores del proyecto

    func loadEngines() async {
        do {
            let report = try await ConnectionPriority.background { try await self.service.loadProjectsReport() }
            projectEngines = report.engines[project.id] ?? .all
            enginesError = nil
        } catch is CancellationError {
            return
        } catch {
            Log.ssh.error("Encargos: no se pudieron leer los motores del proyecto: \(error.userMessage, privacy: .public)")
        }
    }

    /// Permite o quita un motor en el proyecto (para todos los dispositivos). Nunca el último.
    func setEngine(_ engine: AgentEngine, allowed: Bool) async {
        guard !savingEngines, projectEngines.allows(engine) != allowed else { return }
        savingEngines = true
        defer { savingEngines = false }
        let id = project.id
        do {
            let report = try await service.updateProjectsDocument { document in
                try document.updatingEngines(projectID: id) { try $0.setting(engine, allowed: allowed) }
            }
            projectEngines = report.engines[id] ?? .all
            enginesError = nil
        } catch {
            Log.ssh.error("Encargos: no se pudieron guardar los motores: \(error.userMessage, privacy: .public)")
            enginesError = error.userMessage
        }
    }

    /// Pone en el borrador un prompt de la biblioteca con sus variables ya rellenas.
    func usePrompt(_ prompt: SavedPrompt) async {
        draft = await PromptExpansion.expand(prompt.text, service: service, projectPath: project.path)
        modelChoice = modelChoice.applying(ClaudeTaskModelChoice(savedPrompt: prompt))
    }

    func cancel(_ task: ClaudeTask) async {
        await perform { try await self.service.cancelTask(task) }
    }

    func retry(_ task: ClaudeTask) async {
        await perform { try await self.service.retryTask(task) }
    }

    /// «Subir igualmente» lo que bloqueó el revisor.
    func pushAnyway(_ task: ClaudeTask) async {
        await perform { try await ClaudeTaskReviewActions.pushAnyway(task, service: self.service) }
    }

    /// «Pedir a Claude que lo arregle»: encargo nuevo en la misma rama, que se vuelve a revisar.
    func requestFix(_ task: ClaudeTask) async {
        await perform {
            try await ClaudeTaskReviewActions.requestFix(
                task, projectPath: self.project.path, serverID: self.serverID, service: self.service
            )
        }
    }

    /// «Deshacer lo que hizo este agente»: vuelve la carpeta del encargo a cómo estaba cuando
    /// arrancó (su marca en los puntos de restauración). La confirmación la lleva `undo`.
    func undoAgent(_ task: ClaudeTask) async {
        let directory = task.directory ?? project.path
        let checkpoints = CheckpointsModel(
            path: directory, service: service,
            activity: { [weak self] in
                // Mientras un encargo corra en esa carpeta no se restaura.
                self?.tasks.contains { $0.state == .running && ($0.directory ?? self?.project.path) == directory } == true
                    ? .working : nil
            }
        )
        undo = checkpoints
        await checkpoints.prepareUndo(taskID: task.folder, title: task.title)
    }

    func dismissUndo() { undo = nil }

    /// Se puede ofrecer «Deshacer»: el encargo ya arrancó y no corre ahora.
    func canUndo(_ task: ClaudeTask) -> Bool {
        task.started != nil && (task.state == .done || task.state == .failed || task.state == .paused)
    }

    /// Activa el indicador de Claude (sus hooks son los que hacen avanzar la cola).
    func installHooks() async {
        await perform {
            try await self.service.installClaudeHooks()
            self.needsHooks = false
        }
    }

    private func perform(_ action: @escaping () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        var failure: String?
        do {
            try await action()
        } catch {
            Log.ssh.error("Encargos: \(error.userMessage, privacy: .public)")
            failure = error.userMessage
        }
        await reload()
        // Después de releer (que limpia el error de lectura), para que el fallo se vea.
        if let failure { errorMessage = failure }
    }
}
