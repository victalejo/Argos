package com.iaportafolio.argos.core.checkpoints

import com.iaportafolio.argos.core.ShellQuoting
import com.iaportafolio.argos.core.git.GitCommands

/**
 * Comandos remotos de los puntos de restauración (cadenas puras, port de `CheckpointCommands.swift`).
 * Todos ejecutan el script completo ([CheckpointScript.source]) con `sh -c` y le pasan cada
 * argumento entre comillas simples ([ShellQuoting]): rutas y referencias nunca se interpolan en el
 * script, y las rutas que git usa van con `--literal-pathspecs`. Byte a byte los de Apple.
 */
object CheckpointCommands {

    /** Referencia que el script entiende como «el árbol de trabajo actual». */
    const val WORKTREE = "-"

    /** Bytes máximos de un comando remoto (como `RemoteCommandLimit.maxCommandBytes` de Apple). */
    const val MAX_COMMAND_BYTES = 100_000

    fun invocation(arguments: List<String>): String =
        (listOf("sh -c " + ShellQuoting.singleQuoted(CheckpointScript.source), CheckpointScript.PROCESS_NAME) +
            arguments.map(ShellQuoting::singleQuoted))
            .joinToString(" ")

    fun list(path: String): String = invocation(listOf("list", path))

    /** Archivos que difieren de [from] a [to] (commits, o [WORKTREE]). */
    fun files(root: String, from: String, to: String): String = invocation(listOf("files", root, from, to))

    /** Diff de un archivo de [from] a [to], recortado a [GitCommands.DIFF_BYTE_LIMIT] + 1. */
    fun diff(root: String, from: String, to: String, path: String): String =
        invocation(listOf("diff", root, from, to, path, (GitCommands.DIFF_BYTE_LIMIT + 1).toString()))

    /** [force]: hacer la copia del estado actual aunque sea costosa (tras avisar). */
    fun preview(root: String, commit: String, force: Boolean): String =
        invocation(listOf("preview", root, commit, if (force) "full" else "guard"))

    /**
     * Restaura el punto entero ([path] `null`) o un archivo. [expectedTree]: el árbol que vio la
     * vista previa (si el actual difiere, no toca nada); `null` para no comprobar.
     */
    fun restore(root: String, commit: String, expectedTree: String?, path: String?): String =
        invocation(listOfNotNull("restore", root, commit, expectedTree ?: WORKTREE, path))

    fun snapshot(root: String, label: String): String = invocation(listOf("snapshot", root, label))

    /** Activa la captura en el repositorio (`git config argos.checkpoints true`). */
    fun enable(root: String): String = invocation(listOf("enable", root))

    /** La desactiva y borra todos sus puntos e índices privados. */
    fun disable(root: String): String = invocation(listOf("disable", root))

    /** Borra todos los puntos del repositorio (sigue activado). */
    fun purge(root: String): String = invocation(listOf("purge", root))

    /** Guardar (o no) un extracto de cada mensaje en el punto. */
    fun storePrompts(root: String, enabled: Boolean): String =
        invocation(listOf("prompts", root, if (enabled) "true" else "false"))

    /** Borra el script instalado (al quitar el hook del servidor). */
    fun removeScript(): String = invocation(listOf("remove-script"))

    /** Interrumpe a Claude (Esc) en esos paneles de tmux (como `SessionsViewModel.interruptClaudeCommand`). */
    fun interruptClaude(panes: List<String>): String =
        panes.joinToString(" && ") { "tmux send-keys -t ${ShellQuoting.singleQuoted(it)} Escape" }

    /** Lanza [CheckpointException.TooLong] si [command] no cabe en un argumento. */
    fun checkLength(command: String) {
        val bytes = command.toByteArray(Charsets.UTF_8).size
        if (bytes > MAX_COMMAND_BYTES) throw CheckpointException.TooLong(bytes)
    }
}
