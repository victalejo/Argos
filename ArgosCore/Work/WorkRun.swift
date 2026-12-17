//
//  WorkRun.swift
//  ArgosCore
//
//  Una ejecución de una tarea con un agente (Argos 3.0, fase 3): un encargo de la 2.x en el
//  servidor del proyecto, en su worktree y rama propios. La tarea es QUÉ hay que hacer; cada
//  ejecución es UNA vez que un agente lo intentó. La pide un dispositivo (`run.requested`,
//  al encolar el encargo) y la cuenta el nodo del proyecto (`run.started`, `run.finished`
//  con el resumen y el veredicto del agente). Lógica pura.
//

import Foundation

struct WorkRun: Identifiable, Hashable, Sendable {

    enum Phase: Int, Comparable, Sendable {
        case requested, running, finished

        static func < (lhs: Phase, rhs: Phase) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Cómo acabó el encargo (los estados finales del despachador).
    enum Outcome: String, Sendable {
        case done, failed, paused, cancelled
    }

    /// Lo que dijo el agente de su trabajo en la sección `## Estado`.
    enum Verdict: String, Sendable {
        case complete, doubts
    }

    let id: ULID
    /// Servidor del proyecto (el nodo que lo ejecuta y lo cuenta).
    var node: String
    /// Id del encargo en `~/.config/argos/tasks/` (nombra también su worktree y su rama).
    var encargo: String
    var branch: String?
    /// Se pidió subir a main tras el revisor automático.
    var push: Bool
    var engine: String
    var requestedAt: Date
    var requestedBy: WorkEvent.Actor?
    var phase: Phase
    var startedAt: Date?
    var finishedAt: Date?
    var outcome: Outcome?
    /// Por qué se pausó o falló (una línea del despachador: `review`, `budget`…).
    var reason: String?
    /// Sección `## Resumen` del agente (o el final de su último mensaje).
    var summary: String?
    var verdict: Verdict?
    /// El revisor aprobó y se subió a main.
    var pushed = false
    /// `false` si el agente terminó sin cambios que subir.
    var changes = true
}

enum WorkRunFold {

    static let summaryLimit = 6_000
    static let encargoPattern = "^[0-9a-z]{6,32}$"

    /// Aplica un evento `run.*` de la tarea a sus ejecuciones. El nodo escribe `run.started`
    /// y `run.finished` con su reloj, en orden, así que se aplican por `(ts, id)`; un reintento
    /// del mismo encargo (pausado → en marcha) vuelve a abrirlo. `run.requested` viene de un
    /// dispositivo con otro reloj: rellena los datos de la petición pero nunca hace retroceder
    /// una ejecución que el nodo ya contó.
    static func apply(_ event: WorkEvent, to runs: inout [ULID: WorkRun]) {
        guard let text = event.data["run"]?.stringValue, let id = ULID(text) else { return }
        let data = event.data
        var run = runs[id] ?? placeholder(id: id, event: event)
        if let node = data["node"]?.stringValue, WorkFold.isLine(node, limit: 64) { run.node = node }
        if let encargo = data["encargo"]?.stringValue, encargo.range(of: encargoPattern, options: .regularExpression) != nil {
            run.encargo = encargo
        }
        if let branch = data["branch"]?.stringValue, WorkFold.isLine(branch, limit: 200) { run.branch = branch }
        switch event.kind {
        case .runRequested:
            run.requestedAt = event.ts
            run.requestedBy = event.by
            if case .bool(let push)? = data["push"] { run.push = push }
            if let engine = data["engine"]?.stringValue, WorkFold.isLine(engine, limit: 32) { run.engine = engine }
        case .runStarted:
            run.phase = .running
            run.startedAt = event.ts
            run.finishedAt = nil
            run.outcome = nil
            run.reason = nil
            run.verdict = nil
            run.summary = nil
            run.pushed = false
        case .runFinished:
            guard let state = data["state"]?.stringValue, let outcome = WorkRun.Outcome(rawValue: state) else { return }
            run.phase = .finished
            run.finishedAt = event.ts
            run.outcome = outcome
            run.reason = data["reason"]?.stringValue.flatMap { WorkFold.isLine($0, limit: WorkFold.reasonLimit) ? $0 : nil }
            run.summary = data["summary"]?.stringValue.flatMap { WorkFold.isText($0, limit: summaryLimit) ? $0 : nil }
            run.verdict = data["verdict"]?.stringValue.flatMap(WorkRun.Verdict.init(rawValue:))
            if case .bool(let pushed)? = data["pushed"] { run.pushed = pushed } else { run.pushed = false }
            if case .bool(let changes)? = data["changes"] { run.changes = changes } else { run.changes = true }
        default:
            return
        }
        // Se guarda aunque aún falten datos: el nodo no escribe `node` y su evento puede
        // ordenarse antes que la petición del dispositivo. Solo se muestra con encargo.
        runs[id] = run
    }

    private static func placeholder(id: ULID, event: WorkEvent) -> WorkRun {
        WorkRun(id: id, node: "", encargo: "", branch: nil, push: false, engine: "claude", requestedAt: event.ts,
                requestedBy: nil, phase: .requested)
    }

    /// Las que tienen encargo, de la más antigua a la más reciente.
    static func ordered(_ runs: [ULID: WorkRun]) -> [WorkRun] {
        runs.values.filter { !$0.encargo.isEmpty }.sorted { lhs, rhs in
            lhs.requestedAt != rhs.requestedAt ? lhs.requestedAt < rhs.requestedAt : lhs.id < rhs.id
        }
    }
}
