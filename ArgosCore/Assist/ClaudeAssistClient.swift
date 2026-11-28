//
//  ClaudeAssistClient.swift
//  ArgosCore
//
//  Hace la pregunta de `ClaudeAssistScript` al `claude` del servidor y devuelve el texto.
//  Las pantallas reciben un `ClaudeAssistAsk` (en los tests, uno simulado).
//

import Foundation

/// Pregunta a Claude (prompt completo) y devuelve su respuesta.
typealias ClaudeAssistAsk = @Sendable (String) async throws -> String

/// Ajustes de las ayudas con Claude (en el dispositivo).
enum ClaudeAssistSettings {
    /// Interruptor global (Ajustes): apaga «¿Qué pasó aquí?», lenguaje natural a comando y
    /// «Ordenar con Claude».
    static let enabledKey = "claudeAssist.enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Aviso que acompaña a cada ayuda: se usa la suscripción del usuario.
    static var subscriptionNotice: String {
        String(localized: "Usa tu suscripción de Claude: corre claude en el servidor, con el modelo rápido y sin herramientas.")
    }
}

enum ClaudeAssistClient {

    /// Pregunta del servicio de un servidor (token de suscripción del llavero, si lo hay).
    static func asker(
        service: any SSHServicing,
        model: String = ClaudeAssistScript.defaultModel,
        seconds: Int = ClaudeAssistScript.defaultSeconds
    ) -> ClaudeAssistAsk {
        { (prompt: String) in
            try await ask(service: service, prompt: prompt, model: model, seconds: seconds,
                          oauthToken: KeychainStore.claudeOAuthToken())
        }
    }

    /// Ejecuta el script y espera la respuesta (con plazo propio por encima del remoto).
    static func ask(
        service: any SSHServicing, prompt: String, model: String, seconds: Int, oauthToken: String?
    ) async throws -> String {
        guard ClaudeAssistSettings.isEnabled else { throw ClaudeAssistError.disabled }
        guard let claude = try await service.locateClaude() else { throw ClaudeAssistError.notInstalled }
        let command = ClaudeAssistScript.command(claudePath: claude, model: model, seconds: seconds)
        try RemoteCommandLimit.check(ShellQuoting.posixShell(command))
        // stdin queda ABIERTO hasta tener la respuesta (si se cerrara, `runAgentExec` dejaría
        // de leer); el script sabe dónde acaba el prompt por su tamaño.
        let (stdin, input) = AsyncStream<[UInt8]>.makeStream()
        input.yield(ClaudeAssistScript.stdinPayload(oauthToken: oauthToken, prompt: prompt))
        let (output, sink) = AsyncStream<[UInt8]>.makeStream()
        let run = Task { try await service.runAgentExec(command: command, stdin: stdin, output: sink) }
        defer { run.cancel(); input.finish() }
        // Dos intentos posibles más la lectura del prompt, y un margen.
        let limit = Duration.seconds(seconds * 2 + ClaudeAssistScript.readSeconds + 15)
        let collected = try await collect(output, limit: limit)
        guard let collected else { throw ClaudeAssistError.timeout }
        input.finish()
        if case .failure(let error) = await run.result, !(error is CancellationError) {
            Log.ssh.notice("Ayuda con Claude: el canal terminó con error: \(error.userMessage, privacy: .public)")
        }
        switch ClaudeAssistScript.parse(String(decoding: collected, as: UTF8.self)) {
        case .success(let text): return text
        case .failure(let error): throw error
        }
    }

    /// Lee hasta la línea del código de salida (o el fin), o `nil` si vence el plazo.
    private static func collect(_ output: AsyncStream<[UInt8]>, limit: Duration) async throws -> [UInt8]? {
        try await withThrowingTaskGroup(of: [UInt8]?.self) { group in
            group.addTask {
                var bytes: [UInt8] = []
                for await chunk in output {
                    bytes += chunk
                    let text = String(decoding: bytes, as: UTF8.self)
                    if let range = text.range(of: ClaudeAssistScript.exitMarker, options: .backwards),
                       text[range.upperBound...].contains("\n") {
                        break
                    }
                    if bytes.count > ClaudeAssistScript.maxOutputBytes * 2 { break }
                }
                return bytes
            }
            group.addTask {
                try await Task.sleep(for: limit)
                return nil
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
