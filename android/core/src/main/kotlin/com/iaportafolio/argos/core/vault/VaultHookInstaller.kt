package com.iaportafolio.argos.core.vault

import com.iaportafolio.argos.core.agent.stringOrNull
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Hooks de la bóveda en `~/.claude/settings.json` (port de `VaultHookInstaller.swift`), con
 * marcador propio: no tocan los del indicador ni los de los puntos de restauración, y estos
 * no tocan los de la bóveda. Golden `hooks-with-vault`.
 */
object VaultHookInstaller {
    const val MARKER = "argos-vault"
    const val TOOL_MATCHER = "Bash|Read|Edit|Write|MultiEdit|NotebookEdit|Grep|Glob"
    const val TIMEOUT_SECONDS = 10

    private data class Entry(val event: String, val matcher: String?, val mode: String)

    private val entries = listOf(
        Entry("PreToolUse", TOOL_MATCHER, "hook"),
        Entry("SessionStart", null, "context"),
    )

    fun command(mode: String): String =
        "f=\"\$HOME/${VaultScript.INSTALLED_RELATIVE_PATH}\"; [ -x \"\$f\" ] || exit 0; \"\$f\" $mode; exit 0 # $MARKER"

    fun isInstalled(settings: JsonObject): Boolean {
        val hooks = settings["hooks"] as? JsonObject ?: JsonObject(emptyMap())
        return entries.all { entry ->
            groups(hooks[entry.event]).any { group ->
                group["matcher"].stringOrNull == entry.matcher &&
                    handlers(group).any { it["command"].stringOrNull == command(entry.mode) }
            }
        }
    }

    fun hasAny(settings: JsonObject): Boolean {
        val hooks = settings["hooks"] as? JsonObject ?: return false
        return hooks.values.any { value -> groups(value).any { group -> handlers(group).any(::isOurs) } }
    }

    fun installing(settings: JsonObject): JsonObject {
        val result = removing(settings)
        val initial = result["hooks"] as? JsonObject ?: JsonObject(emptyMap())
        val hooks = entries.fold(initial) { current, entry ->
            val handler = JsonObject(
                mapOf(
                    "type" to JsonPrimitive("command"),
                    "command" to JsonPrimitive(command(entry.mode)),
                    "timeout" to JsonPrimitive(TIMEOUT_SECONDS),
                ),
            )
            val group = JsonObject(
                listOfNotNull("hooks" to JsonArray(listOf(handler)), entry.matcher?.let { "matcher" to JsonPrimitive(it) }).toMap(),
            )
            JsonObject(current + (entry.event to JsonArray(groups(current[entry.event]) + group)))
        }
        return JsonObject(result + ("hooks" to hooks))
    }

    fun removing(settings: JsonObject): JsonObject {
        val hooks = settings["hooks"] as? JsonObject ?: return settings
        val cleaned = hooks.entries.mapNotNull { (event, value) ->
            val eventGroups = groupsOrNull(value) ?: return@mapNotNull event to value
            val kept = eventGroups.mapNotNull(::withoutOurs)
            if (kept.isEmpty()) null else event to JsonArray(kept)
        }.toMap()
        return if (cleaned.isEmpty()) JsonObject(settings - "hooks") else JsonObject(settings + ("hooks" to JsonObject(cleaned)))
    }

    private fun withoutOurs(group: JsonObject): JsonObject? {
        val original = handlers(group)
        val kept = original.filterNot(::isOurs)
        return when {
            kept.size == original.size -> group
            kept.isEmpty() -> null
            else -> JsonObject(group + ("hooks" to JsonArray(kept)))
        }
    }

    private fun groupsOrNull(value: JsonElement?): List<JsonObject>? {
        val array = value as? JsonArray ?: return null
        return array.map { it as? JsonObject ?: return null }
    }

    private fun groups(value: JsonElement?): List<JsonObject> = groupsOrNull(value) ?: emptyList()

    private fun handlers(group: JsonObject): List<JsonObject> = groups(group["hooks"])

    private fun isOurs(handler: JsonObject): Boolean = handler["command"].stringOrNull?.endsWith("# $MARKER") ?: false
}
