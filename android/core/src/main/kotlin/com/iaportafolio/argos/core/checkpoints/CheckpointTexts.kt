package com.iaportafolio.argos.core.checkpoints

/**
 * Textos de los puntos de restauración comunes a todas las plataformas (port de
 * `ArgosCore/Git/CheckpointTexts.swift` y de los avisos de `CheckpointsModel.swift`), en español
 * como el resto de mensajes de `core`. Los rótulos de la interfaz van en `strings.xml` de la app.
 */
object CheckpointTexts {

    /** Rutas que se enumeran en la confirmación por sección (el resto, «y N más»). */
    const val MAX_LISTED_PATHS = 200

    const val NO_MESSAGE = "(sin mensaje)"

    const val RESTORE_FOOTNOTE = "Antes se guarda un punto con el estado actual, así que se puede deshacer. " +
        "Los archivos ignorados por git (.env, node_modules…) y los repositorios anidados nunca se tocan, " +
        "y la rama y los commits no se mueven."

    const val RESTORE_FILE_MESSAGE = "Queda como se ve en «Hasta ahora»: como estaba en este punto, o se borra si " +
        "entonces no existía. Antes se guarda un punto con el estado actual."

    const val RESTORE_FILE_ONLY_SINCE_THEN =
        "Para restaurar un archivo, compara «Hasta ahora»: es exactamente lo que se deshará."

    const val WORKING_WARNING = "Claude está trabajando en este proyecto: no se restaura mientras pueda seguir " +
        "cambiando archivos. Espera a que termine o detenlo."

    const val STOP_AND_RESTORE = "Detener a Claude y restaurar"

    const val ENABLE_FOOTNOTE = "Guarda una instantánea del proyecto cada vez que envías un mensaje a Claude Code, " +
        "en una carpeta privada dentro de .git que no viaja con push ni con «Enviar al Mac». Al activarlo por " +
        "primera vez se instala un hook en ~/.claude/settings.json del servidor."

    const val PROMPTS_FOOTNOTE = "Si está desactivado, cada punto se etiqueta solo con su número de turno y la fecha."

    // Avisos del modelo
    const val NOTHING_TO_RESTORE = "Los archivos ya están como en ese punto: no hay nada que restaurar."
    const val CHANGED_DURING_REVIEW = "Los archivos cambiaron mientras revisabas la lista (¿sigue trabajando Claude?). " +
        "No se tocó nada: revisa la nueva lista."
    const val FILE_CHANGED_SINCE_LISTING =
        "Los archivos cambiaron desde que los miraste: revisa el diff y vuelve a intentarlo."
    const val STILL_WORKING =
        "Claude sigue trabajando. Espera a que termine o detenlo en su terminal y vuelve a intentarlo."
    const val RESTORED = "Restaurado. Si te arrepientes, restaura el punto «Antes de restaurar…»."
    const val RESTORED_PARTIAL_IGNORED =
        "Restaurado, salvo archivos que git ignora o repositorios anidados, que nunca se tocan."
    const val PURGED = "Se borraron todos los puntos de este proyecto."
    const val HOOK_REMOVED = "Hook de captura quitado del servidor. Los demás proyectos dejan de guardar puntos."
    const val NO_CHANGES_SINCE_LAST = "No hay cambios desde el último punto."
    const val SNAPSHOT_CREATED = "Punto de restauración creado."
    const val SNAPSHOT_LABEL = "Punto creado a mano"
    const val SCRIPT_NOT_REMOVED = "no se pudo borrar el script de los puntos"
    const val INTERRUPT_FAILED = "no se pudo interrumpir a Claude en tmux"

    fun fileRestored(path: String): String =
        "«${path.substringAfterLast('/')}» restaurado. Antes se guardó un punto con el estado anterior."

    fun restoreFileTitle(path: String): String = "¿Restaurar «${path.substringAfterLast('/')}» como estaba en este punto?"

    fun emptyDescription(listing: CheckpointListing): String = if (!listing.isEnabled) {
        "Están desactivados en este proyecto. Actívalos para guardar un punto cada vez que envíes un mensaje a " +
            "Claude Code y poder deshacer un turno."
    } else {
        "Se crean solos cada vez que envías un mensaje a Claude Code en este proyecto. También puedes crear uno ahora."
    }

    /** Aviso de la lista (omisiones recientes), o `null`. */
    fun warning(listing: CheckpointListing): String? {
        val skip = listing.skips.lastOrNull() ?: return null
        val newest = listing.checkpoints.firstOrNull()
        if (newest != null && skip.epochSeconds < newest.epochSeconds) return null
        return "El último mensaje no se guardó: ${skip.reason}."
    }

    /** Omisiones dentro de un turno (entre dos puntos). */
    fun skipsText(skips: List<CheckpointSkip>): String? {
        val last = skips.lastOrNull() ?: return null
        val count = if (skips.size == 1) "1 mensaje no se guardó" else "${skips.size} mensajes no se guardaron"
        return "En este turno $count (${last.reason}): el diff puede incluir varios mensajes."
    }

    fun conflictMessage(issues: List<CheckpointIssue>): String {
        val listed = issues.take(5).joinToString("; ") { "«${it.path}» ${it.explanation}" }
        val more = if (issues.size > 5) " y ${issues.size - 5} más" else ""
        return "No se restauró nada para no perder datos: $listed$more. Muévelos o resuélvelos a mano y vuelve a intentarlo."
    }

    fun partialMessage(skipped: List<CheckpointIssue>): String {
        val listed = skipped.filter { it.isConflict }.take(5).joinToString("; ") { "«${it.path}» ${it.explanation}" }
        return "Restaurado en parte. No se tocaron: $listed. La copia previa tiene el estado anterior."
    }

    fun heavyMessage(reason: String): String =
        "Para poder deshacer la restauración hay que guardar antes el estado actual, y eso costará ($reason). " +
            "Puede tardar y ocupar espacio en el servidor."

    fun filesCount(count: Int): String = if (count == 1) "1 archivo" else "$count archivos"

    fun commitsWarning(preview: CheckpointRestorePreview): String? {
        if (preview.commitsSince <= 0) return null
        val commits = if (preview.commitsSince == 1) "se hizo 1 commit" else "se hicieron ${preview.commitsSince} commits"
        return "Desde este punto $commits. La rama no se moverá: solo cambian los archivos."
    }

    /** Detalle de un fallo sin marcador: el final del stderr o el código de salida. */
    fun exitDetail(stderr: String, exitCode: Int): String {
        val detail = stderr.trim()
        return if (detail.isEmpty()) "código $exitCode" else detail.takeLast(300)
    }
}
