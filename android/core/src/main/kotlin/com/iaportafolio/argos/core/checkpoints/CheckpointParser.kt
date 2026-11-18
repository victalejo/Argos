package com.iaportafolio.argos.core.checkpoints

/**
 * Interpretación de la salida de [CheckpointScript] (port de `CheckpointParser` de
 * `CheckpointCommands.swift`). Los marcadores van en líneas propias; lo que imprima el perfil del
 * shell antes se ignora.
 */
object CheckpointParser {

    private const val RECORD_SEPARATOR = '\u001e'
    private const val FIELD_SEPARATOR = '\u001f'
    private const val NUL = '\u0000'

    // MARK: Lista

    fun parseList(output: String): CheckpointListResult {
        val lines = output.split('\n')
        if ("ARGOS_CP_NOGIT" in lines) return CheckpointListResult.GitMissing
        if ("ARGOS_CP_GITOLD" in lines) throw CheckpointException.GitTooOld()
        if ("ARGOS_CP_NOREPO" in lines) return CheckpointListResult.NotRepository
        val start = lines.indexOf("ARGOS_CP_LIST 3")
        if (start < 0) throw CheckpointException.UnexpectedOutput("")
        val metaIndex = (start until lines.size).firstOrNull { lines[it] == "ARGOS_CP_META" }
            ?: throw CheckpointException.UnexpectedOutput("")
        val header = ListHeader.parse(lines.subList(start, metaIndex))
        val meta = lines.subList(metaIndex + 1, lines.size).joinToString("\n")
        val checkpoints = parseRecords(meta, header.counts).map { it.copy(isDamaged = it.commit in header.damaged) }
        return CheckpointListResult.Listing(
            CheckpointListing(
                root = header.root,
                isEnabled = header.enabled,
                storesPrompts = header.prompts,
                usesLfs = header.lfs,
                headCommit = header.head,
                checkpoints = checkpoints,
                skips = header.skips,
                currentSkipReason = header.currentSkip,
            ),
        )
    }

    /** Líneas entre `ARGOS_CP_LIST 3` y `ARGOS_CP_META`. */
    private data class ListHeader(
        val enabled: Boolean = false,
        val prompts: Boolean = false,
        val lfs: Boolean = false,
        val damaged: Set<String> = emptySet(),
        val root: String = "",
        val head: String? = null,
        val skips: List<CheckpointSkip> = emptyList(),
        val currentSkip: String? = null,
        val counts: Map<String, Int> = emptyMap(),
    ) {
        companion object {
            fun parse(lines: List<String>): ListHeader = lines.fold(ListHeader()) { header, line -> header.reading(line) }
        }

        private fun reading(line: String): ListHeader {
            line.valueAfter("ARGOS_CP_STATE ")?.let { return copy(enabled = it == "on") }
            line.valueAfter("ARGOS_CP_PROMPTS ")?.let { return copy(prompts = it == "on") }
            if (line == "ARGOS_CP_LFS") return copy(lfs = true)
            line.valueAfter("ARGOS_CP_DAMAGED ")?.let { return copy(damaged = damaged + it) }
            line.valueAfter("ARGOS_CP_ROOT ")?.let { return copy(root = it) }
            line.valueAfter("ARGOS_CP_HEAD ")?.let { return copy(head = if (it == "-") null else it) }
            line.valueAfter("ARGOS_CP_SKIPLOG ")?.let { value ->
                return parseSkip(value)?.let { copy(skips = skips + it) } ?: this
            }
            line.valueAfter("ARGOS_CP_CURRENT_SKIPPED ")?.let { return copy(currentSkip = it) }
            line.valueAfter("ARGOS_CP_COUNT ")?.let { value ->
                val parts = value.split(' ').filter { it.isNotEmpty() }
                val count = parts.getOrNull(1)?.toIntOrNull()
                if (parts.size == 2 && count != null) return copy(counts = counts + (parts[0] to count))
            }
            return this
        }
    }

    private fun parseSkip(value: String): CheckpointSkip? {
        val parts = value.split(' ', limit = 2)
        if (parts.size != 2 || parts[1].isEmpty()) return null
        val epoch = parseEpoch(parts[0]) ?: return null
        return CheckpointSkip(epoch, parts[1])
    }

    private fun parseEpoch(text: String): Long? = text.toDoubleOrNull()?.takeIf { !it.isNaN() }?.toLong()

    fun parseRecords(text: String, counts: Map<String, Int>): List<Checkpoint> =
        text.split(RECORD_SEPARATOR).filter { it.isNotEmpty() }.mapNotNull { record ->
            val fields = record.trimStart('\n').split(FIELD_SEPARATOR)
            if (fields.size < 5 || !fields[0].startsWith(CheckpointScript.REF_PREFIX)) return@mapNotNull null
            val epoch = parseEpoch(fields[3]) ?: return@mapNotNull null
            val commit = fields[1]
            val message = parseMessage(fields[4])
            val parent = message.head ?: fields[2].split(' ').firstOrNull { it.isNotEmpty() }
            Checkpoint(
                ref = fields[0],
                commit = commit,
                parent = parent,
                epochSeconds = epoch,
                kind = message.kind,
                sessionId = message.session,
                label = message.subject,
                changedFiles = counts[commit],
            )
        }

    /** Asunto (el extracto) y metadatos `Argos-Kind` / `Argos-Session` / `Argos-Head` del mensaje. */
    data class CheckpointMessage(val subject: String, val kind: CheckpointKind, val session: String?, val head: String?)

    fun parseMessage(message: String): CheckpointMessage {
        val lines = message.split('\n')
        var kind = CheckpointKind.UNKNOWN
        var session: String? = null
        var head: String? = null
        for (line in lines.drop(1)) {
            line.valueAfter("Argos-Kind: ")?.let { kind = CheckpointKind.fromRaw(it) }
            line.valueAfter("Argos-Session: ")?.takeIf { it != "-" && it.isNotEmpty() }?.let { session = it }
            line.valueAfter("Argos-Head: ")?.takeIf { it != "-" && it.isNotEmpty() }?.let { head = it }
        }
        return CheckpointMessage(cleanLabel(lines.first()), kind, session, head)
    }

    /** El script recorta por bytes: un carácter multibyte cortado llega como U+FFFD. */
    fun cleanLabel(label: String): String {
        var result = label.trim { it == ' ' || it == '\t' || Character.getType(it) == Character.SPACE_SEPARATOR.toInt() }
        val cut = result.endsWith("...")
        if (cut) result = result.dropLast(3)
        result = result.trimEnd('�')
        return if (cut) "$result…" else result
    }

    // MARK: Archivos, vista previa y restauración

    /** Árboles comparados (`ARGOS_CP_TREES de a`): el segundo es el actual si se pidió `-`. */
    fun parseTrees(output: String): Pair<String, String>? {
        for (line in output.split('\n')) {
            val value = line.valueAfter("ARGOS_CP_TREES ") ?: continue
            val parts = value.split(' ').filter { it.isNotEmpty() }
            if (parts.size == 2) return parts[0] to parts[1]
        }
        return null
    }

    /** `git diff-tree -z --name-status` tras el marcador `ARGOS_CP_FILES`. */
    fun parseFiles(output: String): List<CheckpointFileChange> {
        throwIfFailed(output)
        val marker = "ARGOS_CP_FILES\n"
        val index = output.indexOf(marker)
        if (index < 0) throw CheckpointException.UnexpectedOutput("")
        return parseNameStatus(output.substring(index + marker.length))
    }

    fun parseNameStatus(text: String): List<CheckpointFileChange> {
        val fields = text.split(NUL)
        return (0 until fields.size - 1 step 2).mapNotNull { index ->
            val path = fields[index + 1]
            val kind = kind(fields[index]) ?: return@mapNotNull null
            if (path.isEmpty()) null else CheckpointFileChange(path, kind)
        }
    }

    private fun kind(status: String): CheckpointFileChange.Kind? = when (status.firstOrNull()) {
        'A' -> CheckpointFileChange.Kind.ADDED
        'D' -> CheckpointFileChange.Kind.DELETED
        'M' -> CheckpointFileChange.Kind.MODIFIED
        'T' -> CheckpointFileChange.Kind.TYPE_CHANGED
        else -> null
    }

    /** Vista previa: los cambios van del árbol ACTUAL al del punto. */
    fun parsePreview(output: String, checkpoint: Checkpoint): CheckpointPreviewResult {
        throwIfFailed(output, allowHeavy = true)
        val lines = output.split('\n')
        lines.firstNotNullOfOrNull { it.valueAfter("ARGOS_CP_HEAVY ") }?.let { return CheckpointPreviewResult.Heavy(it) }
        val tree = lines.firstNotNullOfOrNull { it.valueAfter("ARGOS_CP_CURRENT ") }
            ?: throw CheckpointException.UnexpectedOutput("")
        val moved = lines.firstNotNullOfOrNull { it.valueAfter("ARGOS_CP_HEADMOVED ") }?.toIntOrNull() ?: 0
        val changes = parseFiles(output)
        fun paths(vararg kinds: CheckpointFileChange.Kind) = changes.filter { it.kind in kinds }.map { it.path }
        return CheckpointPreviewResult.Ready(
            CheckpointRestorePreview(
                checkpoint = checkpoint,
                currentTree = tree,
                toModify = paths(CheckpointFileChange.Kind.MODIFIED, CheckpointFileChange.Kind.TYPE_CHANGED),
                toDelete = paths(CheckpointFileChange.Kind.DELETED),
                toRecreate = paths(CheckpointFileChange.Kind.ADDED),
                commitsSince = moved,
                issues = parseIssues(output, "ARGOS_CP_CHECK\n"),
            ),
        )
    }

    /** Registros `tipo\0ruta\0` tras [marker], hasta el registro `END`. */
    fun parseIssues(output: String, marker: String): List<CheckpointIssue> {
        val index = output.indexOf(marker)
        if (index < 0) return emptyList()
        val tokens = output.substring(index + marker.length).split(NUL)
        val issues = mutableListOf<CheckpointIssue>()
        var position = 0
        while (position + 1 < tokens.size && tokens[position] != "END") {
            CheckpointIssue.Kind.fromRaw(tokens[position])?.let { issues += CheckpointIssue(it, tokens[position + 1]) }
            position += 2
        }
        return issues
    }

    fun parseRestore(output: String): CheckpointRestoreOutcome {
        throwIfFailed(output)
        val lines = output.split('\n')
        val backup = lines.firstNotNullOfOrNull { line ->
            (line.valueAfter("ARGOS_CP_NEW ") ?: line.valueAfter("ARGOS_CP_SAME "))?.let { firstWord(it) }
        }
        if ("ARGOS_CP_CHANGED" in lines) return CheckpointRestoreOutcome.Changed
        if ("ARGOS_CP_CONFLICT" in lines) {
            return CheckpointRestoreOutcome.Conflict(parseIssues(output, "ARGOS_CP_CONFLICT\n"))
        }
        lines.firstNotNullOfOrNull { it.valueAfter("ARGOS_CP_NOOP ") }?.let {
            return CheckpointRestoreOutcome.Nothing(noopText(it))
        }
        if ("ARGOS_CP_PARTIAL" in lines) {
            return CheckpointRestoreOutcome.Partial(backup, parseIssues(output, "ARGOS_CP_SKIPPED\n"))
        }
        if ("ARGOS_CP_DONE" in lines) return CheckpointRestoreOutcome.Done(backup)
        throw CheckpointException.UnexpectedOutput("")
    }

    fun noopText(reason: String): String {
        CheckpointIssue.Kind.fromRaw(reason)?.let { return "No se tocó: ${it.explanation}." }
        return when (reason) {
            "invalid" -> "No se tocó: la ruta no es válida dentro del repositorio."
            "absent" -> "No había nada que restaurar: el archivo no existe ni existía en ese punto."
            else -> "No se tocó nada ($reason)."
        }
    }

    /** Commit del punto creado a mano (`null` si el árbol era idéntico al último). */
    fun parseSnapshot(output: String): String? {
        throwIfFailed(output)
        val lines = output.split('\n')
        lines.firstNotNullOfOrNull { it.valueAfter("ARGOS_CP_NEW ") }?.let { return firstWord(it) }
        if (lines.any { it.startsWith("ARGOS_CP_SAME ") }) return null
        lines.firstNotNullOfOrNull { it.valueAfter("ARGOS_CP_SKIP ") }?.let { throw CheckpointException.Failed(it) }
        throw CheckpointException.UnexpectedOutput("")
    }

    /** Marcadores de error comunes a todos los modos. */
    fun throwIfFailed(output: String, allowHeavy: Boolean = false) {
        for (line in output.split('\n')) {
            line.valueAfter("ARGOS_CP_BUSY ")?.let { throw CheckpointException.Busy(it) }
            line.valueAfter("ARGOS_CP_HEAVY ")?.let { if (!allowHeavy) throw CheckpointException.Heavy(it) }
            when (line) {
                "ARGOS_CP_BADREF" -> throw CheckpointException.BadReference()
                "ARGOS_CP_DAMAGED" -> throw CheckpointException.Damaged()
                "ARGOS_CP_GITOLD" -> throw CheckpointException.GitTooOld()
            }
            line.valueAfter("ARGOS_CP_FAILED ")?.let { throw CheckpointException.Failed(it) }
            if (line == "ARGOS_CP_NOREPO") throw CheckpointException.UnexpectedOutput("La carpeta ya no es un repositorio git.")
            if (line == "ARGOS_CP_NOGIT") throw CheckpointException.UnexpectedOutput("git no está instalado en el servidor.")
        }
    }

    /** Hasta el primer espacio (`split(separator: " ").first` de Swift). */
    private fun firstWord(text: String): String? = text.split(' ').firstOrNull { it.isNotEmpty() }

    private fun String.valueAfter(prefix: String): String? = if (startsWith(prefix)) substring(prefix.length) else null
}
