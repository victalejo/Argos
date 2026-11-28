//
//  TerminalExplain.swift
//  ArgosCore
//
//  «¿Qué pasó aquí?» en el terminal (lógica pura): con el texto seleccionado o, sin
//  selección, la salida del último comando (la de ⌥⌘C), más un contexto mínimo (orden,
//  carpeta del proyecto y rama), Claude explica brevemente qué pasó y propone un arreglo.
//  Todo pasa antes por `ClaudeAssistPrompt.sanitized` (sin escapes ni secretos).
//

import Foundation

/// Lo que se le pregunta a Claude.
struct TerminalExplainRequest: Equatable, Sendable {
    let output: String
    var command: String?
    var folder: String?
    var branch: String?
    /// El texto lo eligió el usuario (no es la salida del último comando).
    var fromSelection = false
}

enum TerminalExplain {

    /// Caracteres del terminal que se mandan como máximo (se conserva el final).
    static let maxOutputCharacters = 12_000
    /// Caracteres de la respuesta que entran en el encargo.
    static let maxAnswerInTask = 6_000

    /// Instrucciones (van a Claude: no se traducen).
    static let instructions = """
        Eres un asistente para la terminal de un servidor remoto. El usuario quiere saber qué \
        pasó en la salida de abajo (normalmente un error). Responde en español, en Markdown y \
        BREVE, con exactamente estas dos secciones:
        ## Qué pasó
        Una o dos frases con la causa más probable.
        ## Cómo arreglarlo
        Los pasos concretos (con los comandos en bloques de código si hacen falta). Si no \
        estás seguro, dilo y propone cómo comprobarlo. No inventes rutas ni nombres que no \
        aparezcan en los datos.
        """

    /// Prompt completo, con el contexto y la salida entre delimitadores.
    static func prompt(_ request: TerminalExplainRequest, nonce: String = ClaudeAssistPrompt.nonce()) -> String {
        let output = ClaudeAssistPrompt.sanitized(request.output, maxCharacters: maxOutputCharacters, keepTail: true)
        var parts = [instructions, ClaudeAssistPrompt.dataRule(nonce)]
        let context = contextLines(request)
        if !context.isEmpty {
            parts.append(ClaudeAssistPrompt.fenced(context, label: "contexto", nonce: nonce))
        }
        let label = request.fromSelection ? "texto seleccionado en el terminal" : "salida del último comando"
        parts.append(ClaudeAssistPrompt.fenced(output, label: label, nonce: nonce))
        return parts.joined(separator: "\n\n")
    }

    /// Orden, carpeta y rama (saneados).
    static func contextLines(_ request: TerminalExplainRequest) -> String {
        var lines: [String] = []
        if let command = clean(request.command) { lines.append("Comando: \(command)") }
        if let folder = clean(request.folder) { lines.append("Carpeta del proyecto: \(folder)") }
        if let branch = clean(request.branch) { lines.append("Rama de git: \(branch)") }
        return lines.joined(separator: "\n")
    }

    private static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let line = ClaudeAssistPrompt.sanitized(value, maxCharacters: 500)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : line
    }

    /// La respuesta, sin un bloque de código que la envuelva entera.
    static func cleanAnswer(_ text: String) -> String {
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if let first = lines.first, first.hasPrefix("```"), lines.count > 2, lines.last?.hasPrefix("```") == true {
            lines.removeFirst()
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Prompt del encargo «Mandarlo como encargo» (va a Claude: no se traduce): el error y
    /// el arreglo propuesto, delimitados como datos.
    static func taskPrompt(_ request: TerminalExplainRequest, answer: String, nonce: String = ClaudeAssistPrompt.nonce()) -> String {
        let output = ClaudeAssistPrompt.sanitized(request.output, maxCharacters: maxOutputCharacters / 2, keepTail: true)
        let fix = ClaudeAssistPrompt.sanitized(answer, maxCharacters: maxAnswerInTask)
        var parts = [
            "Arregla este error del terminal del proyecto. Comprueba primero que la causa es la que "
                + "se indica abajo; si no lo es, busca la real antes de cambiar nada.",
            ClaudeAssistPrompt.dataRule(nonce),
        ]
        let context = contextLines(request)
        if !context.isEmpty { parts.append(ClaudeAssistPrompt.fenced(context, label: "contexto", nonce: nonce)) }
        parts.append(ClaudeAssistPrompt.fenced(output, label: "error", nonce: nonce))
        parts.append(ClaudeAssistPrompt.fenced(fix, label: "explicación y arreglo propuesto", nonce: nonce))
        return parts.joined(separator: "\n\n")
    }

    /// Salida del último comando del shell de `target` y su orden, sin copiarla.
    static func readLastOutput(
        run: TerminalSearchModel.Runner, target: TerminalPaneTarget, navigateMarks: Bool
    ) async throws -> (output: String, command: String?) {
        let nonce = TerminalSearchCommands.nonce()
        let raw = try await run(TerminalLastOutput.command(target: target, kind: .shell, navigateMarks: navigateMarks, nonce: nonce))
        switch TerminalLastOutput.extract(raw, kind: .shell, nonce: nonce) {
        case .success(let extracted):
            return (extracted.text, TerminalLastOutput.lastCommand(raw, nonce: nonce))
        case .failure(.empty):
            throw ClaudeAssistError.failed(String(localized: "El último comando no escribió nada: selecciona el texto que quieres explicar."))
        case .failure:
            throw ClaudeAssistError.failed(String(localized: "No se reconoce la salida del último comando: selecciona el texto que quieres explicar."))
        }
    }
}

/// Estado de «¿Qué pasó aquí?» (Mac e iPhone/iPad).
@MainActor
@Observable
final class TerminalExplainModel {

    enum State: Equatable {
        case idle
        case reading
        case asking
        case answered(String)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var request: TerminalExplainRequest?
    @ObservationIgnored private let ask: ClaudeAssistAsk

    init(ask: @escaping ClaudeAssistAsk) {
        self.ask = ask
    }

    var isBusy: Bool { state == .reading || state == .asking }

    var answer: String? {
        if case .answered(let text) = state { return text }
        return nil
    }

    /// Explica `request` (texto ya elegido).
    func explain(_ request: TerminalExplainRequest) async {
        guard !isBusy else { return }
        guard !request.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state = .failed(String(localized: "No hay texto que explicar."))
            return
        }
        self.request = request
        state = .asking
        do {
            let text = TerminalExplain.cleanAnswer(try await ask(TerminalExplain.prompt(request)))
            state = text.isEmpty ? .failed(ClaudeAssistError.empty.userMessage) : .answered(text)
        } catch {
            state = .failed(error.userMessage)
            Log.terminal.notice("«¿Qué pasó aquí?» falló: \(error.userMessage, privacy: .public)")
        }
    }

    /// Sin selección: lee la salida del último comando y la explica.
    func explainLastOutput(read: () async throws -> (output: String, command: String?), context: TerminalExplainRequest) async {
        guard !isBusy else { return }
        state = .reading
        do {
            let last = try await read()
            let request = TerminalExplainRequest(
                output: last.output, command: last.command ?? context.command,
                folder: context.folder, branch: context.branch, fromSelection: false
            )
            state = .idle
            await explain(request)
        } catch {
            state = .failed(error.userMessage)
        }
    }

    /// Prompt para «Mandarlo como encargo» (con la respuesta ya recibida).
    var taskPrompt: String? {
        guard let request, let answer else { return nil }
        return TerminalExplain.taskPrompt(request, answer: answer)
    }

    /// Vuelve a preguntar lo mismo (tras un fallo).
    func retry() async {
        guard let request, !isBusy else { return }
        state = .idle
        await explain(request)
    }

    func reset() {
        state = .idle
        request = nil
    }
}

/// Un borrador de encargo que abre la hoja de encargos («Mandarlo como encargo»).
struct ClaudeTaskDraft: Identifiable, Equatable, Sendable {
    let id = UUID()
    let prompt: String
}
