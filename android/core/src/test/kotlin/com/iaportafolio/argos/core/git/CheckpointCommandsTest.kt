package com.iaportafolio.argos.core.git

import com.iaportafolio.argos.core.status.ClaudeHookInstaller
import kotlinx.serialization.json.JsonObject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/** Paridad con Swift: mismas entradas que `GoldenCatalog+Checkpoints.swift`. */
class CheckpointCommandsTest {

    private val root = "/home/u/mi repo's"

    private fun golden(name: String): String =
        assertNotNull(javaClass.getResource("/swift-golden/$name.txt"), "falta $name").readText(Charsets.UTF_8)

    @Test
    fun `el script, el hook y los comandos son los de Swift byte a byte`() {
        assertEquals(golden("checkpoint-script"), CheckpointScript.source)
        assertEquals(golden("checkpoint-hook"), CheckpointHookInstaller.command)
        assertEquals(golden("checkpoint-list"), CheckpointCommands.list(root))
        assertEquals(golden("checkpoint-files"), CheckpointCommands.files(root, "abc123", CheckpointCommands.WORKTREE))
        assertEquals(golden("checkpoint-preview"), CheckpointCommands.preview(root, "abc123", false))
        assertEquals(golden("checkpoint-restore"), CheckpointCommands.restore(root, "abc123", "def456", null))
        assertEquals(golden("checkpoint-restore-file"), CheckpointCommands.restore(root, "abc123", "def456", "src/a b'.swift"))
        assertEquals(golden("checkpoint-marks"), CheckpointCommands.marks(root, "000001-abc123"))
        assertEquals(golden("checkpoint-enable"), CheckpointCommands.enable(root))
        assertEquals(golden("checkpoint-disable"), CheckpointCommands.disable(root))
    }

    @Test
    fun `el hook se instala aparte del indicador y se quita sin tocarlo`() {
        val status = ClaudeHookInstaller.installing(JsonObject(emptyMap()))
        val with = CheckpointHookInstaller.installing(status)
        assertEquals(golden("hooks-with-checkpoint"), ClaudeHookInstaller.serialize(with))
        assertTrue(CheckpointHookInstaller.isInstalled(with) && CheckpointHookInstaller.hasAny(with))
        assertTrue(ClaudeHookInstaller.isInstalled(with))
        val removed = CheckpointHookInstaller.removing(with)
        assertEquals(golden("hooks-checkpoint-removed"), ClaudeHookInstaller.serialize(removed))
        assertFalse(CheckpointHookInstaller.hasAny(removed))
        assertEquals(status, removed)
        // Instalar el indicador no añade el hook de puntos.
        assertFalse(CheckpointHookInstaller.hasAny(status))
    }
}
