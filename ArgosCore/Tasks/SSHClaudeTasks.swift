//
//  SSHClaudeTasks.swift
//  ArgosCore
//
//  Cola de encargos en el servidor: instalar el despachador, encolar (el prompt viaja por
//  SFTP, nunca en la línea de comandos), listar, cancelar y reintentar.
//

import Foundation

extension SSHService {

    /// Pone el despachador al día (si cambió) y los hooks del indicador en su versión
    /// actual, que son los que avisan al despachador.
    func ensureTaskDispatcher() async throws {
        let installed = try await readHomeFile(ClaudeTaskScript.scriptRelativePath)
        if installed != ClaudeTaskScript.script {
            try await writeHomeFilePrivately(Data(ClaudeTaskScript.script.utf8), to: ClaudeTaskScript.scriptRelativePath)
        }
        try await upgradeClaudeHooksIfOutdated()
    }

    func enqueueTask(_ request: ClaudeTaskRequest, projectPath: String) async throws {
        try await ensureTaskDispatcher()
        let id = request.taskID
        let key = ClaudeUsageProjects.key(forPath: projectPath)
        let incoming = ClaudeTaskScript.incomingRelativePath
        var request = request
        if case .agent(let agentID, let worktree, let branch) = request.target {
            // En automático, un juego de scripts por motor instalado: el primero (Claude si
            // está) como `launch.sh`/`send.sh`, que es lo que lanza un despachador anterior, y
            // los demás como `<motor>.launch.sh`/`<motor>.send.sh`.
            let located = try await locateEngines(request.isAutomatic ? request.engines : [request.engine])
            request.engine = located[0].engine
            request.engines = located.count > 1 ? located.map(\.engine) : []
            // El revisor automático usa el mismo `claude` (el despachador lo busca si falta).
            if request.push, let claude = located.first(where: { $0.engine == .claude }) {
                request.extraMeta["claude"] = claude.path
            }
            for (index, item) in located.enumerated() {
                var single = request
                single.engine = item.engine
                let scripts = try ClaudeTaskAgentScripts.make(
                    request: single, agentID: agentID, worktree: worktree, branch: branch,
                    projectPath: projectPath, enginePath: item.path
                )
                let prefix = index == 0 ? "\(incoming)/\(id)" : "\(incoming)/\(id).\(item.engine.rawValue)"
                try await writeHomeFilePrivately(Data(scripts.launch.utf8), to: "\(prefix).launch.sh")
                try await writeHomeFilePrivately(Data(scripts.send.utf8), to: "\(prefix).send.sh")
            }
        }
        try await writeHomeFilePrivately(Data(request.prompt.utf8), to: "\(incoming)/\(id).prompt")
        try await writeHomeFilePrivately(Data(request.metaText(directory: projectPath).utf8), to: "\(incoming)/\(id).meta")
        _ = try await runChecked(
            RemoteTimeout.wrap(ClaudeTaskScript.dispatchCommand(["enqueue", key, id])),
            failureMessage: String(localized: "No se pudo añadir el encargo a la cola.")
        )
    }

    func listTasks() async throws -> [ClaudeTask] {
        let output = try await runChecked(
            RemoteTimeout.wrap(ClaudeTaskScript.listCommand),
            failureMessage: String(localized: "No se pudo leer la cola de encargos.")
        )
        return ClaudeTask.parse(listOutput: output)
    }

    func cancelTask(_ task: ClaudeTask) async throws {
        try await taskAction("cancel", task)
    }

    func retryTask(_ task: ClaudeTask) async throws {
        try await ensureTaskDispatcher()
        try await taskAction("retry", task)
    }

    func pushTaskAnyway(_ task: ClaudeTask) async throws {
        try await ensureTaskDispatcher()
        try await taskAction("push-anyway", task)
    }

    private func taskAction(_ action: String, _ task: ClaudeTask) async throws {
        _ = try await runChecked(
            RemoteTimeout.wrap(ClaudeTaskScript.dispatchCommand([action, task.projectKey, task.folder])),
            failureMessage: String(localized: "No se pudo cambiar el encargo.")
        )
    }
}

extension SSHServicing {

    /// Los binarios de esos motores, en el mismo orden, sin los que no están instalados. Sin
    /// ninguno, el error del primero.
    func locateEngines(_ engines: [AgentEngine]) async throws -> [(engine: AgentEngine, path: String)] {
        var located: [(engine: AgentEngine, path: String)] = []
        var firstError: PersistentAgentError?
        for engine in engines {
            let path = try await locate(engine)
            if let path { located.append((engine, path)) } else { firstError = firstError ?? engine.missingError }
        }
        guard !located.isEmpty else { throw firstError ?? PersistentAgentError.claudeMissing }
        return located
    }

    /// El binario de ese motor en el servidor, o `nil` si no está.
    func locate(_ engine: AgentEngine) async throws -> String? {
        guard let cli = engine.cli else { return try await locateClaude() }
        return try await locateCLI(cli)
    }
}
