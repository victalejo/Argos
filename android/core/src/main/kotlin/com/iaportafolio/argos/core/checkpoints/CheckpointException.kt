package com.iaportafolio.argos.core.checkpoints

/**
 * Errores de los puntos de restauración (port de `CheckpointError` de `Checkpoint.swift`), con el
 * mismo mensaje accionable que Apple en `message`.
 */
sealed class CheckpointException(message: String) : Exception(message) {

    data class Busy(val operation: String) : CheckpointException(
        "Hay una operación de git a medias (${describe(operation)}). Termínala o cancélala en el terminal antes de restaurar.",
    )

    class BadReference : CheckpointException("Ese punto de restauración ya no existe en el servidor. Recarga la lista.") {
        override fun equals(other: Any?): Boolean = other is BadReference
        override fun hashCode(): Int = javaClass.hashCode()
    }

    data class Failed(val detail: String) : CheckpointException("No se pudo completar en el servidor: $detail.")

    data class UnexpectedOutput(val detail: String) : CheckpointException(
        detail.ifEmpty { "El servidor no respondió como se esperaba. Vuelve a intentarlo." },
    )

    class Unavailable : CheckpointException("Los puntos de restauración no están disponibles en esta conexión.") {
        override fun equals(other: Any?): Boolean = other is Unavailable
        override fun hashCode(): Int = javaClass.hashCode()
    }

    /** Al punto le faltan objetos. */
    class Damaged : CheckpointException(
        "A este punto le faltan datos (git los borró antes de guardarlos aparte). No se puede restaurar.",
    ) {
        override fun equals(other: Any?): Boolean = other is Damaged
        override fun hashCode(): Int = javaClass.hashCode()
    }

    /** git del servidor anterior a 2.20. */
    class GitTooOld : CheckpointException("Los puntos de restauración necesitan git 2.20 o posterior en el servidor.") {
        override fun equals(other: Any?): Boolean = other is GitTooOld
        override fun hashCode(): Int = javaClass.hashCode()
    }

    /** Comparar con el estado actual costaría mucho. */
    data class Heavy(val reason: String) : CheckpointException(
        "Comparar con el estado actual costaría mucho ($reason). Compara entre puntos o ignora esos archivos en git.",
    )

    /** El comando no cabe en un argumento del servidor. */
    data class TooLong(val bytes: Int) : CheckpointException(
        "El comando para el servidor es demasiado largo ($bytes bytes). Vuelve a intentarlo con menos archivos.",
    )

    companion object {
        fun describe(operation: String): String = when (operation) {
            "rebase-merge", "rebase-apply" -> "rebase"
            "MERGE_HEAD" -> "merge"
            "CHERRY_PICK_HEAD" -> "cherry-pick"
            "REVERT_HEAD" -> "revert"
            "BISECT_LOG" -> "bisect"
            else -> operation
        }
    }
}
