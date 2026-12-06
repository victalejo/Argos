package com.iaportafolio.argos.core.git

import com.iaportafolio.argos.core.ShellQuoting
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** Script de puntos de restauración (port de `CheckpointScript.swift`): recurso copiado del golden `checkpoint-script`. */
object CheckpointScript {
    const val VERSION = 1
    const val INSTALLED_RELATIVE_PATH = ".config/argos/claude-checkpoint-v$VERSION.sh"
    const val PROCESS_NAME = "argos-checkpoint"

    val source: String by lazy {
        checkNotNull(CheckpointScript::class.java.getResource("/argos-checkpoint/claude-checkpoint.sh")) { "falta el recurso claude-checkpoint.sh" }
            .readText(Charsets.UTF_8)
    }
}

/** Comandos remotos de los puntos de restauración (port de `CheckpointCommands.swift`; goldens `checkpoint-*`). */
object CheckpointCommands {
    /** Referencia que el script entiende como «el árbol de trabajo actual». */
    const val WORKTREE = "-"

    private fun invocation(arguments: List<String>): String =
        (listOf("sh -c " + ShellQuoting.singleQuoted(CheckpointScript.source), CheckpointScript.PROCESS_NAME) +
            arguments.map(ShellQuoting::singleQuoted)).joinToString(" ")

    fun list(path: String): String = invocation(listOf("list", path))
    fun files(root: String, from: String, to: String): String = invocation(listOf("files", root, from, to))
    fun diff(root: String, from: String, to: String, path: String): String =
        invocation(listOf("diff", root, from, to, path, (GitCommands.DIFF_BYTE_LIMIT + 1).toString()))

    fun preview(root: String, commit: String, force: Boolean): String =
        invocation(listOf("preview", root, commit, if (force) "full" else "guard"))

    fun restore(root: String, commit: String, expectedTree: String?, path: String?): String =
        invocation(listOf("restore", root, commit, expectedTree ?: WORKTREE) + listOfNotNull(path))

    fun snapshot(root: String, label: String): String = invocation(listOf("snapshot", root, label))
    fun enable(root: String): String = invocation(listOf("enable", root))
    fun disable(root: String): String = invocation(listOf("disable", root))
    fun purge(root: String): String = invocation(listOf("purge", root))
    fun storePrompts(root: String, enabled: Boolean): String = invocation(listOf("prompts", root, enabled.toString()))
    fun marks(root: String, task: String): String = invocation(listOf("marks", root, task))
    fun removeScript(): String = invocation(listOf("remove-script"))
}

/**
 * Hook de los puntos de restauración en `~/.claude/settings.json` (port de
 * `CheckpointHookInstaller.swift`). APARTE del indicador: su propio marcador.
 */
object CheckpointHookInstaller {
    const val MARKER = "argos-checkpoint"
    const val EVENT = "UserPromptSubmit"
    const val TIMEOUT = 15

    val command: String
        get() = "f=\"\$HOME/${CheckpointScript.INSTALLED_RELATIVE_PATH}\"; [ -f \"\$f\" ] && sh \"\$f\" hook >/dev/null 2>&1; exit 0 # $MARKER"

    private fun groups(value: JsonElement?): List<JsonObject>? =
        (value as? JsonArray)?.let { array -> array.map { it as? JsonObject ?: return null } }

    private fun handlers(group: JsonObject): List<JsonObject> = groups(group["hooks"]) ?: emptyList()

    private fun isOurs(handler: JsonObject): Boolean =
        (handler["command"] as? JsonPrimitive)?.takeIf { it.isString }?.content?.endsWith("# $MARKER") ?: false

    fun isInstalled(settings: JsonObject): Boolean {
        val hooks = settings["hooks"] as? JsonObject ?: return false
        return (groups(hooks[EVENT]) ?: emptyList()).any { group ->
            "matcher" !in group && handlers(group).any { (it["command"] as? JsonPrimitive)?.content == command }
        }
    }

    fun hasAny(settings: JsonObject): Boolean {
        val hooks = settings["hooks"] as? JsonObject ?: return false
        return hooks.values.any { value -> groups(value)?.any { group -> handlers(group).any(::isOurs) } == true }
    }

    fun installing(settings: JsonObject): JsonObject {
        val cleaned = removing(settings)
        val hooks = cleaned["hooks"] as? JsonObject ?: JsonObject(emptyMap())
        val handler = JsonObject(
            mapOf("type" to JsonPrimitive("command"), "command" to JsonPrimitive(command), "timeout" to JsonPrimitive(TIMEOUT)),
        )
        val group = JsonObject(mapOf("hooks" to JsonArray(listOf(handler))))
        val existing = groups(hooks[EVENT]) ?: emptyList()
        return JsonObject(cleaned + ("hooks" to JsonObject(hooks + (EVENT to JsonArray(existing + group)))))
    }

    fun removing(settings: JsonObject): JsonObject {
        val hooks = settings["hooks"] as? JsonObject ?: return settings
        val newHooks = hooks.entries.mapNotNull { (name, value) ->
            val eventGroups = groups(value) ?: return@mapNotNull name to value
            val kept = eventGroups.mapNotNull { group ->
                val original = handlers(group)
                val remaining = original.filterNot(::isOurs)
                when {
                    remaining.size == original.size -> group
                    remaining.isEmpty() -> null
                    else -> JsonObject(group + ("hooks" to JsonArray(remaining)))
                }
            }
            if (kept.isEmpty()) null else name to JsonArray(kept)
        }.toMap()
        return if (newHooks.isEmpty()) JsonObject(settings - "hooks") else JsonObject(settings + ("hooks" to JsonObject(newHooks)))
    }
}
