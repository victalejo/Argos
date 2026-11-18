package com.iaportafolio.argos.core.checkpoints

import com.iaportafolio.argos.core.status.ClaudeActivity
import kotlinx.coroutines.runBlocking
import java.io.File
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * [CheckpointsModel] de punta a punta con un `sh` local en lugar de SSH (mismos comandos que
 * viajarían al servidor), como `CheckpointsModelTests.swift`.
 */
class CheckpointsModelTest {

    private val repos = mutableListOf<CheckpointTestRepo>()

    @AfterTest
    fun cleanUp() = repos.forEach { it.close() }

    private fun makeRepo(enabled: Boolean = true): CheckpointTestRepo = CheckpointTestRepo(enabled = enabled).also { repo ->
        repos += repo
        repo.write("a.txt", "uno\n")
        repo.git("add -A && git commit -qm inicial")
    }

    private fun model(
        repo: CheckpointTestRepo,
        hooks: FakeCheckpointHooks = FakeCheckpointHooks(),
        activity: () -> ClaudeActivity? = { null },
        stopClaude: (suspend () -> Unit)? = null,
    ) = CheckpointsModel(repo.repo.path, repo.runner, hooks, activity, stopClaude, sleep = {})

    private val CheckpointsModel.value get() = state.value

    @Test
    fun `activar instala el hook la primera vez y escribe argos checkpoints en el repo`() = runBlocking {
        val repo = makeRepo(enabled = false)
        val hooks = FakeCheckpointHooks()
        val model = model(repo, hooks)
        model.refresh()
        assertFalse(model.value.isEnabled)
        model.setEnabled(true)
        assertTrue(model.value.isEnabled)
        assertEquals(1, hooks.installs)
        assertEquals("true\n", repo.git("config --bool argos.checkpoints").stdout)
        model.setEnabled(false)
        assertFalse(model.value.isEnabled)
        model.setEnabled(true)
        assertEquals(1, hooks.installs, "ya estaba instalado")
        model.removeFromServer()
        assertEquals(1, hooks.uninstalls)
        assertFalse(model.value.isEnabled)
        assertEquals(CheckpointTexts.HOOK_REMOVED, model.value.notice)
    }

    @Test
    fun `lista los turnos, el diff de cada turno y deshace hasta un punto con confirmación`() = runBlocking {
        val repo = makeRepo()
        repo.hook(prompt = "Primer turno")
        repo.write("a.txt", "turno 1\n")
        repo.write("nuevo.txt", "creado en el turno 1\n")
        repo.hook(prompt = "Segundo turno")
        repo.write("a.txt", "turno 2\n")

        val model = model(repo)
        model.refresh()
        val checkpoints = model.value.checkpoints
        assertEquals(listOf("Turno 2", "Turno 1"), checkpoints.map { it.title })
        assertEquals(listOf(1, 2), checkpoints.map { it.changedFiles })

        model.select(checkpoints[1].id)
        val files = assertIs<CheckpointFilesState.Loaded>(model.value.files).files
        assertEquals(setOf("a.txt", "nuevo.txt"), files.map { it.path }.toSet())
        model.selectFile("a.txt")
        val diff = assertIs<CheckpointDiffState.Loaded>(model.value.diff).diff
        assertTrue(diff.lines.any { it.text == "turno 1" })
        assertFalse(model.value.canRestoreFile, "en «Este turno» no se restaura un archivo")

        model.setComparison(CheckpointComparison.SINCE_THEN)
        assertTrue(model.value.canRestoreFile)

        model.prepareRestore(checkpoints[1])
        val preview = assertNotNull(model.value.pendingRestore)
        assertEquals(listOf("a.txt"), preview.toModify)
        assertEquals(listOf("nuevo.txt"), preview.toDelete)
        model.confirmRestore()
        assertNull(model.value.errorMessage)
        assertEquals("uno\n", repo.read("a.txt"))
        assertFalse(repo.exists("nuevo.txt"))
        assertEquals(CheckpointKind.RESTORE, model.value.checkpoints.first().kind)
        assertEquals(CheckpointTexts.RESTORED, model.value.notice)

        // Deshacer la restauración: el punto «Antes de restaurar…» devuelve lo de antes.
        val undo = assertNotNull(model.value.undoTarget)
        assertEquals(CheckpointKind.RESTORE, undo.kind)
        model.prepareRestore(undo)
        model.confirmRestore()
        assertEquals("turno 2\n", repo.read("a.txt"))
        assertEquals("creado en el turno 1\n", repo.read("nuevo.txt"))
    }

    @Test
    fun `con los extractos activados el punto lleva el mensaje`() = runBlocking {
        val repo = makeRepo()
        val model = model(repo)
        model.refresh()
        model.setStoresPrompts(true)
        assertTrue(assertNotNull(model.value.listing).storesPrompts)
        repo.hook(prompt = "Arregla «el» bug\ncon dos líneas")
        model.refresh()
        val point = model.value.checkpoints.first()
        assertEquals("Arregla «el» bug con dos líneas", point.title)
        assertEquals("sesion-1", point.sessionId)
    }

    @Test
    fun `restaurar un archivo desde «Hasta ahora» y crear un punto a mano`() = runBlocking {
        val repo = makeRepo()
        repo.hook()
        repo.write("a.txt", "cambiado\n")
        val model = model(repo)
        model.refresh()
        model.select(model.value.checkpoints.first().id)
        model.setComparison(CheckpointComparison.SINCE_THEN)
        model.restoreFile("a.txt")
        assertEquals("uno\n", repo.read("a.txt"))
        assertTrue(model.value.notice.orEmpty().contains("a.txt"))

        repo.write("a.txt", "otro\n")
        model.createSnapshot()
        assertEquals(CheckpointKind.MANUAL, model.value.checkpoints.first().kind)
        assertEquals(CheckpointTexts.SNAPSHOT_CREATED, model.value.notice)
        model.createSnapshot()
        assertEquals(CheckpointTexts.NO_CHANGES_SINCE_LAST, model.value.notice)
    }

    @Test
    fun `restaurar un archivo que cambió después de listarlo no toca nada`() = runBlocking {
        val repo = makeRepo()
        repo.hook()
        repo.write("a.txt", "cambio 1\n")
        val model = model(repo)
        model.refresh()
        model.select(model.value.checkpoints.first().id)
        model.setComparison(CheckpointComparison.SINCE_THEN)
        repo.write("a.txt", "cambio 2\n")
        model.restoreFile("a.txt")
        assertEquals("cambio 2\n", repo.read("a.txt"))
        assertEquals(CheckpointTexts.FILE_CHANGED_SINCE_LISTING, model.value.errorMessage)
    }

    @Test
    fun `con Claude trabajando no se restaura y detenerlo lo para y restaura`() = runBlocking {
        val repo = makeRepo()
        repo.hook()
        repo.write("a.txt", "cambio\n")
        var activity: ClaudeActivity? = ClaudeActivity.WORKING
        var stops = 0
        val model = model(repo, activity = { activity }, stopClaude = { stops++; activity = ClaudeActivity.DONE })
        model.refresh()
        model.prepareRestore(model.value.checkpoints.first())
        assertTrue(model.claudeIsWorking)
        model.confirmRestore()
        assertEquals("cambio\n", repo.read("a.txt"))
        assertEquals(CheckpointTexts.WORKING_WARNING, model.value.errorMessage)
        model.errorShown()
        model.stopClaudeAndRestore()
        assertEquals(1, stops)
        assertEquals("uno\n", repo.read("a.txt"))
    }

    @Test
    fun `si Claude no para a tiempo no se restaura`() = runBlocking {
        val repo = makeRepo()
        repo.hook()
        repo.write("a.txt", "cambio\n")
        val model = model(repo, activity = { ClaudeActivity.WORKING }, stopClaude = {})
        model.refresh()
        model.prepareRestore(model.value.checkpoints.first())
        model.stopClaudeAndRestore()
        assertEquals("cambio\n", repo.read("a.txt"))
        assertEquals(CheckpointTexts.STILL_WORKING, model.value.errorMessage)
    }

    @Test
    fun `conflictos - la vista previa no deja restaurar y no se toca nada`() = runBlocking {
        val repo = makeRepo()
        repo.write("lib", "v1\n")
        repo.hook()
        File(repo.repo, "lib").delete()
        repo.write("lib/dentro.txt", "x\n")
        repo.write(".gitignore", "*.local\n")
        repo.write("lib/secreto.local", "S\n")
        val model = model(repo)
        model.refresh()
        model.prepareRestore(model.value.checkpoints.first())
        val preview = assertNotNull(model.value.pendingRestore)
        assertFalse(preview.canRestore)
        model.confirmRestore()
        assertEquals("S\n", repo.read("lib/secreto.local"))
    }

    @Test
    fun `nada que restaurar`() = runBlocking {
        val repo = makeRepo()
        repo.hook()
        val model = model(repo)
        model.refresh()
        model.prepareRestore(model.value.checkpoints.first())
        assertNull(model.value.pendingRestore)
        assertEquals(CheckpointTexts.NOTHING_TO_RESTORE, model.value.notice)
    }

    @Test
    fun `carpeta sin git`() = runBlocking {
        val repo = makeRepo()
        val outside = File(repo.base, "suelta").apply { mkdirs() }
        val loose = CheckpointsModel(outside.path, repo.runner, FakeCheckpointHooks())
        loose.refresh()
        assertEquals(CheckpointPanelState.NotRepository, loose.state.value.panel)
    }

    @Test
    fun `sin argos checkpoints true el hook no hace nada`() = runBlocking {
        val repo = makeRepo(enabled = false)
        val run = repo.hook()
        assertEquals(0, run.exitCode)
        assertEquals("", run.stdout)
        assertFalse(File(repo.repo, ".git/${CheckpointScript.STORE_NAME}").exists())
        val model = model(repo)
        model.refresh()
        assertTrue(model.value.checkpoints.isEmpty())
        assertTrue(CheckpointTexts.emptyDescription(assertNotNull(model.value.listing)).startsWith("Están desactivados"))
    }

    @Test
    fun `rebase en curso - la vista previa avisa y no deja nada pendiente`() = runBlocking {
        val repo = makeRepo()
        repo.hook()
        repo.write("a.txt", "cambio\n")
        val model = model(repo)
        model.refresh()
        File(repo.repo, ".git/rebase-apply").mkdirs()
        model.prepareRestore(model.value.checkpoints.first())
        assertNull(model.value.pendingRestore)
        assertTrue(model.value.errorMessage.orEmpty().contains("rebase"))
    }

    @Test
    fun `borrar todos los puntos`() = runBlocking {
        val repo = makeRepo()
        repo.hook()
        val model = model(repo)
        model.refresh()
        assertEquals(1, model.value.checkpoints.size)
        model.purgeAll()
        assertTrue(model.value.checkpoints.isEmpty())
        assertTrue(model.value.isEnabled)
        assertEquals(CheckpointTexts.PURGED, model.value.notice)
    }

    @Test
    fun `rango comparado - turno hasta el siguiente punto, el último hasta ahora`() {
        val points = listOf("c3", "c2", "c1").map {
            Checkpoint("refs/checkpoints/$it", it, null, 0, CheckpointKind.PROMPT, null, it, null)
        }
        fun pair(index: Int, comparison: CheckpointComparison) =
            CheckpointsModel.range(index, points, comparison)?.let { "${it.first}>${it.second}" }
        assertEquals("c1>c2", pair(2, CheckpointComparison.TURN))
        assertEquals("c3>-", pair(0, CheckpointComparison.TURN))
        assertEquals("c1>-", pair(2, CheckpointComparison.SINCE_THEN))
        assertNull(pair(5, CheckpointComparison.TURN))
    }

    @Test
    fun `un fallo sin marcador se explica con el stderr`() = runBlocking {
        val model = CheckpointsModel("/x", { CheckpointCommandOutput("", "sh: git: not found\n", 127) }, FakeCheckpointHooks())
        model.refresh()
        val failed = assertIs<CheckpointPanelState.Failed>(model.state.value.panel)
        assertEquals("No se pudo completar en el servidor: sh: git: not found.", failed.message)
    }
}
