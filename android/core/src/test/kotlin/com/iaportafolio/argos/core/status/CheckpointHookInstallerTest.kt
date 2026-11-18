package com.iaportafolio.argos.core.status

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** Paridad con `CheckpointHookInstallerTests` (`CheckpointsModelTests.swift`). */
class CheckpointHookInstallerTest {

    private val empty = JsonObject(emptyMap())

    private fun commands(settings: JsonObject, event: String): List<String> {
        val groups = (settings["hooks"] as? JsonObject)?.get(event) as? JsonArray ?: return emptyList()
        return groups.flatMap { group ->
            (group.jsonObject["hooks"] as? JsonArray).orEmpty().mapNotNull { it.jsonObject["command"]?.jsonPrimitive?.content }
        }
    }

    @Test
    fun `el hook de captura se instala aparte y el indicador no lo toca al reinstalar ni al quitar`() {
        val status = ClaudeHookInstaller.installing(empty)
        val both = CheckpointHookInstaller.installing(status)
        assertTrue(CheckpointHookInstaller.isInstalled(both))
        assertTrue(ClaudeHookInstaller.isInstalled(both))
        assertTrue(CheckpointHookInstaller.COMMAND in commands(both, "UserPromptSubmit"))
        assertTrue(CheckpointHookInstaller.isInstalled(ClaudeHookInstaller.installing(both)))
        assertTrue(CheckpointHookInstaller.isInstalled(ClaudeHookInstaller.removing(both)))
        val removed = CheckpointHookInstaller.removing(both)
        assertEquals(ClaudeHookInstaller.serialize(status), ClaudeHookInstaller.serialize(removed))
        assertFalse(CheckpointHookInstaller.hasAny(status))
        assertTrue(CheckpointHookInstaller.hasAny(both))
    }

    @Test
    fun `convive con hooks ajenos e instalar dos veces no duplica`() {
        val existing = ClaudeHookInstaller.parseSettings(
            """{"env":{"K":"v"},"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"python3 mio.py"}]}]}}""",
        )
        val once = CheckpointHookInstaller.installing(existing)
        val twice = CheckpointHookInstaller.installing(once)
        assertEquals(ClaudeHookInstaller.serialize(once), ClaudeHookInstaller.serialize(twice))
        assertEquals(listOf("python3 mio.py", CheckpointHookInstaller.COMMAND), commands(once, "UserPromptSubmit"))
        val removed = CheckpointHookInstaller.removing(once)
        assertEquals(listOf("python3 mio.py"), commands(removed, "UserPromptSubmit"))
        assertEquals("v", removed["env"]?.jsonObject?.get("K")?.jsonPrimitive?.content)
    }

    @Test
    fun `una versión antigua cuenta como instalada para actualizar pero no como actual`() {
        val old = ClaudeHookInstaller.parseSettings(
            """{"hooks":{"UserPromptSubmit":[{"hooks":[{"type":"command","command":"sh viejo.sh # argos-checkpoint"}]}]}}""",
        )
        assertTrue(CheckpointHookInstaller.hasAny(old))
        assertFalse(CheckpointHookInstaller.isInstalled(old))
        val upgraded = CheckpointHookInstaller.installing(old)
        assertEquals(listOf(CheckpointHookInstaller.COMMAND), commands(upgraded, "UserPromptSubmit"))
    }

    @Test
    fun `sin hooks, forma ajena y matcher`() {
        assertEquals(empty, CheckpointHookInstaller.removing(empty))
        val foreign = ClaudeHookInstaller.parseSettings("""{"hooks":{"Stop":"raro"}}""")
        assertEquals(foreign, CheckpointHookInstaller.removing(foreign))
        val withMatcher = ClaudeHookInstaller.parseSettings(
            """{"hooks":{"UserPromptSubmit":[{"matcher":"x","hooks":[{"type":"command","command":${
                kotlinx.serialization.json.JsonPrimitive(CheckpointHookInstaller.COMMAND)
            }}]}]}}""",
        )
        assertFalse(CheckpointHookInstaller.isInstalled(withMatcher), "con matcher no cuenta")
    }
}
