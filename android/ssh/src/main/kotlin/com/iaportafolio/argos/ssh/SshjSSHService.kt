package com.iaportafolio.argos.ssh

import com.iaportafolio.argos.core.ConnectionHealthProbing
import com.iaportafolio.argos.core.ConnectionProbeResult
import com.iaportafolio.argos.core.RemoteTimeout
import com.iaportafolio.argos.core.SSHServiceError
import com.iaportafolio.argos.core.SSHServicing
import com.iaportafolio.argos.core.TerminalAttach
import com.iaportafolio.argos.core.TerminalControlEvent
import com.iaportafolio.argos.core.TerminalStreaming
import com.iaportafolio.argos.core.agent.AgentExecCommands
import com.iaportafolio.argos.core.agent.AgentExecException
import com.iaportafolio.argos.core.agent.AgentExecStreaming
import com.iaportafolio.argos.core.agent.AgentStdinExchange
import com.iaportafolio.argos.core.agent.ClaudeAuthStatus
import com.iaportafolio.argos.core.agent.PersistentAgentError
import com.iaportafolio.argos.core.agent.PersistentAgentException
import com.iaportafolio.argos.core.agent.RemoteDirectoryListing
import com.iaportafolio.argos.core.files.RemoteFileBrowsing
import com.iaportafolio.argos.core.files.RemoteFileContent
import com.iaportafolio.argos.core.files.RemoteFileEntry
import com.iaportafolio.argos.core.git.GitOperations
import com.iaportafolio.argos.core.github.GitHubOperations
import com.iaportafolio.argos.core.homefile.HomeFileExpectation
import com.iaportafolio.argos.core.homefile.HomeFileWriteOutcome
import com.iaportafolio.argos.core.keys.AuthorizedKeysCommands
import com.iaportafolio.argos.core.monitor.ServerMemoryPressure
import com.iaportafolio.argos.core.monitor.ServerMemoryReader
import com.iaportafolio.argos.core.monitor.ServerMemoryReading
import com.iaportafolio.argos.core.monitor.ServerResourceCommands
import com.iaportafolio.argos.core.monitor.ServerResourceParser
import com.iaportafolio.argos.core.monitor.ServerResourceReading
import com.iaportafolio.argos.core.monitor.ServerResourceSample
import com.iaportafolio.argos.core.ports.ActivePortForward
import com.iaportafolio.argos.core.ports.ListeningPort
import com.iaportafolio.argos.core.ports.PortForwardOperations
import com.iaportafolio.argos.core.ports.PortForwardRequest
import com.iaportafolio.argos.core.projects.Project
import com.iaportafolio.argos.core.projects.ProjectCommands
import com.iaportafolio.argos.core.projects.ProjectListing
import com.iaportafolio.argos.core.status.ClaudeActivityReading
import com.iaportafolio.argos.core.status.ClaudeActivitySnapshot
import com.iaportafolio.argos.core.status.ClaudeHookInstaller
import com.iaportafolio.argos.core.status.ClaudeHookMaintenance
import com.iaportafolio.argos.core.status.ClaudeStatusCommands
import com.iaportafolio.argos.core.tmux.CodingAgent
import com.iaportafolio.argos.core.tmux.TmuxCommands
import com.iaportafolio.argos.core.tmux.TmuxOutputParser
import com.iaportafolio.argos.core.tmux.TmuxPaneDirection
import com.iaportafolio.argos.core.tmux.TmuxSession
import com.iaportafolio.argos.core.tmux.TmuxWindow
import com.iaportafolio.argos.core.tmux.WindowColor
import com.iaportafolio.argos.core.tmux.WindowNameValidator
import com.iaportafolio.argos.core.usage.ClaudeLimitsAccess
import com.iaportafolio.argos.core.usage.ClaudeLimitsException
import com.iaportafolio.argos.core.usage.ClaudeLimitsInstallState
import com.iaportafolio.argos.core.usage.ClaudeLimitsInstaller
import com.iaportafolio.argos.core.usage.ClaudeLimitsReading
import com.iaportafolio.argos.core.vault.VaultCommandOutput
import com.iaportafolio.argos.core.vault.VaultCommands
import com.iaportafolio.argos.core.vault.VaultHookInstaller
import com.iaportafolio.argos.core.vault.VaultScript
import com.iaportafolio.argos.core.vault.VaultTransport
import java.io.OutputStream
import kotlin.coroutines.cancellation.CancellationException
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.json.JsonObject

/**
 * [SSHServicing] sobre sshj (port de `SSHService.swift` + `SSHSessionManagement.swift`,
 * `SSHKeyAuthorization.swift`, `Projects/SSHProjects.swift`, `ClaudeStatus/SSHClaudeStatus.swift`,
 * `RemotePrivateFile.swift`, `SSHFileTransfer.swift` y la parte no-streaming de
 * `Agent/SSHAgentExec.swift`).
 *
 * Cada operación es un comando corto por el CANAL DE COMANDOS (exec), con los comandos y
 * parsers de `core`: byte a byte los de Apple, porque los servidores son los mismos.
 *
 * También es [TerminalStreaming] (port de `SSHTerminalSession.swift`): cada terminal en vivo
 * es un canal PTY propio sobre la MISMA conexión ([SshjTerminal]), en paralelo a la gestión.
 *
 * Y es [RemoteFileBrowsing] (port de `Files/SSHFileBrowser.swift`): explorador de solo lectura
 * por SFTP con un cliente SFTP reutilizado por conexión ([SshjFileBrowser]).
 *
 * Y es [AgentExecStreaming] (resto de `Agent/SSHAgentExec.swift`): canal exec sin PTY para lanzar
 * el agente y seguir su log, cada uno en una conexión dedicada ([SshjAgentExec]).
 *
 * Y es [GitOperations] (port de `Git/SSHGit.swift`): el panel «Cambios» con comandos git cortos
 * por el canal de comandos ([SshjGit]), y [GitHubOperations] (`GitHub/SSHGitHub.swift`): PR, CI y
 * clonado con el `gh` del servidor ([SshjGitHub]).
 */
class SshjSSHService internal constructor(private val connection: SshjConnection) :
    SSHServicing,
    TerminalStreaming,
    RemoteFileBrowsing,
    AgentExecStreaming,
    GitOperations by SshjGit(connection),
    GitHubOperations by SshjGitHub(connection),
    PortForwardOperations,
    ConnectionHealthProbing,
    ClaudeHookMaintenance,
    ClaudeActivityReading,
    ServerResourceReading,
    ServerMemoryReader,
    ClaudeLimitsAccess,
    VaultTransport {

    private val terminal = SshjTerminal(connection)
    private val files = SshjFileBrowser(connection)
    private val agentExec = SshjAgentExec(connection)
    private val ports = SshjPortForwarding(connection)
    private val homeFiles = SshjHomeFiles(connection)
    private val projectsStore = SshjProjectsStore(connection, homeFiles)

    // MARK: Canal exec del agente

    override suspend fun runAgentExec(command: String, stdin: Flow<ByteArray>, output: suspend (ByteArray) -> Unit) =
        agentExec.run(command, stdin, output)

    override suspend fun claudeAuthStatus(): ClaudeAuthStatus? {
        val claudePath = locateClaude() ?: return null
        // Arrancar `claude` en frío puede tardar.
        val result = connection.capture(AgentExecCommands.claudeAuthStatus(claudePath), CommandTimeouts.MEDIUM)
        return AgentExecCommands.parseAuthStatus(result.stdout)
    }

    // MARK: Explorador de archivos (SFTP)

    override suspend fun listRemoteDirectory(path: String, root: String): List<RemoteFileEntry> =
        files.listRemoteDirectory(path, root)

    override suspend fun readRemoteFile(path: String, root: String, maxBytes: Long): RemoteFileContent =
        files.readRemoteFile(path, root, maxBytes)

    override suspend fun downloadRemoteFile(path: String, root: String, destination: OutputStream): Long =
        files.downloadRemoteFile(path, root, destination)

    override suspend fun indexProjectFiles(root: String): List<String> = files.indexProjectFiles(root)

    override suspend fun listRemoteDirectories(path: String): RemoteDirectoryListing =
        files.listRemoteDirectories(path)

    // MARK: Terminal en vivo

    override suspend fun attachTerminal(
        session: String,
        initialCols: Int,
        initialRows: Int,
        control: Flow<TerminalControlEvent>,
        output: suspend (ByteArray) -> Unit,
    ) = TerminalAttach.monitoring(session, output) { monitored ->
        // Si tmux dice que la sesión no existe, lanza TerminalSessionMissingError (no reintentable).
        terminal.run(TmuxCommands.attach(session), initialCols, initialRows, control, monitored)
    }

    override suspend fun attachCommand(
        command: String,
        initialCols: Int,
        initialRows: Int,
        control: Flow<TerminalControlEvent>,
        output: suspend (ByteArray) -> Unit,
    ) = terminal.run(command, initialCols, initialRows, control, output)

    // MARK: Sesiones

    override suspend fun listSessions(): List<TmuxSession> {
        val result = connection.capture(RemoteTimeout.wrap(TmuxCommands.LIST_SESSIONS))
        // Un tmux colgado que cortó el plazo remoto es un plazo vencido, como el local.
        if (TmuxOutputParser.isRemoteTimeout(result.stdout, result.stderr, result.exitCode)) {
            throw SshCommandTimeoutException(connection.endpoint, RemoteTimeout.POLL_SECONDS.toLong())
        }
        return TmuxOutputParser.parseListSessions(result.stdout, result.stderr, result.exitCode)
    }

    // MARK: Salud de la conexión

    /** Ver [ConnectionHealthProbing]: invalida la conexión compartida si no responde a tiempo. */
    override suspend fun probeConnection(timeoutMillis: Long): ConnectionProbeResult =
        connection.probe(timeoutMillis.milliseconds)

    override suspend fun disconnect() {
        ports.stopAll()
        files.close()
        connection.disconnect()
    }

    /**
     * Prueba la conexión (host key + autenticación) y devuelve el usuario remoto (`whoami`).
     * Para el botón «Probar conexión»: el llamador hace [disconnect] después.
     */
    suspend fun testConnection(): String = connection.capture(TmuxCommands.WHOAMI).stdout.trim()

    override suspend fun createSession(name: String) = runManagement(TmuxCommands.createSession(name))

    override suspend fun renameSession(oldName: String, newName: String) =
        runManagement(TmuxCommands.renameSession(oldName, newName))

    override suspend fun killSession(name: String) = runManagement(TmuxCommands.killSession(name))

    // MARK: Preparación del entorno tmux

    override suspend fun isTmuxInstalled(): Boolean = succeeds(TmuxCommands.IS_TMUX_INSTALLED)

    override suspend fun canUseSudoNonInteractive(): Boolean = succeeds(TmuxCommands.CAN_USE_SUDO_NON_INTERACTIVE)

    override suspend fun installTmuxWithApt() {
        val result = connection.capture(TmuxCommands.INSTALL_TMUX_WITH_APT, CommandTimeouts.LONG)
        // Verificación independiente del código de salida de apt.
        if (!isTmuxInstalled()) {
            throw SSHServiceError.InstallFailed(result.stderr.trim().ifEmpty { "apt terminó con código ${result.exitCode}." })
        }
    }

    override suspend fun tmuxConfigExists(): Boolean = succeeds(TmuxCommands.TMUX_CONFIG_EXISTS)

    override suspend fun writeDefaultTmuxConfig() {
        val result = connection.capture(TmuxCommands.WRITE_DEFAULT_TMUX_CONFIG)
        if (result.exitCode != 0) {
            throw SSHServiceError.ConfigFailed(result.stderr.trim().ifEmpty { "Código de salida ${result.exitCode}." })
        }
    }

    override suspend fun enableClipboardForwarding() {
        bestEffort { connection.capture(TmuxCommands.ENABLE_CLIPBOARD_FORWARDING) }
    }

    // MARK: Ventanas

    override suspend fun listWindows(session: String): List<TmuxWindow> {
        // Se sondea cada pocos segundos: con plazo también en el servidor (como Swift).
        val result = connection.capture(RemoteTimeout.wrap(TmuxCommands.listWindows(session)))
        return TmuxOutputParser.parseListWindows(result.stdout, result.exitCode)
    }

    override suspend fun selectWindow(session: String, index: Int) =
        runManagement(TmuxCommands.selectWindow(session, index))

    override suspend fun newWindow(session: String) = runManagement(TmuxCommands.newWindow(session))

    override suspend fun newAgentWindow(session: String, agent: CodingAgent, directory: String?) =
        runManagement(TmuxCommands.newAgentWindow(session, agent, directory))

    override suspend fun installedCodingAgents(): Set<CodingAgent> = CodingAgent.parseInstalled(
        connection.capture(posixShell(CodingAgent.installedAgentsScript), CommandTimeouts.MEDIUM).stdout,
    )

    override suspend fun gitBranch(path: String): String? {
        val result = connection.capture(TmuxCommands.gitBranch(path))
        return TmuxOutputParser.parseGitBranch(result.stdout, result.exitCode)
    }

    override suspend fun renameWindow(session: String, index: Int, name: String) {
        val validName = WindowNameValidator.validate(name)
        runManagement(TmuxCommands.renameWindow(session, index, validName))
    }

    override suspend fun setWindowColor(session: String, index: Int, color: WindowColor?) =
        runManagement(TmuxCommands.windowColor(session, index, color))

    override suspend fun killWindow(session: String, index: Int) =
        runManagement(TmuxCommands.killWindow(session, index))

    // MARK: Claves autorizadas

    override suspend fun authorizeKey(line: String) = runManagement(AuthorizedKeysCommands.authorizeKey(line))

    override suspend fun revokeKey(comment: String) = runManagement(AuthorizedKeysCommands.revokeKey(comment))

    // MARK: Paneles

    override suspend fun splitPane(session: String, vertical: Boolean) =
        runManagement(TmuxCommands.splitPane(session, vertical))

    override suspend fun selectPane(session: String, direction: TmuxPaneDirection) =
        runManagement(TmuxCommands.selectPane(session, direction))

    override suspend fun zoomPane(session: String) = runManagement(TmuxCommands.zoomPane(session))

    override suspend fun killPane(session: String) = runManagement(TmuxCommands.killPane(session))

    override suspend fun sendKeys(session: String, keys: String, enter: Boolean) =
        runManagement(TmuxCommands.sendKeys(session, keys, enter))

    // MARK: Hooks de Claude

    // MARK: Monitor de recursos (port de Monitor/SSHServerResources.swift)

    override suspend fun resourceSample(): ServerResourceSample =
        ServerResourceParser.parse(connection.capture(ServerResourceCommands.COMMAND).stdout)

    /** Aviso de memoria (port de la sección de memoria de `WorkspacePollCommand`): con plazo remoto, como los sondeos. */
    override suspend fun serverMemory(): ServerMemoryReading? =
        ServerMemoryReading.parse(connection.capture(RemoteTimeout.wrap(ServerMemoryPressure.COMMAND)).stdout)

    override suspend fun claudeActivity(): ClaudeActivitySnapshot {
        val result = connection.capture(RemoteTimeout.wrap(ClaudeStatusCommands.CLAUDE_ACTIVITY_COMMAND))
        return ClaudeStatusCommands.parseActivity(result.exitCode, result.stdout)
    }

    override suspend fun claudeHooksInstalled(): Boolean = ClaudeHookInstaller.isInstalled(readClaudeSettings())

    /** settings.json puede contener secretos: se escribe privado (600), atómico y con copia. */
    override suspend fun installClaudeHooks() {
        val merged = ClaudeHookInstaller.installing(readClaudeSettings())
        val content = ClaudeHookInstaller.serialize(merged).toByteArray(Charsets.UTF_8)
        writeHomeFilePrivately(content, ClaudeStatusCommands.CLAUDE_SETTINGS_RELATIVE_PATH, backup = true)
    }

    override suspend fun upgradeClaudeHooksIfOutdated(): Boolean {
        val settings = readClaudeSettings()
        if (!ClaudeHookInstaller.needsUpgrade(settings)) return false
        val content = ClaudeHookInstaller.serialize(ClaudeHookInstaller.installing(settings)).toByteArray(Charsets.UTF_8)
        writeHomeFilePrivately(content, ClaudeStatusCommands.CLAUDE_SETTINGS_RELATIVE_PATH, backup = true)
        return true
    }

    private suspend fun readClaudeSettings() =
        ClaudeHookInstaller.parseSettings(readHomeFile(ClaudeStatusCommands.CLAUDE_SETTINGS_RELATIVE_PATH))

    // MARK: Límites de uso de Claude (port de ClaudeUsage/SSHClaudeLimits.swift)

    override suspend fun claudeLimitsState(): ClaudeLimitsInstallState {
        val settings = readClaudeSettings()
        if (!ClaudeLimitsInstaller.isInstalled(settings)) return ClaudeLimitsInstallState.Inactive
        return ClaudeLimitsInstallState.of(
            settings,
            previousFile = readHomeFile(ClaudeLimitsInstaller.PREVIOUS_RELATIVE_PATH),
            script = readHomeFile(ClaudeLimitsInstaller.SCRIPT_RELATIVE_PATH),
        )
    }

    /**
     * Primero el script y el comando anterior (la statusline nueva debe encontrarlos); después
     * settings.json, solo si no cambió desde que se leyó. Ya puesta, nunca inventa el anterior.
     */
    override suspend fun installClaudeLimits() {
        val before = readHomeFile(ClaudeStatusCommands.CLAUDE_SETTINGS_RELATIVE_PATH)
        val installation = ClaudeLimitsInstaller.installing(ClaudeHookInstaller.parseSettings(before))
        writeHomeFilePrivately(ClaudeLimitsInstaller.SCRIPT.toByteArray(Charsets.UTF_8), ClaudeLimitsInstaller.SCRIPT_RELATIVE_PATH, backup = false)
        installation.previousCommand?.let { previous ->
            val contents = ClaudeLimitsInstaller.previousFileContents(previous)
            writeHomeFilePrivately(contents.toByteArray(Charsets.UTF_8), ClaudeLimitsInstaller.PREVIOUS_RELATIVE_PATH, backup = false)
        }
        writeClaudeSettings(installation.settings, readAs = before)
    }

    /** Sin la cabecera del anterior se niega sin tocar settings.json; después borra los límites guardados. */
    override suspend fun uninstallClaudeLimits() {
        val before = readHomeFile(ClaudeStatusCommands.CLAUDE_SETTINGS_RELATIVE_PATH)
        val settings = ClaudeHookInstaller.parseSettings(before)
        if (ClaudeLimitsInstaller.isInstalled(settings)) {
            val previous = ClaudeLimitsInstaller.previousCommand(readHomeFile(ClaudeLimitsInstaller.PREVIOUS_RELATIVE_PATH))
                ?: throw ClaudeLimitsException.PreviousMissing()
            writeClaudeSettings(ClaudeLimitsInstaller.removing(settings, previous), readAs = before)
        }
        runChecked("rm -f \"\$HOME/${ClaudeLimitsInstaller.LIMITS_RELATIVE_PATH}\"", "No se pudieron borrar los límites guardados.")
    }

    /** settings.json se relee justo antes de escribirlo: Claude Code u otro dispositivo pueden haberlo tocado. */
    private suspend fun writeClaudeSettings(settings: JsonObject, readAs: String) {
        if (readHomeFile(ClaudeStatusCommands.CLAUDE_SETTINGS_RELATIVE_PATH) != readAs) throw ClaudeLimitsException.SettingsChanged()
        val content = ClaudeHookInstaller.serialize(settings).toByteArray(Charsets.UTF_8)
        writeHomeFilePrivately(content, ClaudeStatusCommands.CLAUDE_SETTINGS_RELATIVE_PATH, backup = true)
    }

    /**
     * Sección `limits` del sondeo, con plazo remoto. Sin archivo `cat` sale con 1 y no es un fallo;
     * sin la línea `now` (plazo vencido, salida cortada) sí: «no se leyó» no borra la última lectura.
     */
    override suspend fun claudeLimits(): ClaudeLimitsReading? {
        val result = connection.capture(RemoteTimeout.wrap(ClaudeLimitsInstaller.POLL_COMMAND))
        val answered = result.exitCode != RemoteTimeout.EXPIRED_EXIT_CODE && result.stdout.lineSequence().any { it.startsWith("now ") }
        if (!answered) throw SSHServiceError.CommandFailed(result.exitCode, "no se pudieron leer los límites de Claude")
        return ClaudeLimitsReading.parse(result.stdout)
    }

    // MARK: Proyectos

    /** Un proyecto ilegible no invalida el resto (ver [SshjProjectsStore]). */
    override suspend fun loadProjects(): List<Project> = projectsStore.load()

    /**
     * Conserva lo desconocido, se niega con un formato más nuevo y, si otro dispositivo cambió el
     * archivo entretanto, reaplica solo lo que cambió la app (ver [SshjProjectsStore]).
     */
    override suspend fun saveProjects(projects: List<Project>) = projectsStore.save(projects)

    override suspend fun sessionFirstPanePaths(): Map<String, String> {
        val result = connection.capture(ProjectCommands.FIRST_PANE_PATHS)
        return if (result.exitCode == 0) ProjectListing.firstPanePaths(result.stdout) else emptyMap()
    }

    override suspend fun startProject(sessionName: String, path: String, startupCommand: String?) {
        val result = connection.capture(ProjectCommands.startProject(sessionName, path, startupCommand))
        ProjectCommands.startProjectFailure(result.exitCode, result.stderr, path)?.let { throw it }
    }

    override suspend fun stopSession(sessionName: String) {
        runChecked(ProjectCommands.stopSession(sessionName), ProjectCommands.stopSessionFailureMessage(sessionName))
    }

    // MARK: Subidas

    override suspend fun uploadPastedFile(data: ByteArray, fileExtension: String): String =
        connection.upload(data, UploadPaths.pasted(fileExtension, System.currentTimeMillis()))

    override suspend fun uploadDroppedFile(data: ByteArray, originalName: String): String =
        connection.upload(data, UploadPaths.dropped(originalName, System.currentTimeMillis()))

    // MARK: Panel de agente

    override suspend fun locateClaude(): String? =
        AgentExecCommands.parseLocateClaude(connection.capture(AgentExecCommands.LOCATE_CLAUDE_SCRIPT).stdout)

    override suspend fun killAgentProcess(pid: Int) {
        bestEffort { connection.capture(AgentExecCommands.killAgentProcess(pid)) }
    }

    override suspend fun availableMemoryKB(): Int? =
        AgentExecCommands.parseAvailableMemoryKB(connection.capture(AgentExecCommands.AVAILABLE_MEMORY_COMMAND).stdout)
            ?.takeIf { it in Int.MIN_VALUE..Int.MAX_VALUE }
            ?.toInt()

    override suspend fun remoteDirectoryExists(path: String): Boolean = AgentExecCommands.parseRemoteDirectoryExists(
        connection.capture(AgentExecCommands.remoteDirectoryExists(path)).stdout,
    )

    override suspend fun runAgentScript(command: String): String {
        // Bajo `sh`: con zsh como shell de login, el comodín del listado sin agentes abortaría.
        val result = connection.capture(posixShell(command), CommandTimeouts.MEDIUM)
        if (result.exitCode == 0) return result.stdout
        val detail = result.stderr.trim()
        if (AgentExecCommands.isAgentDead(detail)) throw PersistentAgentException(PersistentAgentError.NOT_RUNNING)
        if (AgentExecCommands.isAgentBusy(detail)) throw PersistentAgentException(PersistentAgentError.SEND_BUSY)
        if (AgentExecCommands.isAgentStuck(detail)) throw PersistentAgentException(PersistentAgentError.STUCK)
        throw AgentExecException(if (detail.isEmpty()) "código de salida ${result.exitCode}" else detail.takeLast(AGENT_DETAIL_LIMIT))
    }

    // MARK: Bóveda de secretos (port de Vault/SSHVault.swift)

    override suspend fun runVaultCommand(command: String): VaultCommandOutput {
        val result = connection.capture(command, CommandTimeouts.MEDIUM)
        return VaultCommandOutput(result.stdout, result.stderr, result.exitCode)
    }

    /** stdin (claves de trabajo, valores cifrados) nunca por la línea de comandos. */
    override suspend fun runVaultCommand(command: String, input: ByteArray): String =
        AgentStdinExchange.firstLine(this, command, input) { it.contains("ARGOS_VAULT_") }

    override suspend fun readVaultFile(relativePath: String): String = readHomeFile(relativePath)

    override suspend fun writeVaultHeader(text: String, onlyIfAbsent: Boolean): Boolean {
        val outcome = homeFiles.write(
            text.toByteArray(Charsets.UTF_8),
            VaultScript.HEADER_RELATIVE_PATH,
            if (onlyIfAbsent) HomeFileExpectation.AbsentOrEmpty else HomeFileExpectation.Any,
            if (onlyIfAbsent) null else SshjHomeFiles.BACKUP_SUFFIX,
        )
        return outcome == HomeFileWriteOutcome.WRITTEN
    }

    override suspend fun installVaultScript() {
        writeHomeFilePrivately(VaultScript.source.toByteArray(Charsets.UTF_8), VaultScript.INSTALLED_RELATIVE_PATH, backup = false)
        runChecked(VaultCommands.markInstalledExecutable(), "No se pudo instalar argos-secret en el servidor.")
    }

    override suspend fun installVaultHooks() {
        val settings = readClaudeSettings()
        if (VaultHookInstaller.isInstalled(settings)) return
        val content = ClaudeHookInstaller.serialize(VaultHookInstaller.installing(settings)).toByteArray(Charsets.UTF_8)
        writeHomeFilePrivately(content, ClaudeStatusCommands.CLAUDE_SETTINGS_RELATIVE_PATH, backup = true)
    }

    // MARK: Ficheros privados en $HOME (port de RemotePrivateFile.swift)

    /** Contenido de `~/<relativePath>`, o `""` si no existe. Un fallo de lectura LANZA. */
    private suspend fun readHomeFile(relativePath: String): String = homeFiles.read(relativePath)

    /**
     * Escribe [data] en `~/<relativePath>` de forma privada (umask 077) y atómica, bajo el cerrojo
     * compartido con el Mac y el iPhone/iPad. El contenido viaja por SFTP, nunca en la línea de
     * comandos.
     */
    private suspend fun writeHomeFilePrivately(data: ByteArray, relativePath: String, backup: Boolean) {
        homeFiles.write(data, relativePath, HomeFileExpectation.Any, if (backup) SshjHomeFiles.BACKUP_SUFFIX else null)
    }

    // MARK: Ejecución

    /** Comando de gestión: código distinto de 0 → [SSHServiceError.CommandFailed] con el stderr. */
    private suspend fun runManagement(command: String) {
        val result = connection.capture(command)
        TmuxOutputParser.managementFailure(result.exitCode, result.stderr)?.let { throw it }
    }

    /** Ejecuta y devuelve stdout; lanza [SSHServiceError.CommandFailed] si sale con error. */
    private suspend fun runChecked(command: String, failureMessage: String): String {
        val result = connection.capture(command)
        if (result.exitCode != 0) {
            throw SSHServiceError.CommandFailed(result.exitCode, result.stderr.trim().ifEmpty { failureMessage })
        }
        return result.stdout
    }

    private suspend fun succeeds(command: String): Boolean = connection.capture(command).exitCode == 0

    /** Operación best-effort (como los `try?` de Apple): nunca lanza, salvo la cancelación. */
    private suspend fun bestEffort(block: suspend () -> Unit) {
        try {
            block()
        } catch (cancellation: CancellationException) {
            throw cancellation
        } catch (_: Exception) {
            // Sin conexión, canal caído o error de autenticación: se ignora a propósito.
        }
    }

    // MARK: Reenvío de puertos (servidor → teléfono)

    override suspend fun listeningPorts(): List<ListeningPort> = ports.listeningPorts()

    override suspend fun startPortForward(remotePort: Int, targetHost: String, preferredLocalPort: Int): ActivePortForward =
        ports.startPortForward(remotePort, targetHost, preferredLocalPort)

    override suspend fun stopPortForward(id: String) = ports.stopPortForward(id)

    override suspend fun activePortForwards(): List<ActivePortForward> = ports.activePortForwards()

    override suspend fun pendingPortForwardRequests(): List<PortForwardRequest> = ports.pendingPortForwardRequests()

    override suspend fun dismissPortForwardRequest(port: Int) = ports.dismissPortForwardRequest(port)

    private companion object {
        /** Apple muestra los últimos 600 caracteres del stderr del agente. */
        const val AGENT_DETAIL_LIMIT = 600
    }
}
