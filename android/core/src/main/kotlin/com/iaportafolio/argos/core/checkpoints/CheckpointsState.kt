package com.iaportafolio.argos.core.checkpoints

import com.iaportafolio.argos.core.git.GitFileDiff

/** Lista de puntos del proyecto (port de `CheckpointPanelState`). */
sealed interface CheckpointPanelState {
    data object Loading : CheckpointPanelState
    data object GitMissing : CheckpointPanelState
    data object NotRepository : CheckpointPanelState
    data class Loaded(val listing: CheckpointListing) : CheckpointPanelState
    data class Failed(val message: String) : CheckpointPanelState
}

/** Archivos del punto elegido (port de `CheckpointFilesState`). */
sealed interface CheckpointFilesState {
    data object None : CheckpointFilesState
    data object Loading : CheckpointFilesState
    data class Loaded(val files: List<CheckpointFileChange>) : CheckpointFilesState
    data class Failed(val message: String) : CheckpointFilesState
}

/** Diff del archivo elegido (el `GitDiffState` de Apple). */
sealed interface CheckpointDiffState {
    data object None : CheckpointDiffState
    data object Loading : CheckpointDiffState
    data class Loaded(val diff: GitFileDiff) : CheckpointDiffState
    data class Failed(val message: String) : CheckpointDiffState
}

/** Qué se compara del punto elegido. */
enum class CheckpointComparison(val title: String) {
    /** Hasta el punto siguiente (o hasta ahora, si es el último): lo que se hizo en el turno. */
    TURN("Este turno"),

    /** Hasta el estado actual: lo que se desharía al restaurar. */
    SINCE_THEN("Hasta ahora"),
}

sealed interface CheckpointOperation {
    data object Preview : CheckpointOperation
    data object Restore : CheckpointOperation
    data object Snapshot : CheckpointOperation
    data object Settings : CheckpointOperation
    data class RestoreFile(val path: String) : CheckpointOperation
}

/** Copia costosa pendiente de confirmar antes de la vista previa. */
data class CheckpointHeavyPreview(val checkpoint: Checkpoint, val reason: String)

/** Estado de la pantalla «Puntos de restauración» (lo observable de `CheckpointsModel` de Apple). */
data class CheckpointsState(
    val panel: CheckpointPanelState = CheckpointPanelState.Loading,
    val selectedId: String? = null,
    val comparison: CheckpointComparison = CheckpointComparison.TURN,
    val files: CheckpointFilesState = CheckpointFilesState.None,
    val selectedFile: String? = null,
    val diff: CheckpointDiffState = CheckpointDiffState.None,
    val operation: CheckpointOperation? = null,
    /** Restauración completa pendiente de confirmar (la UI muestra la lista de archivos). */
    val pendingRestore: CheckpointRestorePreview? = null,
    /** La copia previa sería costosa: la UI pregunta antes de hacerla. */
    val pendingHeavy: CheckpointHeavyPreview? = null,
    /** Copia previa de la última restauración hecha desde esta pantalla (para «Deshacer»). */
    val lastBackup: String? = null,
    val notice: String? = null,
    val errorMessage: String? = null,
) {
    val listing: CheckpointListing? get() = (panel as? CheckpointPanelState.Loaded)?.listing
    val checkpoints: List<Checkpoint> get() = listing?.checkpoints.orEmpty()
    val selected: Checkpoint? get() = checkpoints.firstOrNull { it.id == selectedId }
    val selectedIndex: Int get() = checkpoints.indexOfFirst { it.id == selectedId }
    val isEnabled: Boolean get() = listing?.isEnabled ?: false

    /** Solo en «Hasta ahora» lo que se ve (punto → ahora) es lo que hace restaurar un archivo. */
    val canRestoreFile: Boolean get() = comparison == CheckpointComparison.SINCE_THEN && operation == null

    /** Mensajes cuyo punto no se guardó durante el turno elegido. */
    val skipsInSelectedTurn: List<CheckpointSkip>
        get() = listing?.skipsDuringTurnAt(selectedIndex).orEmpty()

    /**
     * Punto con el estado de antes de la última restauración: la copia previa que devolvió (si se
     * restauró desde aquí) o, si no, el más reciente cuando es un «Antes de restaurar…».
     */
    val undoTarget: Checkpoint?
        get() = lastBackup?.let { backup -> checkpoints.firstOrNull { it.commit == backup } }
            ?: checkpoints.firstOrNull()?.takeIf { it.kind == CheckpointKind.RESTORE }
}
