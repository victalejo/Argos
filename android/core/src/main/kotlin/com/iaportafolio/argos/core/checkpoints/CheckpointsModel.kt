package com.iaportafolio.argos.core.checkpoints

import com.iaportafolio.argos.core.git.GitCommands
import com.iaportafolio.argos.core.git.GitDiffParser
import com.iaportafolio.argos.core.status.ClaudeActivity
import com.iaportafolio.argos.core.userMessage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * Estado y acciones de la pantalla «Puntos de restauración» (port de `ArgosCore/Git/CheckpointsModel.swift`):
 * activarlos en el proyecto, la lista de turnos, qué cambió en el turno elegido (o desde entonces),
 * el diff de un archivo y las restauraciones con su confirmación.
 *
 * Los comandos van por [run] (SSH en la app, un `sh` local o un sshd en los tests) y el hook por
 * [hooks]. Como el `@MainActor` de Apple, se usa desde un único hilo (el principal en la app): las
 * acciones se intercalan solo en sus suspensiones, y [filesRequest]/[diffRequest] descartan
 * respuestas que ya no corresponden.
 */
class CheckpointsModel(
    val path: String,
    private val run: suspend (String) -> CheckpointCommandOutput,
    private val hooks: CheckpointHookControl,
    private val activity: () -> ClaudeActivity? = { null },
    /** Interrumpe a Claude en la sesión del proyecto (Esc en sus paneles). */
    private val stopClaude: (suspend () -> Unit)? = null,
    private val log: (String) -> Unit = {},
    private val sleep: suspend (Long) -> Unit = { delay(it) },
) {
    private val mutableState = MutableStateFlow(CheckpointsState())
    val state: StateFlow<CheckpointsState> = mutableState.asStateFlow()

    /** Árbol actual con el que se listaron los archivos en «Hasta ahora» (para restaurar uno). */
    private var currentTree: String? = null
    private var filesRequest = 0
    private var diffRequest = 0

    private val current: CheckpointsState get() = mutableState.value

    /** Claude está trabajando en el proyecto: no se restaura hasta que pare. */
    val claudeIsWorking: Boolean get() = activity() == ClaudeActivity.WORKING

    /** Se puede ofrecer «Detener a Claude y restaurar». */
    val canStopClaude: Boolean get() = stopClaude != null

    private fun currentRange(): Pair<String, String>? =
        range(current.selectedIndex, current.checkpoints, current.comparison)

    // MARK: Carga

    suspend fun refresh() {
        try {
            val panel = when (val result = CheckpointParser.parseList(output(CheckpointCommands.list(path)))) {
                CheckpointListResult.GitMissing -> CheckpointPanelState.GitMissing
                CheckpointListResult.NotRepository -> CheckpointPanelState.NotRepository
                is CheckpointListResult.Listing -> CheckpointPanelState.Loaded(result.listing)
            }
            mutableState.update { it.copy(panel = panel) }
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (error: Exception) {
            if (current.listing == null) mutableState.update { it.copy(panel = CheckpointPanelState.Failed(error.userMessage)) }
            log("Puntos de restauración: ${error.userMessage}")
            return
        }
        if (current.selected == null) {
            mutableState.update { it.copy(selectedId = null, files = CheckpointFilesState.None) }
            clearFile()
        }
    }

    /** Abre el último turno («Ver lo que cambió en este turno»). */
    suspend fun showLatestTurn() {
        refresh()
        mutableState.update { it.copy(comparison = CheckpointComparison.TURN) }
        select(current.checkpoints.firstOrNull()?.id)
    }

    suspend fun select(id: String?) {
        mutableState.update { it.copy(selectedId = id) }
        clearFile()
        loadFiles()
    }

    suspend fun setComparison(value: CheckpointComparison) {
        if (value == current.comparison) return
        mutableState.update { it.copy(comparison = value) }
        loadFiles()
        current.selectedFile?.let { selectFile(it) }
    }

    private suspend fun loadFiles() {
        val listing = current.listing
        val range = currentRange()
        if (listing == null || range == null) {
            mutableState.update { it.copy(files = CheckpointFilesState.None) }
            return
        }
        val request = ++filesRequest
        mutableState.update { it.copy(files = CheckpointFilesState.Loading) }
        try {
            val text = output(CheckpointCommands.files(listing.root, range.first, range.second))
            val changes = CheckpointParser.parseFiles(text)
            if (request != filesRequest) return
            currentTree = if (range.second == CheckpointCommands.WORKTREE) CheckpointParser.parseTrees(text)?.second else null
            mutableState.update { it.copy(files = CheckpointFilesState.Loaded(changes)) }
            val selectedFile = current.selectedFile
            if (selectedFile != null && changes.none { it.path == selectedFile }) clearFile()
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (error: Exception) {
            if (request == filesRequest) mutableState.update { it.copy(files = CheckpointFilesState.Failed(error.userMessage)) }
        }
    }

    suspend fun selectFile(path: String?) {
        mutableState.update { it.copy(selectedFile = path, diff = CheckpointDiffState.None) }
        val listing = current.listing
        val range = currentRange()
        if (path == null || listing == null || range == null) return
        val request = ++diffRequest
        mutableState.update { it.copy(diff = CheckpointDiffState.Loading) }
        try {
            val text = output(CheckpointCommands.diff(listing.root, range.first, range.second, path))
            // Las líneas de un diff empiezan por « », «+», «-», «@»…: nunca por un marcador.
            CheckpointParser.throwIfFailed(text)
            if (request != diffRequest) return
            val truncated = text.toByteArray(Charsets.UTF_8).size > GitCommands.DIFF_BYTE_LIMIT
            mutableState.update { it.copy(diff = CheckpointDiffState.Loaded(GitDiffParser.parse(text, truncated))) }
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (error: Exception) {
            if (request == diffRequest) mutableState.update { it.copy(diff = CheckpointDiffState.Failed(error.userMessage)) }
        }
    }

    private fun clearFile() = mutableState.update { it.copy(selectedFile = null, diff = CheckpointDiffState.None) }

    // MARK: Restaurar

    /**
     * Calcula qué cambiará y deja `pendingRestore` para la confirmación. Sin [force], si la copia
     * del estado actual sería costosa, deja `pendingHeavy` y no la hace.
     */
    suspend fun prepareRestore(checkpoint: Checkpoint, force: Boolean = false) {
        val listing = current.listing
        if (current.operation != null || listing == null) return
        mutableState.update { it.copy(pendingHeavy = null, operation = CheckpointOperation.Preview) }
        try {
            val command = CheckpointCommands.preview(listing.root, checkpoint.commit, force)
            when (val result = CheckpointParser.parsePreview(output(command), checkpoint)) {
                is CheckpointPreviewResult.Heavy ->
                    mutableState.update { it.copy(pendingHeavy = CheckpointHeavyPreview(checkpoint, result.reason)) }
                is CheckpointPreviewResult.Ready -> if (result.preview.isEmpty && result.preview.issues.isEmpty()) {
                    mutableState.update { it.copy(notice = CheckpointTexts.NOTHING_TO_RESTORE) }
                } else {
                    mutableState.update { it.copy(pendingRestore = result.preview) }
                }
            }
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (error: Exception) {
            report(error, "Vista previa de la restauración")
        } finally {
            mutableState.update { it.copy(operation = null) }
        }
    }

    fun cancelHeavy() = mutableState.update { it.copy(pendingHeavy = null) }

    fun cancelRestore() = mutableState.update { it.copy(pendingRestore = null) }

    /**
     * Restaura el punto confirmado (nunca con Claude trabajando). Si los archivos cambiaron desde
     * la vista previa, no toca nada y la vuelve a calcular.
     */
    suspend fun confirmRestore() {
        val preview = current.pendingRestore ?: return
        val listing = current.listing ?: return
        if (!preview.canRestore) return
        if (claudeIsWorking) {
            mutableState.update { it.copy(errorMessage = CheckpointTexts.WORKING_WARNING) }
            return
        }
        mutableState.update { it.copy(pendingRestore = null) }
        val command = CheckpointCommands.restore(listing.root, preview.checkpoint.commit, preview.currentTree, null)
        if (perform(CheckpointOperation.Restore, command) == CheckpointRestoreOutcome.Changed) {
            mutableState.update { it.copy(errorMessage = CheckpointTexts.CHANGED_DURING_REVIEW) }
            prepareRestore(preview.checkpoint)
        }
    }

    /**
     * Deja un archivo como estaba en el punto elegido, solo en «Hasta ahora» (lo que se ve es lo que
     * se hace) y si nada cambió desde que se listó.
     */
    suspend fun restoreFile(path: String) {
        val listing = current.listing ?: return
        val checkpoint = current.selected ?: return
        if (!current.canRestoreFile) return
        if (claudeIsWorking) {
            mutableState.update { it.copy(errorMessage = CheckpointTexts.WORKING_WARNING) }
            return
        }
        val command = CheckpointCommands.restore(listing.root, checkpoint.commit, currentTree, path)
        if (perform(CheckpointOperation.RestoreFile(path), command) == CheckpointRestoreOutcome.Changed) {
            mutableState.update { it.copy(errorMessage = CheckpointTexts.FILE_CHANGED_SINCE_LISTING) }
        }
    }

    /** «Detener a Claude y restaurar»: lo interrumpe, espera a que pare y restaura. */
    suspend fun stopClaudeAndRestore(file: String? = null) {
        if (!stopClaudeAndWait()) return
        if (file != null) restoreFile(file) else confirmRestore()
    }

    private suspend fun stopClaudeAndWait(): Boolean {
        val stop = stopClaude ?: return !claudeIsWorking
        try {
            stop()
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (error: Exception) {
            report(error, "Detener a Claude")
            return false
        }
        repeat(STOP_TIMEOUT_SECONDS) {
            if (!claudeIsWorking) return true
            sleep(1_000)
        }
        if (claudeIsWorking) {
            mutableState.update { it.copy(errorMessage = CheckpointTexts.STILL_WORKING) }
            return false
        }
        return true
    }

    private suspend fun perform(op: CheckpointOperation, command: String): CheckpointRestoreOutcome? {
        if (current.operation != null) return null
        mutableState.update { it.copy(operation = op) }
        var outcome: CheckpointRestoreOutcome? = null
        try {
            outcome = CheckpointParser.parseRestore(output(command)).also { announce(it, op) }
        } catch (cancel: CancellationException) {
            mutableState.update { it.copy(operation = null) }
            throw cancel
        } catch (error: Exception) {
            report(error, "Restaurar")
        }
        mutableState.update { it.copy(operation = null) }
        reload()
        return outcome
    }

    private fun announce(outcome: CheckpointRestoreOutcome, op: CheckpointOperation) {
        val update: (CheckpointsState) -> CheckpointsState = when (outcome) {
            is CheckpointRestoreOutcome.Done -> { state ->
                val notice = (op as? CheckpointOperation.RestoreFile)?.let { CheckpointTexts.fileRestored(it.path) }
                    ?: CheckpointTexts.RESTORED
                state.copy(notice = notice, lastBackup = outcome.backup ?: state.lastBackup)
            }
            is CheckpointRestoreOutcome.Partial -> { state ->
                val withBackup = state.copy(lastBackup = outcome.backup ?: state.lastBackup)
                if (outcome.skipped.any { it.isConflict }) {
                    withBackup.copy(errorMessage = CheckpointTexts.partialMessage(outcome.skipped))
                } else {
                    withBackup.copy(notice = CheckpointTexts.RESTORED_PARTIAL_IGNORED)
                }
            }
            is CheckpointRestoreOutcome.Conflict -> { state -> state.copy(errorMessage = CheckpointTexts.conflictMessage(outcome.issues)) }
            is CheckpointRestoreOutcome.Nothing -> { state -> state.copy(notice = outcome.reason) }
            CheckpointRestoreOutcome.Changed -> { state -> state }
        }
        mutableState.update(update)
    }

    // MARK: Ajustes y otras acciones

    /**
     * Activa la captura en el proyecto (instala el hook en el servidor si hace falta) o la
     * desactiva, borrando sus puntos.
     */
    suspend fun setEnabled(enabled: Boolean) {
        val listing = current.listing ?: return
        performSettings(if (enabled) "Activar puntos de restauración" else "Desactivar puntos de restauración") {
            if (enabled && !hooks.isInstalled()) hooks.install()
            val root = listing.root
            expectOk(if (enabled) CheckpointCommands.enable(root) else CheckpointCommands.disable(root))
        }
    }

    suspend fun setStoresPrompts(enabled: Boolean) {
        val listing = current.listing ?: return
        performSettings("Guardar extractos") { expectOk(CheckpointCommands.storePrompts(listing.root, enabled)) }
    }

    /** Borra todos los puntos del proyecto (sigue activado). */
    suspend fun purgeAll() {
        val listing = current.listing ?: return
        performSettings("Borrar puntos") {
            expectOk(CheckpointCommands.purge(listing.root))
            mutableState.update { it.copy(notice = CheckpointTexts.PURGED, lastBackup = null) }
        }
    }

    /** Desactiva el proyecto y quita el hook y su script del servidor. */
    suspend fun removeFromServer() {
        val listing = current.listing ?: return
        performSettings("Quitar del servidor") {
            expectOk(CheckpointCommands.disable(listing.root))
            hooks.uninstall()
            mutableState.update { it.copy(notice = CheckpointTexts.HOOK_REMOVED, lastBackup = null) }
        }
    }

    suspend fun createSnapshot() {
        val listing = current.listing
        if (current.operation != null || listing == null) return
        mutableState.update { it.copy(operation = CheckpointOperation.Snapshot) }
        try {
            val created = CheckpointParser.parseSnapshot(output(CheckpointCommands.snapshot(listing.root, CheckpointTexts.SNAPSHOT_LABEL)))
            val notice = if (created == null) CheckpointTexts.NO_CHANGES_SINCE_LAST else CheckpointTexts.SNAPSHOT_CREATED
            mutableState.update { it.copy(notice = notice) }
        } catch (cancel: CancellationException) {
            mutableState.update { it.copy(operation = null) }
            throw cancel
        } catch (error: Exception) {
            report(error, "Crear punto")
        }
        mutableState.update { it.copy(operation = null) }
        reload()
    }

    private suspend fun performSettings(context: String, body: suspend () -> Unit) {
        if (current.operation != null) return
        mutableState.update { it.copy(operation = CheckpointOperation.Settings) }
        try {
            body()
        } catch (cancel: CancellationException) {
            mutableState.update { it.copy(operation = null) }
            throw cancel
        } catch (error: Exception) {
            report(error, context)
        }
        mutableState.update { it.copy(operation = null, selectedId = null) }
        refresh()
    }

    private suspend fun expectOk(command: String) {
        val text = output(command)
        CheckpointParser.throwIfFailed(text)
        if (!text.contains("ARGOS_CP_OK")) throw CheckpointException.UnexpectedOutput("")
    }

    private suspend fun reload() {
        refresh()
        loadFiles()
        current.selectedFile?.let { selectFile(it) }
    }

    fun noticeShown() = mutableState.update { it.copy(notice = null) }

    fun errorShown() = mutableState.update { it.copy(errorMessage = null) }

    // MARK: Utilidades

    /** Ejecuta y devuelve stdout; los marcadores de error los interpreta el parser. */
    private suspend fun output(command: String): String {
        val result = run(command)
        if (result.exitCode != 0 && !result.stdout.contains("ARGOS_CP_")) {
            throw CheckpointException.Failed(CheckpointTexts.exitDetail(result.stderr, result.exitCode))
        }
        return result.stdout
    }

    private fun report(error: Exception, context: String) {
        mutableState.update { it.copy(errorMessage = error.userMessage) }
        log("$context: ${error.userMessage}")
    }

    companion object {
        /** Plazo para que Claude deje de trabajar tras interrumpirlo. */
        const val STOP_TIMEOUT_SECONDS = 20

        /** Rango comparado (de, a) para el punto [index] de [checkpoints] (más reciente primero). */
        fun range(index: Int, checkpoints: List<Checkpoint>, comparison: CheckpointComparison): Pair<String, String>? {
            if (index !in checkpoints.indices) return null
            val from = checkpoints[index].commit
            if (comparison != CheckpointComparison.TURN || index == 0) return from to CheckpointCommands.WORKTREE
            return from to checkpoints[index - 1].commit
        }
    }
}
