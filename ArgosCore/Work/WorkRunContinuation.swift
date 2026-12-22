//
//  WorkRunContinuation.swift
//  ArgosCore
//
//  «Responder al agente» (lógica pura): cuando una ejecución termina con dudas, una pregunta o
//  algo pendiente, el dueño contesta y el MISMO agente sigue, con su conversación, su worktree y
//  su rama. Es un encargo nuevo (otra ejecución de la tarea, con su `work_run`) que apunta al
//  agente del anterior: el despachador le escribe si sigue vivo o lo reanuda (`--resume`, ver
//  `ClaudeTaskAgentScripts`), hace commit, comprobación, revisor y push como siempre, y
//  `argos-work` cuenta la ejecución nueva con el resumen y el veredicto del último mensaje del
//  agente. Si ese agente ya no está, se lanza uno nuevo con el contexto (`WorkTaskLaunch.prompt`
//  lleva el resumen anterior y la respuesta queda como comentario). El prompt va a Claude: no se
//  traduce.
//

import Foundation

enum WorkRunContinuation {

    /// Por qué no se puede seguir con el agente de la ejecución anterior.
    enum Blocker: Equatable, Sendable {
        /// El encargo ya no está en el servidor, no es de un agente o le falta su carpeta o su
        /// rama: hay que lanzar uno nuevo.
        case gone
        /// El encargo sigue en la cola o en marcha (o se reanudará solo tras el límite de uso).
        case busy
    }

    /// La ejecución a la que se responde: la última, si terminó, la hizo un encargo y la tarea
    /// tiene proyecto y nada más en marcha.
    static func target(_ task: WorkTask) -> WorkRun? {
        guard task.project != nil, let last = task.runs.last, last.phase == .finished, !last.encargo.isEmpty else { return nil }
        guard !task.runs.contains(where: { $0.phase != .finished }) else { return nil }
        return last
    }

    /// El encargo de esa ejecución en la cola del servidor (su carpeta es `<seq>-<id>`).
    static func encargo(of run: WorkRun, in tasks: [ClaudeTask]) -> ClaudeTask? {
        tasks.first { $0.folder.hasSuffix("-\(run.encargo)") }
    }

    /// `nil` si se puede seguir con su agente.
    static func blocker(_ encargo: ClaudeTask?) -> Blocker? {
        guard let encargo, encargo.isAgent, encargo.agentID != nil, encargo.engine != nil,
              encargo.directory?.isEmpty == false, encargo.branch?.isEmpty == false else { return .gone }
        switch encargo.state {
        case .done?, .failed?, .cancelled?:
            return nil
        case .paused?:
            // Lo que bloqueó el revisor se puede seguir (se revisa todo otra vez); una pausa por
            // el límite de uso o el presupuesto se reanuda sola.
            return encargo.isBlockedByReview ? nil : .busy
        case .pending?, .running?, nil:
            return .busy
        }
    }

    /// Comprueba en el servidor que siguen el worktree y la conversación del agente. Imprime
    /// `ARGOS_CONTINUE_OK` o `ARGOS_CONTINUE_GONE`.
    static func checkCommand(_ encargo: ClaudeTask) -> String? {
        guard let agent = encargo.agentID, let directory = encargo.directory else { return nil }
        return "if [ -d \(ShellQuoting.singleQuoted(directory)) ] && [ -s \(PersistentAgentScript.directory(agent))/out.ndjson ]; "
            + "then echo \(okReply); else echo \(goneReply); fi"
    }

    static let okReply = "ARGOS_CONTINUE_OK"
    static let goneReply = "ARGOS_CONTINUE_GONE"

    /// Prompt de la respuesta: lo que contesta el dueño y las mismas instrucciones finales (de
    /// ahí salen el resumen y el veredicto de la ejecución nueva).
    static func prompt(answer: String) -> String {
        """
        Respuesta del dueño a tu último mensaje. Sigue con la misma tarea, en este mismo worktree y esta misma rama, con todo lo que ya sabes:

        \(answer.trimmingCharacters(in: .whitespacesAndNewlines))

        \(WorkTaskLaunch.instructions)

        """
    }

    /// El encargo que sigue con el agente de `previous`: su worktree, su rama, su motor y su
    /// modelo, y el push como se pidió la primera vez. Si el revisor había bloqueado el anterior,
    /// se revisa todo otra vez (`fixes`) y el bloqueado sale de la bandeja. `nil` si ese agente
    /// ya no se puede seguir.
    static func request(for task: WorkTask, previous: ClaudeTask, run: ULID, answer: String,
                        permissionMode: ClaudeAgentCommand.PermissionMode) throws -> ClaudeTaskRequest? {
        guard blocker(previous) == nil, let agent = previous.agentID, let directory = previous.directory,
              let branch = previous.branch, let engine = previous.engine else { return nil }
        var request = ClaudeTaskRequest(prompt: prompt(answer: answer), session: previous.session ?? "", window: 0)
        request.target = .agent(id: agent, worktree: directory, branch: branch)
        request.reuseWorktree = true
        request.engine = engine
        request.customTitle = WorkTaskLaunch.agentTitle(task)
        request.permissionMode = permissionMode
        request.modelChoice = previous.modelChoice
        request.commit = true
        request.push = previous.push
        request.source = "work"
        request.reference = task.id.string
        request.extraMeta = ["work_task": task.id.string, "work_run": run.string]
        if previous.isBlockedByReview { request.extraMeta["fixes"] = previous.folder }
        if let check = previous.checkCommand { request.extraMeta["check"] = check }
        guard request.prompt.utf8.count <= ClaudeTaskAgentScripts.maxPromptBytes else { throw ClaudeTaskAgentError.promptTooLong }
        return request
    }
}
