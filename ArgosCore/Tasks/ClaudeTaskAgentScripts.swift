//
//  ClaudeTaskAgentScripts.swift
//  ArgosCore
//
//  Scripts de un encargo en agente persistente (lógica pura). La app los prepara al
//  encolar con las mismas piezas que el panel de agentes (`PersistentAgentScript`,
//  `ClaudeAgentCommand`, `GitWorktreeCommands`) y el despachador del servidor solo los
//  ejecuta cuando le toca, aunque la app esté cerrada:
//   - `launch.sh`: crea el worktree con su rama y arranca en él el agente headless de su
//     motor (claude, o el script del motor: `CodexAgentScript`, `OpenCodeAgentScript`,
//     `MuseAgentScript`). Se puede ejecutar otra vez (un reintento, la vuelta tras el límite de
//     uso, una respuesta del dueño al mismo agente): el worktree que ya existe no se vuelve a
//     crear y un Claude que ya tiene conversación se reanuda (`--resume`) en vez de empezar
//     otra con el mismo id; los demás motores siguen su sesión solos.
//   - `send.sh`: entrega el encargo por la FIFO del agente (en base64, sin shell).
//

import Foundation

enum ClaudeTaskAgentError: LocalizedError, Equatable {
    case promptTooLong

    var errorDescription: String? {
        switch self {
        case .promptTooLong:
            return String(localized: "El encargo es demasiado largo para un agente (más de 12 KB). Acórtalo o envíalo a la terminal.")
        }
    }
}

enum ClaudeTaskAgentScripts {

    struct Scripts: Equatable {
        let launch: String
        let send: String
    }

    /// Por debajo del tope de una línea en la FIFO, con margen para el JSON.
    static let maxPromptBytes = 12 * 1024

    /// `enginePath`: el binario del motor del encargo (`claude`, `codex`, `opencode` o `muse`).
    static func make(
        request: ClaudeTaskRequest,
        agentID: String,
        worktree: String,
        branch: String,
        projectPath: String,
        enginePath: String,
        now: Date = Date()
    ) throws -> Scripts {
        guard request.prompt.utf8.count <= maxPromptBytes else { throw ClaudeTaskAgentError.promptTooLong }
        // Un arreglo o una respuesta trabajan en el worktree (y la rama) de otro encargo: debe
        // existir. El de un encargo nuevo se crea, salvo que ya esté: un reintento vuelve a
        // ejecutar este mismo script (la ruta lleva el id del encargo, así que es el suyo).
        let exists = "[ -d \(ShellQuoting.singleQuoted(worktree)) ]"
        let worktreeCommand = request.reuseWorktree
            ? exists
            : "{ \(exists) || \(GitWorktreeCommands.add(GitWorktreeRequest(repository: projectPath, branch: branch, createsBranch: true, base: "HEAD", path: worktree))); }"
        let claude = request.engine == .claude
        let meta = PersistentAgentMeta(
            workingDirectory: worktree, title: request.title, createdAt: now,
            permissionMode: request.permissionMode.rawValue,
            // El modelo y el esfuerzo de la lista son de Claude: los demás motores usan los suyos.
            model: claude ? request.modelChoice.model?.rawValue : nil,
            effort: claude ? request.modelChoice.effort?.rawValue : nil,
            engine: request.engine.storedValue
        )
        let launcher: String
        if let other = try EngineAgentRunner.launch(engine: request.engine, id: agentID, meta: meta, path: enginePath) {
            launcher = other
        } else {
            func claudeLauncher(resume: Bool) throws -> String {
                let invocation = ClaudeAgentCommand.persistent(
                    claudePath: enginePath, sessionID: agentID, resume: resume, permissionMode: request.permissionMode,
                    modelChoice: request.modelChoice
                )
                return try PersistentAgentScript.launch(id: agentID, meta: meta, claudeInvocation: invocation)
            }
            // Con algo en su log, la sesión ya existe: lanzarla otra vez con el mismo
            // `--session-id` fallaría. El log nunca se queda vacío al recortarse.
            launcher = "if [ -s \(PersistentAgentScript.directory(agentID))/out.ndjson ]; then\n"
                + (try claudeLauncher(resume: true)) + "\nelse\n" + (try claudeLauncher(resume: false)) + "\nfi"
        }
        // El worktree, sin tocar stdin: el lanzador lee de ahí la línea del token (vacía).
        let launch = "\(worktreeCommand) </dev/null >/dev/null 2>&1 || exit 1\n" + launcher + "\n"
        let line = AgentProtocol.encodeUserMessage(text: request.prompt, engine: request.engine)
        let send = PersistentAgentScript.send(id: agentID, line: line) + "\n"
        return Scripts(launch: launch, send: send)
    }
}
