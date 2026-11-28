//
//  SessionsViewModel+Asks.swift
//  ArgosCore
//
//  Preguntas de Claude (`argos ask`) de un servidor: las trae el sondeo (sección `asks`, en
//  el Mac con `WorkspacePoller` y en iPhone/iPad con el sondeo de Claude de `ServerHub`),
//  se instalan el comando y la skill una vez por conexión, y se responden.
//

import Foundation

/// Error al responder (lo demás lo cuenta `ClaudeAskAnswerOutcome`).
struct ClaudeAskAnswerError: LocalizedError {
    let detail: String
    var errorDescription: String? {
        String(localized: "No se pudo enviar la respuesta: \(detail)")
    }
}

extension SessionsViewModel {

    /// Aplica las preguntas de un sondeo y devuelve las que no se habían avisado. Conserva
    /// la instancia anterior de cada una (su hora de vencimiento no baila entre vueltas).
    @discardableResult
    func absorbAsks(_ fresh: [ClaudeAsk]) -> [ClaudeAsk] {
        let previous = Dictionary(pendingAsks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let visible = fresh.filter { !handledAskIDs.contains($0.id) }.map { previous[$0.id] ?? $0 }
        // Lo que ya no está pendiente en el servidor tampoco hace falta recordarlo.
        let live = Set(fresh.map(\.id))
        handledAskIDs.formIntersection(live)
        let new = visible.filter { !notifiedAskIDs.contains($0.id) }
        notifiedAskIDs.formUnion(new.map(\.id))
        notifiedAskIDs.formIntersection(live)
        if visible != pendingAsks { pendingAsks = visible }
        return new
    }

    func ask(withID id: String) -> ClaudeAsk? {
        pendingAsks.first { $0.id == id }
    }

    /// Lo que deja una vuelta del sondeo de iPhone/iPad.
    struct ClaudeRound: Sendable {
        var transitions: [ClaudeTransition] = []
        var newAsks: [ClaudeAsk] = []
        var newNotes: [ClaudeNote] = []
    }

    /// Sondeo de iPhone/iPad (que no usa `WorkspacePoller`): estado de Claude, preguntas y
    /// avisos en UN solo comando.
    func refreshClaudeActivityAndAsks() async -> ClaudeRound {
        guard case .loaded = state else { return ClaudeRound() }
        let output: WorkspacePollOutput
        do {
            output = try await ConnectionPriority.background { try await service.workspacePoll([.claude, .asks, .notices]) }
        } catch {
            noteBackgroundFailure(error, during: "leer el estado de Claude")
            return ClaudeRound()
        }
        guard !Task.isCancelled else { return ClaudeRound() }
        var round = ClaudeRound()
        round.newAsks = output.asks.map { absorbAsks($0) } ?? []
        if let answered = output.answeredAsks { absorbAnswered(answered) }
        round.newNotes = output.notes.map { absorbNotes($0) } ?? []
        if let claude = output.claude { round.transitions = await absorbClaudeActivity(claude) }
        return round
    }

    /// Responde la pregunta `id` con `text` (una opción o texto libre). Pase lo que pase (entregada,
    /// ya respondida, vencida, borrada), deja de mostrarse aquí.
    func answerAsk(id: String, text: String, device: String = PortForwardDevice.name) async throws -> ClaudeAskAnswerOutcome {
        guard let command = ClaudeAskCommands.answerCommand(
            id: id, text: text, deviceID: PortForwardDevice.id, deviceName: device
        ) else {
            throw ClaudeAskAnswerError(detail: String(localized: "la respuesta está vacía."))
        }
        await service.resetConnectionHealth()   // acción del usuario: reintenta ya
        // Se apunta ANTES de escribir: si la respuesta llega pero la confirmación no, no se
        // tomará por falsa.
        ClaudeAskSentLedger.record(id)
        let output = try await service.runAgentScript(command)
        guard let outcome = ClaudeAskAnswerOutcome.parse(output) else {
            throw ClaudeAskAnswerError(detail: String(localized: "el servidor no confirmó la respuesta."))
        }
        forgetAsk(id)
        Log.ssh.notice("Pregunta de Claude respondida: \(outcome.rawValue, privacy: .public)")
        return outcome
    }

    /// Respuestas de las últimas 24 h: guarda las que no salieron de Argos.
    func absorbAnswered(_ records: [ClaudeAskAnswerRecord]) {
        let sent = ClaudeAskSentLedger.ids()
        let suspicious = records.filter {
            !dismissedSuspiciousIDs.contains($0.id) && $0.isSuspicious(thisDevice: PortForwardDevice.id, sentByThisDevice: sent)
        }
        if suspicious != suspiciousAnswers { suspiciousAnswers = suspicious }
    }

    func dismissSuspicious(_ id: String) {
        dismissedSuspiciousIDs.insert(id)
        suspiciousAnswers.removeAll { $0.id == id }
    }

    /// Deja de mostrarla (respondida o descartada aquí).
    func forgetAsk(_ id: String) {
        handledAskIDs.insert(id)
        pendingAsks.removeAll { $0.id == id }
    }

    /// Instala (una vez por conexión, si falta o es de otra versión) `argos` y su skill.
    /// Fallar no es grave: se reintenta en la próxima conexión.
    func installAskTool() async {
        do {
            _ = try await ConnectionPriority.background { try await service.runAgentScript(ClaudeAskCLI.installCommand) }
        } catch {
            Log.ssh.error("Instalar argos ask: \(error.userMessage, privacy: .public)")
        }
    }
}
