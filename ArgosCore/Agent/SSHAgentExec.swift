//
//  SSHAgentExec.swift
//  Argos
//
//  Extensión de `SSHService` para el panel de agente de Claude Code: localiza el
//  binario remoto y ejecuta `claude` headless por un canal exec BIDIRECCIONAL.
//
//  A diferencia del PTY del terminal (`SSHTerminalSession`), aquí se usa
//  `SSHClient.withExec` (RFC 4254, 8-bit safe, sin secuencias de terminal): ideal
//  para el stream-json. Reutiliza el mismo `connectedClient()` autenticado (TOFU +
//  Keychain + heartbeat). Solo se reenvía **stdout** al consumidor (es donde viaja el
//  NDJSON); stderr se registra para diagnóstico.
//

import Foundation
import os
import Citadel
import NIOCore                 // ByteBuffer
import NIOConcurrencyHelpers   // NIOLockedValueBox

/// Error del proceso `claude` remoto que incluye su stderr (mucho más útil que un
/// `ChannelError` genérico: aquí aparece "not logged in", "unknown option", etc.).
struct AgentExecError: LocalizedError {
    let message: String
    var errorDescription: String? {
        String(localized: "El agente de Claude se cerró. Detalle del servidor:\n\(message)")
    }
}

/// Errores del agente persistente.
enum PersistentAgentError: LocalizedError, Equatable {
    case notRunning
    case claudeMissing
    /// El agente es de Codex y no está en el servidor.
    case codexMissing
    case opencodeMissing
    case museMissing
    /// El agente es de un motor que esta versión no conoce.
    case unknownEngine
    case busy
    /// Al enviar: el cerrojo del agente estaba cogido (hibernándose, arrancando u otro envío).
    case sendBusy
    /// claude murió nada más arrancar; lleva el final de su `err.log`.
    case launchFailed(String)
    /// El proceso no murió ni con KILL: la carpeta se conserva.
    case stuck
    /// La línea no llegó entera al servidor (conexión cortada a medio envío).
    case truncatedSend

    var errorDescription: String? {
        switch self {
        case .notRunning:
            return String(localized: "El agente ya no está en marcha en el servidor. Reanúdalo para seguir la conversación.")
        case .claudeMissing:
            return String(localized: "Claude Code no está instalado en el servidor (no se encontró el comando «claude»).")
        case .codexMissing:
            return String(localized: "Codex no está instalado en el servidor (no se encontró el comando «codex»).")
        case .opencodeMissing:
            return String(localized: "OpenCode no está instalado en el servidor (no se encontró el comando «opencode»).")
        case .museMissing:
            return String(localized: "Muse Code no está instalado en el servidor (no se encontró el comando «muse»).")
        case .unknownEngine:
            return String(localized: "Este agente usa un motor que esta versión de Argos no conoce: actualiza la app para seguir con él.")
        case .busy:
            return String(localized: "Otro dispositivo está arrancando este agente ahora mismo. Inténtalo de nuevo en unos segundos.")
        case .sendBusy:
            return String(localized: "El agente está ocupado; reintenta en unos segundos.")
        case .launchFailed(let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? String(localized: "Claude se cerró nada más arrancar en el servidor y no dejó ningún mensaje.")
                : String(localized: "Claude se cerró nada más arrancar en el servidor:\n\(trimmed)")
        case .stuck:
            return String(localized: "El agente no responde a la orden de parar. Inténtalo de nuevo; si sigue, reinicia el servidor.")
        case .truncatedSend:
            return String(localized: "El mensaje no llegó entero al servidor (se cortó la conexión). Vuelve a enviarlo.")
        }
    }
}

/// Resultado de listar un directorio remoto: su ruta absoluta y sus subcarpetas.
struct RemoteDirectoryListing: Sendable, Equatable {
    let path: String
    let subdirectories: [String]
}

/// Estado de autenticación de `claude` en un servidor (de `claude auth status --json`).
struct ClaudeAuthStatus: Sendable, Equatable {
    let loggedIn: Bool
    /// Tipo de suscripción ("max", "pro", …) si está logueado con suscripción.
    let subscriptionType: String?
    let email: String?

    /// `true` si usa una suscripción de pago (no API/console).
    var usesSubscription: Bool {
        guard let subscriptionType else { return false }
        return !subscriptionType.isEmpty
    }
}

extension SSHService {

    /// Mata el proceso `claude` de un agente por su PID, comprobando ANTES que ese PID
    /// sigue siendo un agente stream-json (el PID podría haberse reutilizado).
    func killAgentProcess(pid: Int32) async {
        let command = "ps -o args= -p \(pid) | grep -q -- '--input-format stream-json' "
            + "&& { kill -TERM \(pid); sleep 2; kill -KILL \(pid) 2>/dev/null; } ; true"
        guard let client = try? await connectedClient() else { return }
        _ = try? await capture(client, command: command)
    }

    /// Memoria disponible en el servidor (KB, `MemAvailable`), o `nil` si no es Linux.
    func availableMemoryKB() async throws -> Int? {
        let client = try await connectedClient()
        let result = try await capture(client, command: "awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null")
        return Int(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Localiza `claude` en el servidor de forma robusta: prueba la shell de login del
    /// usuario y varias shells comunes (para cargar el PATH donde vive `claude`, p. ej.
    /// `~/.local/bin`, nvm…), y si eso falla, comprueba rutas de instalación conocidas.
    /// Tolera el ruido que los perfiles de login imprimen en stdout (toma la última línea
    /// que sea una ruta absoluta).
    func locateClaude() async throws -> String? {
        try await locateCommand(Self.locateClaudeScript)
    }

    /// Localiza `codex` como `locateClaude` (npm global, `~/.local/bin`, paquetes…).
    func locateCodex() async throws -> String? {
        try await locateCommand(Self.locateCodexScript)
    }

    /// Localiza el binario de uno de los otros CLI (mismos sitios que Motores).
    func locateCLI(_ cli: EngineCLI) async throws -> String? {
        cli == .codex ? try await locateCodex() : try await locateCommand(Self.locateScript(cli))
    }

    /// Como `locateCodexScript`, para cualquier CLI de Motores.
    static func locateScript(_ cli: EngineCLI) -> String {
        """
        for s in "$SHELL" bash zsh sh; do
          p=$("$s" -lc 'command -v \(cli.rawValue)' 2>/dev/null | tail -n1)
          case "$p" in /*) echo "$p"; exit 0;; esac
        done
        for c in \(cli.fallbackPaths.joined(separator: " ")); do
          [ -x "$c" ] && { echo "$c"; exit 0; }
        done
        exit 1
        """
    }

    // Nota: el `command -v` de cada shell de login puede ir precedido del MOTD/perfil;
    // `tail -n1` se queda con la ruta. El `case /*` filtra a rutas absolutas.
    static let locateClaudeScript = """
    for s in "$SHELL" bash zsh sh; do
      p=$("$s" -lc 'command -v claude' 2>/dev/null | tail -n1)
      case "$p" in /*) echo "$p"; exit 0;; esac
    done
    for c in "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" \
             "$HOME/.claude/bin/claude" "$HOME/bin/claude" \
             "/usr/local/bin/claude" "/opt/homebrew/bin/claude" "/usr/bin/claude"; do
      [ -x "$c" ] && { echo "$c"; exit 0; }
    done
    exit 1
    """

    /// Mismos sitios de reserva que Motores (`EngineInventory`), para que muestre el `codex`
    /// que lanzarán los agentes.
    static let locateCodexScript = """
    for s in "$SHELL" bash zsh sh; do
      p=$("$s" -lc 'command -v codex' 2>/dev/null | tail -n1)
      case "$p" in /*) echo "$p"; exit 0;; esac
    done
    for c in \(EngineCLI.codex.fallbackPaths.joined(separator: " ")); do
      [ -x "$c" ] && { echo "$c"; exit 0; }
    done
    exit 1
    """

    private func locateCommand(_ script: String) async throws -> String? {
        let client = try await connectedClient()
        let result = try await capture(client, command: script)
        return result.stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.hasPrefix("/") }
    }

    /// Lista las subcarpetas de `path` en el servidor (para el selector visual). Devuelve
    /// la ruta absoluta resuelta (`pwd`) y los nombres de subdirectorios ordenados.
    func listRemoteDirectories(at path: String) async throws -> RemoteDirectoryListing {
        let client = try await connectedClient()
        let target = ClaudeAgentCommand.cdTarget(for: path)
        // `pwd` da la ruta absoluta resuelta; `ls -1Ap | grep '/$'` lista subcarpetas.
        let command = "cd \(target) 2>/dev/null && pwd && ls -1Ap 2>/dev/null | grep '/$'"
        let result = try await capture(client, command: command)

        let lines = result.stdout.split(whereSeparator: \.isNewline).map(String.init)
        guard let pwd = lines.first(where: { $0.hasPrefix("/") }) else {
            throw SSHServiceError.commandFailed(
                exitCode: result.exitCode,
                message: String(localized: "No se pudo abrir el directorio '\(path)'.")
            )
        }
        let listed: [String] = Array(lines.drop(while: { (line: String) in line != pwd }).dropFirst())
        return RemoteDirectoryListing(path: pwd, subdirectories: Self.directoryNames(listed))
    }

    /// Nombres de `ls -1Ap` sin la barra final, sin vacíos y en orden alfabético. Aparte
    /// y con tipos explícitos: encadenado, el compilador de la CI tardaba en comprobarlo.
    static func directoryNames(_ entries: [String]) -> [String] {
        let names: [String] = entries.map { (entry: String) -> String in
            entry.hasSuffix("/") ? String(entry.dropLast()) : entry
        }
        let nonEmpty: [String] = names.filter { (name: String) -> Bool in !name.isEmpty }
        return nonEmpty.sorted { (lhs: String, rhs: String) -> Bool in
            lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
    }

    /// ¿Existe `path` como directorio en el servidor? Expande `~` igual que el comando
    /// del agente (para validar antes de arrancar y evitar un `cd` fallido).
    func runAgentScript(_ command: String) async throws -> String {
        let client = try await connectedClient()
        // Bajo `sh`: con zsh como shell de login, el comodín del listado sin agentes
        // abortaba con «no matches found».
        let result = try await capture(client, command: ShellQuoting.posixShell(command))
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.contains(PersistentAgentScript.deadReply) { throw PersistentAgentError.notRunning }
            if detail.contains(PersistentAgentScript.busyReply) { throw PersistentAgentError.sendBusy }
            if detail.contains(PersistentAgentShell.stuckMarker) { throw PersistentAgentError.stuck }
            throw AgentExecError(message: detail.isEmpty ? String(localized: "código de salida \(String(result.exitCode))") : String(detail.suffix(600)))
        }
        return result.stdout
    }

    func remoteDirectoryExists(_ path: String) async throws -> Bool {
        let client = try await connectedClient()
        let target = ClaudeAgentCommand.cdTarget(for: path)
        let result = try await capture(client, command: "[ -d \(target) ] && echo ARGOS_DIR_OK")
        return result.stdout.contains("ARGOS_DIR_OK")
    }

    /// Consulta `claude auth status --json` en el servidor. Devuelve `nil` si `claude` no
    /// está instalado. La salida JSON incluye `loggedIn`, `subscriptionType`, `email`.
    func claudeAuthStatus() async throws -> ClaudeAuthStatus? {
        guard let claudePath = try await locateClaude() else { return nil }
        let client = try await connectedClient()
        let command = "\(ShellQuoting.singleQuoted(claudePath)) auth status --json"
        let result = try await capture(client, command: command)

        // Extrae el objeto JSON (por si hay ruido de perfil/avisos antes o después).
        guard let json = Self.extractJSONObject(result.stdout),
              let data = json.data(using: .utf8),
              let raw = try? JSONDecoder().decode(RawAuthStatus.self, from: data) else {
            // Sin JSON parseable: lo tratamos como "no logueado" (p. ej. error del CLI).
            return ClaudeAuthStatus(loggedIn: false, subscriptionType: nil, email: nil)
        }
        return ClaudeAuthStatus(
            loggedIn: raw.loggedIn ?? false,
            subscriptionType: raw.subscriptionType,
            email: raw.email
        )
    }

    /// Forma cruda del JSON de `claude auth status --json` (campos opcionales).
    private struct RawAuthStatus: Decodable {
        let loggedIn: Bool?
        let subscriptionType: String?
        let email: String?
    }

    /// Extrae la subcadena del primer `{` al último `}` (descarta ruido de perfil/avisos).
    static func extractJSONObject(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start < end else { return nil }
        return String(text[start...end])
    }

    /// Ejecuta un comando por canal exec bidireccional. Reenvía stdout a `output` y
    /// escribe en stdin lo que llegue por `stdin`. Termina cuando el proceso remoto
    /// cierra (EOF), cuando `stdin` se finaliza, o al cancelarse la tarea.
    func runAgentExec(
        command: String,
        stdin: AsyncStream<[UInt8]>,
        output: AsyncStream<[UInt8]>.Continuation
    ) async throws {
        defer { output.finish() }

        // stderr acumulado (thread-safe): si el proceso muere, lo mostramos en el error
        // en vez de un `ChannelError` genérico.
        let stderrBox = NIOLockedValueBox("")

        do {
            // Conexión dedicada: evita agotar el `MaxSessions` de la conexión compartida.
            // Cada salida anota actividad: un agente que habla no gasta sondeos del vigilante.
            try await withDedicatedClient { client, activity in
                try await client.withExec(ShellQuoting.posixShell(command)) { inbound, outbound in
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        // Proceso remoto -> consumidor: solo stdout (donde va el NDJSON).
                        group.addTask {
                            for try await chunk in inbound {
                                activity.touch()
                                switch chunk {
                                case .stdout(let buffer):
                                    if let bytes = buffer.getBytes(
                                        at: buffer.readerIndex,
                                        length: buffer.readableBytes
                                    ), !bytes.isEmpty {
                                        output.yield(bytes)
                                    }
                                case .stderr(let buffer):
                                    if let bytes = buffer.getBytes(
                                        at: buffer.readerIndex,
                                        length: buffer.readableBytes
                                    ), let text = String(bytes: bytes, encoding: .utf8),
                                       !text.isEmpty {
                                        stderrBox.withLockedValue { $0 += text }
                                        Log.agent.debug("claude stderr (\(text.utf8.count, privacy: .public) bytes): \(text, privacy: .private)")
                                    }
                                }
                            }
                        }

                        // Consumidor -> stdin del proceso remoto (prompts y control_response).
                        group.addTask {
                            do {
                                for await bytes in stdin {
                                    try await outbound.write(ByteBuffer(bytes: bytes))
                                }
                            } catch is CancellationError {
                                // Parada normal.
                            } catch {
                                Log.agent.debug("Fin de escritura a claude: \(String(describing: error), privacy: .private)")
                            }
                        }

                        // En cuanto una rama termina (EOF del proceso o cancelación), paramos
                        // la otra; `withExec` cierra el canal al retornar.
                        _ = try await group.next()
                        group.cancelAll()
                    }
                }
            }
        } catch SSHConnectionError.connectionLost {
            // La conexión murió: eso es lo que hay que decir (y lo que permite «Reanudar»),
            // aunque claude hubiera escrito algo en stderr.
            throw SSHConnectionError.connectionLost
        } catch {
            // Si claude dejó algo en stderr, es mucho más útil que el error de canal.
            let stderr = stderrBox.withLockedValue { $0 }
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stderr.isEmpty {
                throw AgentExecError(message: String(stderr.suffix(600)))
            }
            throw error
        }
    }
}
