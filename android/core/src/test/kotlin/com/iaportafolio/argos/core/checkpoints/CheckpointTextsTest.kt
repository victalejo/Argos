package com.iaportafolio.argos.core.checkpoints

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Textos de [CheckpointTexts] (los mismos que `CheckpointTexts.swift`). */
class CheckpointTextsTest {

    private fun point(epoch: Long, kind: CheckpointKind = CheckpointKind.PROMPT) =
        Checkpoint("refs/checkpoints/$epoch", "c$epoch", null, epoch, kind, null, "t$epoch", null)

    private fun listing(points: List<Checkpoint>, skips: List<CheckpointSkip>, enabled: Boolean = true) =
        CheckpointListing("/r", enabled, false, false, null, points, skips, null)

    @Test
    fun `aviso del último mensaje no guardado solo si es posterior al último punto`() {
        assertNull(CheckpointTexts.warning(listing(listOf(point(10)), emptyList())))
        assertNull(CheckpointTexts.warning(listing(listOf(point(10)), listOf(CheckpointSkip(5, "x")))))
        assertEquals("El último mensaje no se guardó: lento.", CheckpointTexts.warning(listing(listOf(point(10)), listOf(CheckpointSkip(10, "lento")))))
        assertEquals("El último mensaje no se guardó: x.", CheckpointTexts.warning(listing(emptyList(), listOf(CheckpointSkip(1, "x")))))
    }

    @Test
    fun `omisiones de un turno con plural`() {
        assertNull(CheckpointTexts.skipsText(emptyList()))
        assertEquals(
            "En este turno 1 mensaje no se guardó (a): el diff puede incluir varios mensajes.",
            CheckpointTexts.skipsText(listOf(CheckpointSkip(1, "a"))),
        )
        assertEquals(
            "En este turno 2 mensajes no se guardaron (b): el diff puede incluir varios mensajes.",
            CheckpointTexts.skipsText(listOf(CheckpointSkip(1, "a"), CheckpointSkip(2, "b"))),
        )
    }

    @Test
    fun `conflictos y restauración parcial enumeran como mucho cinco`() {
        val issues = (1..7).map { CheckpointIssue(CheckpointIssue.Kind.CHANGED_ON_DISK, "f$it") }
        val message = CheckpointTexts.conflictMessage(issues)
        assertTrue(message.startsWith("No se restauró nada para no perder datos: «f1» cambió y la copia previa no lo tiene;"))
        assertTrue(message.contains("«f5»") && !message.contains("«f6»") && message.contains(" y 2 más."))
        val partial = CheckpointTexts.partialMessage(listOf(CheckpointIssue(CheckpointIssue.Kind.UNPROTECTED, ".env")) + issues.take(1))
        assertEquals("Restaurado en parte. No se tocaron: «f1» cambió y la copia previa no lo tiene. La copia previa tiene el estado anterior.", partial)
    }

    @Test
    fun `commits desde el punto y archivos`() {
        val preview = CheckpointRestorePreview(point(1), "t", emptyList(), emptyList(), emptyList(), 0, emptyList())
        assertNull(CheckpointTexts.commitsWarning(preview))
        assertEquals(
            "Desde este punto se hizo 1 commit. La rama no se moverá: solo cambian los archivos.",
            CheckpointTexts.commitsWarning(preview.copy(commitsSince = 1)),
        )
        assertTrue(CheckpointTexts.commitsWarning(preview.copy(commitsSince = 3)).orEmpty().contains("se hicieron 3 commits"))
        assertEquals("1 archivo", CheckpointTexts.filesCount(1))
        assertEquals("4 archivos", CheckpointTexts.filesCount(4))
        assertEquals("¿Restaurar «b.swift» como estaba en este punto?", CheckpointTexts.restoreFileTitle("src/b.swift"))
    }

    @Test
    fun `deshacer apunta a la copia previa o al último «Antes de restaurar»`() {
        val restore = point(3, CheckpointKind.RESTORE)
        val state = CheckpointsState(panel = CheckpointPanelState.Loaded(listing(listOf(restore, point(2), point(1)), emptyList())))
        assertEquals(restore, state.undoTarget)
        assertEquals("c1", state.copy(lastBackup = "c1").undoTarget?.commit)
        val noRestore = CheckpointsState(panel = CheckpointPanelState.Loaded(listing(listOf(point(2)), emptyList())))
        assertNull(noRestore.undoTarget)
    }
}
