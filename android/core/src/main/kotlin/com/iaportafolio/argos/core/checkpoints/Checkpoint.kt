package com.iaportafolio.argos.core.checkpoints

import com.iaportafolio.argos.core.git.GitChangeKind

/*
 * Puntos de restauración por turno (lógica pura, port de `ArgosCore/Git/Checkpoint.swift`): un
 * punto es un commit suelto en el repositorio aparte `<gitdir>/argos-checkpoints.git`
 * (`refs/checkpoints/<n>`) con el contenido del árbol de trabajo justo cuando el usuario envió un
 * mensaje a Claude. Lo crea [CheckpointScript].
 */

/** Quién creó el punto. */
enum class CheckpointKind(val rawValue: String) {
    /** El hook de Claude, al enviar un mensaje. */
    PROMPT("prompt"),

    /** Copia automática del estado justo antes de restaurar otro punto. */
    RESTORE("restore"),

    /** Creado a mano desde la app. */
    MANUAL("manual"),
    UNKNOWN("unknown"),
    ;

    companion object {
        fun fromRaw(raw: String): CheckpointKind = entries.firstOrNull { it.rawValue == raw } ?: UNKNOWN
    }
}

data class Checkpoint(
    val ref: String,
    val commit: String,
    /**
     * `HEAD` cuando se creó (`null` en un repo sin commits). Va en `Argos-Head:`: los puntos son
     * commits sin padre para no depender de la historia del principal.
     */
    val parent: String?,
    /** Segundos desde 1970. */
    val epochSeconds: Long,
    val kind: CheckpointKind,
    val sessionId: String?,
    /** Extracto del mensaje del usuario (una línea) o descripción del punto. */
    val label: String,
    /** Archivos que cambian hasta el punto siguiente (o hasta ahora, en el más reciente). */
    val changedFiles: Int?,
    /** Le faltan objetos (p. ej. un `gc` del principal antes de sellarlo): no se restaura. */
    val isDamaged: Boolean = false,
) {
    val id: String get() = ref

    val title: String
        get() = when (kind) {
            CheckpointKind.RESTORE -> label
            else -> label.ifEmpty { CheckpointTexts.NO_MESSAGE }
        }
}

data class CheckpointSkip(val epochSeconds: Long, val reason: String)

data class CheckpointListing(
    val root: String,
    /** `git config argos.checkpoints true`: el hook captura en este repositorio. */
    val isEnabled: Boolean,
    /** `git config argos.checkpointsPrompt true`: se guarda un extracto de cada mensaje. */
    val storesPrompts: Boolean,
    /** El repositorio usa Git LFS: no se capturan puntos. */
    val usesLfs: Boolean = false,
    val headCommit: String?,
    /** Del más reciente al más antiguo. */
    val checkpoints: List<Checkpoint>,
    /** Mensajes cuyo punto no se guardó (repo enorme, archivo grande, plazo agotado…). */
    val skips: List<CheckpointSkip>,
    /** Por qué no se pudo comparar con el estado actual (si pasó). */
    val currentSkipReason: String?,
) {
    /** Omisiones durante el turno del punto [index] (hasta el siguiente punto o ahora). */
    fun skipsDuringTurnAt(index: Int): List<CheckpointSkip> {
        if (index !in checkpoints.indices) return emptyList()
        val start = checkpoints[index].epochSeconds
        val end = if (index > 0) checkpoints[index - 1].epochSeconds else Long.MAX_VALUE
        return skips.filter { it.epochSeconds >= start && it.epochSeconds < end }
    }
}

sealed interface CheckpointListResult {
    data object GitMissing : CheckpointListResult
    data object NotRepository : CheckpointListResult
    data class Listing(val listing: CheckpointListing) : CheckpointListResult
}

/** Archivo que difiere entre dos estados (de `from` a `to`). */
data class CheckpointFileChange(val path: String, val kind: Kind) {
    enum class Kind { ADDED, DELETED, MODIFIED, TYPE_CHANGED }

    val id: String get() = path
    val fileName: String get() = path.substringAfterLast('/')
    val directory: String get() = if ('/' in path) path.substringBeforeLast('/') else ""

    /** Para reutilizar los colores y letras del panel «Cambios». */
    val gitKind: GitChangeKind
        get() = when (kind) {
            Kind.ADDED -> GitChangeKind.ADDED
            Kind.DELETED -> GitChangeKind.DELETED
            Kind.MODIFIED -> GitChangeKind.MODIFIED
            Kind.TYPE_CHANGED -> GitChangeKind.TYPE_CHANGED
        }
}

/** Algo que impide escribir una ruta (o que se deja sin tocar) al restaurar. */
data class CheckpointIssue(val kind: Kind, val path: String) {
    enum class Kind(val rawValue: String, val explanation: String) {
        /** Hoy es una carpeta donde el punto tenía un archivo. */
        DIRECTORY_IN_THE_WAY("D", "hoy es una carpeta"),

        /** Hay un repositorio git anidado en el camino. */
        NESTED_REPOSITORY("R", "está dentro de un repositorio git anidado"),

        /** En el camino hay un archivo o enlace que no está en la copia (p. ej. ignorado). */
        BLOCKED_PATH("F", "en su camino hay un archivo o enlace que git ignora"),

        /** Falta el contenido en el punto (objetos borrados). */
        MISSING_CONTENT("M", "falta su contenido en el punto"),

        /** Su contenido en disco no coincide con la copia previa: no se toca nada. */
        CHANGED_ON_DISK("C", "cambió y la copia previa no lo tiene"),

        /** Sus permisos (p. ej. 0600) no se guardan en la copia. */
        PERMISSIONS("P", "tiene permisos restringidos que la copia no guarda"),

        /** No se pudo escribir o borrar al restaurar. */
        WRITE_FAILED("E", "no se pudo escribir o borrar"),

        /** Existe y no está en la copia (p. ej. ignorado por git): no se toca. */
        UNPROTECTED("I", "existe y git lo ignora: no se toca"),

        /** Repositorio anidado: no se toca. */
        NESTED_UNTOUCHED("N", "es un repositorio anidado: no se toca"),
        ;

        companion object {
            fun fromRaw(raw: String): Kind? = entries.firstOrNull { it.rawValue == raw }
        }
    }

    /** Bloquea la restauración entera (el resto solo se salta). */
    val isConflict: Boolean get() = kind != Kind.UNPROTECTED && kind != Kind.NESTED_UNTOUCHED

    val explanation: String get() = kind.explanation
}

/** Qué pasará al restaurar un punto (para la confirmación). */
data class CheckpointRestorePreview(
    val checkpoint: Checkpoint,
    /** Árbol actual visto: si cambia antes de confirmar, la restauración se detiene. */
    val currentTree: String,
    val toModify: List<String>,
    /** Archivos que no existían en el punto (nunca incluye los ignorados por git). */
    val toDelete: List<String>,
    /** Archivos que existían en el punto y ya no. */
    val toRecreate: List<String>,
    /** Commits hechos desde el punto (la rama no se mueve: solo se restauran archivos). */
    val commitsSince: Int,
    /** Rutas con problemas: los conflictos bloquean; las «sin proteger» se saltan. */
    val issues: List<CheckpointIssue>,
) {
    val conflicts: List<CheckpointIssue> get() = issues.filter { it.isConflict }
    val untouched: List<String> get() = issues.filterNot { it.isConflict }.map { it.path }
    val canRestore: Boolean get() = conflicts.isEmpty()
    val isEmpty: Boolean get() = toModify.isEmpty() && toDelete.isEmpty() && toRecreate.isEmpty()

    /** Lo que de verdad se hará: sin lo que se deja como está. */
    val modifies: List<String> get() = toModify.filterNot { it in untouched }
    val deletes: List<String> get() = toDelete.filterNot { it in untouched }
    val recreates: List<String> get() = toRecreate.filterNot { it in untouched }
}

sealed interface CheckpointPreviewResult {
    data class Ready(val preview: CheckpointRestorePreview) : CheckpointPreviewResult

    /** Hacer la copia del estado actual costaría mucho (lo que el hook rechazó): se pregunta. */
    data class Heavy(val reason: String) : CheckpointPreviewResult
}

sealed interface CheckpointRestoreOutcome {
    /** Hecho; [backup] es el punto creado (o reutilizado) con el estado anterior. */
    data class Done(val backup: String?) : CheckpointRestoreOutcome

    /**
     * Se restauró, pero el árbol no quedó idéntico (p. ej. quedan archivos ignorados o alguno
     * cambió durante la restauración y no se tocó).
     */
    data class Partial(val backup: String?, val skipped: List<CheckpointIssue>) : CheckpointRestoreOutcome

    /** Los archivos cambiaron desde la vista previa: no se tocó nada. */
    data object Changed : CheckpointRestoreOutcome

    /** Hay rutas que no se pueden escribir sin perder datos: no se tocó nada. */
    data class Conflict(val issues: List<CheckpointIssue>) : CheckpointRestoreOutcome

    /** No había nada que hacer (ruta no válida, ignorada o ausente). */
    data class Nothing(val reason: String) : CheckpointRestoreOutcome
}

/** Salida cruda de un comando de puntos de restauración. */
data class CheckpointCommandOutput(val stdout: String, val stderr: String, val exitCode: Int)
