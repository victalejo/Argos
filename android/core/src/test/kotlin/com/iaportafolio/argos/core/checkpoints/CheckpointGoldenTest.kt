package com.iaportafolio.argos.core.checkpoints

import com.iaportafolio.argos.core.status.CheckpointHookInstaller
import com.iaportafolio.argos.core.status.ClaudeHookInstaller
import kotlinx.serialization.json.JsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull

/**
 * Paridad BYTE A BYTE con Swift (`ArgosTests/GoldenCatalog+Checkpoints.swift`, mismas entradas): el
 * script que se sube al servidor, el comando del hook, el settings.json con y sin él y los comandos.
 */
class CheckpointGoldenTest {

    private fun golden(name: String): String =
        assertNotNull(javaClass.getResource("/swift-golden/$name.txt"), "falta $name").readText(Charsets.UTF_8)

    private fun assertGolden(name: String, actual: String) = assertEquals(golden(name), actual, "difiere de Swift: $name")

    private val root = "/home/u/mi repo's"

    @Test
    fun `script y hook idénticos a Swift`() {
        assertGolden("checkpoint-script", CheckpointScript.source)
        assertGolden("checkpoint-hook", CheckpointHookInstaller.COMMAND)
    }

    @Test
    fun `settings json con y sin el hook de puntos idénticos a Swift`() {
        val status = ClaudeHookInstaller.installing(JsonObject(emptyMap()))
        val withCheckpoint = CheckpointHookInstaller.installing(status)
        assertGolden("hooks-with-checkpoint", ClaudeHookInstaller.serialize(withCheckpoint))
        assertGolden("hooks-checkpoint-removed", ClaudeHookInstaller.serialize(CheckpointHookInstaller.removing(withCheckpoint)))
    }

    @Test
    fun `comandos idénticos a Swift`() {
        assertGolden("checkpoint-list", CheckpointCommands.list(root))
        assertGolden("checkpoint-files", CheckpointCommands.files(root, "abc123", CheckpointCommands.WORKTREE))
        assertGolden("checkpoint-preview", CheckpointCommands.preview(root, "abc123", force = false))
        assertGolden("checkpoint-restore", CheckpointCommands.restore(root, "abc123", "def456", null))
        assertGolden("checkpoint-restore-file", CheckpointCommands.restore(root, "abc123", "def456", "src/a b'.swift"))
        assertGolden("checkpoint-enable", CheckpointCommands.enable(root))
        assertGolden("checkpoint-disable", CheckpointCommands.disable(root))
    }

    @Test
    fun `la instalación normal del indicador no cambia y los marcadores no se pisan`() {
        assertGolden("hooks-empty", ClaudeHookInstaller.serialize(ClaudeHookInstaller.installing(JsonObject(emptyMap()))))
        assertFalse(golden("hooks-empty").contains(CheckpointHookInstaller.MARKER))
        assertFalse(CheckpointHookInstaller.COMMAND.contains(ClaudeHookInstaller.MARKER))
    }

    @Test
    fun `los comandos caben en un argumento del servidor`() {
        CheckpointCommands.checkLength(CheckpointCommands.restore(root, "abc123", "def456", "src/a b'.swift"))
    }
}
