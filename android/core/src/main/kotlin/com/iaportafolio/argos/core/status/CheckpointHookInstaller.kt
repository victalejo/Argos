package com.iaportafolio.argos.core.status

import com.iaportafolio.argos.core.agent.stringOrNull
import com.iaportafolio.argos.core.checkpoints.CheckpointScript
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Hook de los puntos de restauración en `~/.claude/settings.json` (lógica pura, port de
 * `ArgosCore/ClaudeStatus/CheckpointHookInstaller.swift`). Es APARTE de los del indicador
 * ([ClaudeHookInstaller]): lleva su propio marcador, así que instalar, actualizar o quitar el
 * indicador (aquí, en el Mac o en el iPhone, incluidas las versiones publicadas) ni lo añade ni lo
 * toca. Solo se añade cuando el usuario activa los puntos de restauración en un proyecto.
 *
 * Se serializa con [ClaudeHookInstaller.serialize] (mismas claves ordenadas que Apple).
 */
object CheckpointHookInstaller {

    /** Marca del hook. NO contiene [ClaudeHookInstaller.MARKER]. */
    const val MARKER = "argos-checkpoint"
    const val EVENT = "UserPromptSubmit"

    /** Plazo del hook: el script se limita a sí mismo (unos segundos) y Claude lo corta aquí. */
    const val TIMEOUT_SECONDS = 15

    /**
     * Ejecuta el script instalado (si está) sin dejar salir nada por stdout (en `UserPromptSubmit`
     * Claude lo añadiría como contexto) y siempre con éxito (un código 2 bloquearía el mensaje).
     */
    const val COMMAND = "f=\"\$HOME/${CheckpointScript.INSTALLED_RELATIVE_PATH}\"; [ -f \"\$f\" ] && " +
        "sh \"\$f\" hook >/dev/null 2>&1; exit 0 # $MARKER"

    /** ¿Está el hook en su versión actual? */
    fun isInstalled(settings: JsonObject): Boolean =
        groups(hooks(settings)[EVENT]).any { group ->
            group["matcher"] == null && handlers(group).any { it["command"].stringOrNull == COMMAND }
        }

    /** ¿Hay algún hook de puntos (de cualquier versión)? El usuario ya lo activó. */
    fun hasAny(settings: JsonObject): Boolean =
        hooks(settings).values.any { value -> groups(value).any { group -> handlers(group).any(::isOurs) } }

    /** [settings] con el hook (re)instalado; conserva todo lo demás. */
    fun installing(settings: JsonObject): JsonObject {
        val result = removing(settings)
        val current = hooks(result)
        val handler = JsonObject(
            mapOf(
                "type" to JsonPrimitive("command"),
                "command" to JsonPrimitive(COMMAND),
                "timeout" to JsonPrimitive(TIMEOUT_SECONDS),
            ),
        )
        val group = JsonObject(mapOf("hooks" to JsonArray(listOf(handler))))
        val hooks = JsonObject(current + (EVENT to JsonArray(groups(current[EVENT]) + group)))
        return JsonObject(result + ("hooks" to hooks))
    }

    /** [settings] sin el hook de puntos (conserva los del indicador y los del usuario). */
    fun removing(settings: JsonObject): JsonObject {
        val hooks = settings["hooks"] as? JsonObject ?: return settings
        val cleaned = hooks.entries.mapNotNull { (event, value) ->
            val eventGroups = groupsOrNull(value) ?: return@mapNotNull event to value // forma ajena: intacta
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

    private fun hooks(settings: JsonObject): JsonObject = settings["hooks"] as? JsonObject ?: JsonObject(emptyMap())

    /** `value as? [[String: Any]]`: un array cuyos elementos son TODOS objetos. */
    private fun groupsOrNull(value: JsonElement?): List<JsonObject>? {
        val array = value as? JsonArray ?: return null
        return array.map { it as? JsonObject ?: return null }
    }

    private fun groups(value: JsonElement?): List<JsonObject> = groupsOrNull(value) ?: emptyList()

    private fun handlers(group: JsonObject): List<JsonObject> = groups(group["hooks"])

    private fun isOurs(handler: JsonObject): Boolean = handler["command"].stringOrNull?.endsWith("# $MARKER") ?: false
}
