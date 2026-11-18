package com.iaportafolio.argos.core.checkpoints

import com.iaportafolio.argos.core.checkpoints.CheckpointFileChange.Kind
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Parser con salidas fijas (paridad con `CheckpointParserTests` de `CheckpointsModelTests.swift`). */
class CheckpointParserTest {

    private fun listing(output: String): CheckpointListing =
        assertIs<CheckpointListResult.Listing>(CheckpointParser.parseList(output)).listing

    private val sample = Checkpoint("refs/checkpoints/0000000001", "c1", null, 1, CheckpointKind.PROMPT, null, "x", null)

    @Test
    fun `lista - ignora la basura del perfil y lee metadatos, recuentos y omisiones`() {
        val output = "Bienvenido al servidor\nARGOS_CP_LIST 3\nARGOS_CP_STATE on\nARGOS_CP_PROMPTS off\nARGOS_CP_ROOT /srv/app\n" +
            "ARGOS_CP_HEAD abc\nARGOS_CP_SKIPLOG 1800000050 archivo de mas de 20 MB: data.bin\n" +
            "ARGOS_CP_COUNT c2 3\nARGOS_CP_COUNT c1 1\nARGOS_CP_DAMAGED c1\nARGOS_CP_META\n" +
            "refs/checkpoints/1800000100\u001fc2\u001fabc\u001f1800000100\u001fTurno 2\n\nArgos-Checkpoint: 1\nArgos-Kind: prompt\nArgos-Session: s-1\n\u001e\n" +
            "refs/checkpoints/1800000000\u001fc1\u001f\u001f1800000000\u001fAntes de restaurar: x\n\nArgos-Kind: restore\nArgos-Session: -\n\u001e\n"
        val listing = listing(output)
        assertEquals("/srv/app", listing.root)
        assertTrue(listing.isEnabled)
        assertFalse(listing.storesPrompts)
        assertFalse(listing.usesLfs)
        assertEquals("abc", listing.headCommit)
        assertEquals(listOf("c2", "c1"), listing.checkpoints.map { it.commit })
        assertEquals("s-1", listing.checkpoints[0].sessionId)
        assertEquals(3, listing.checkpoints[0].changedFiles)
        assertEquals("abc", listing.checkpoints[0].parent)
        assertEquals(CheckpointKind.RESTORE, listing.checkpoints[1].kind)
        assertNull(listing.checkpoints[1].parent)
        assertNull(listing.checkpoints[1].sessionId)
        assertTrue(listing.checkpoints[1].isDamaged)
        assertFalse(listing.checkpoints[0].isDamaged)
        assertEquals(listOf("archivo de mas de 20 MB: data.bin"), listing.skipsDuringTurnAt(1).map { it.reason })
        assertTrue(listing.skipsDuringTurnAt(0).isEmpty())
        assertTrue(listing.skipsDuringTurnAt(7).isEmpty())
    }

    @Test
    fun `lista - LFS, HEAD sin commits, Argos-Head y omisión del estado actual`() {
        val output = "ARGOS_CP_LIST 3\nARGOS_CP_STATE off\nARGOS_CP_PROMPTS on\nARGOS_CP_LFS\nARGOS_CP_ROOT /r\nARGOS_CP_HEAD -\n" +
            "ARGOS_CP_CURRENT_SKIPPED mas de 1000 archivos nuevos sin ignorar\nARGOS_CP_SKIPLOG roto\nARGOS_CP_COUNT x\n" +
            "ARGOS_CP_META\nrefs/checkpoints/0000000001\u001fc1\u001fp1 p2\u001f17\u001fhola\n\nArgos-Head: h0\n\u001e\n" +
            "otra/ref\u001fc9\u001f\u001f1\u001fx\u001e\n"
        val listing = listing(output)
        assertTrue(listing.usesLfs)
        assertTrue(listing.storesPrompts)
        assertFalse(listing.isEnabled)
        assertNull(listing.headCommit)
        assertEquals("mas de 1000 archivos nuevos sin ignorar", listing.currentSkipReason)
        assertTrue(listing.skips.isEmpty())
        assertEquals(1, listing.checkpoints.size, "una ref ajena se ignora")
        assertEquals("h0", listing.checkpoints[0].parent, "Argos-Head manda sobre el padre")
        assertEquals(CheckpointKind.UNKNOWN, listing.checkpoints[0].kind)
        assertNull(listing.checkpoints[0].changedFiles)
    }

    @Test
    fun `estados especiales y errores`() {
        assertEquals(CheckpointListResult.NotRepository, CheckpointParser.parseList("ARGOS_CP_NOREPO\n"))
        assertEquals(CheckpointListResult.GitMissing, CheckpointParser.parseList("ARGOS_CP_NOGIT\n"))
        assertEquals(CheckpointException.Busy("MERGE_HEAD"), assertFailsWith<CheckpointException.Busy> { CheckpointParser.parseRestore("ARGOS_CP_BUSY MERGE_HEAD\n") })
        assertFailsWith<CheckpointException.BadReference> { CheckpointParser.parseFiles("ARGOS_CP_BADREF\n") }
        assertEquals(CheckpointException.Heavy("x"), assertFailsWith<CheckpointException.Heavy> { CheckpointParser.parseFiles("ARGOS_CP_HEAVY x\n") })
        assertFailsWith<CheckpointException.Damaged> { CheckpointParser.parseRestore("ARGOS_CP_DAMAGED\n") }
        assertFailsWith<CheckpointException.GitTooOld> { CheckpointParser.parseList("ARGOS_CP_GITOLD\n") }
        assertFailsWith<CheckpointException.UnexpectedOutput> { CheckpointParser.parseList("algo raro") }
        assertFailsWith<CheckpointException.UnexpectedOutput> { CheckpointParser.parseList("ARGOS_CP_LIST 3\nsin meta") }
        assertEquals(CheckpointException.Failed("x y"), assertFailsWith<CheckpointException.Failed> { CheckpointParser.parseRestore("ARGOS_CP_FAILED x y\n") })

        val partial = CheckpointParser.parseRestore("ARGOS_CP_NEW b\nARGOS_CP_PARTIAL\nARGOS_CP_SKIPPED\nC\u0000a.txt\u0000END\u0000\u0000\n")
        assertEquals(
            CheckpointRestoreOutcome.Partial("b", listOf(CheckpointIssue(CheckpointIssue.Kind.CHANGED_ON_DISK, "a.txt"))),
            partial,
        )
        assertEquals(
            CheckpointRestoreOutcome.Nothing(CheckpointParser.noopText("invalid")),
            CheckpointParser.parseRestore("ARGOS_CP_NOOP invalid\n"),
        )
        val conflict = CheckpointParser.parseRestore("ARGOS_CP_NEW abc\nARGOS_CP_CONFLICT\nD\u0000lib\u0000R\u0000v/x.c\u0000END\u0000\u0000\n")
        assertEquals(
            CheckpointRestoreOutcome.Conflict(
                listOf(
                    CheckpointIssue(CheckpointIssue.Kind.DIRECTORY_IN_THE_WAY, "lib"),
                    CheckpointIssue(CheckpointIssue.Kind.NESTED_REPOSITORY, "v/x.c"),
                ),
            ),
            conflict,
        )
        assertEquals(CheckpointRestoreOutcome.Done("abc"), CheckpointParser.parseRestore("ARGOS_CP_SAME abc\nARGOS_CP_DONE\n"))
        assertEquals(CheckpointRestoreOutcome.Changed, CheckpointParser.parseRestore("ARGOS_CP_NEW abc\nARGOS_CP_CHANGED\n"))
        assertFailsWith<CheckpointException.UnexpectedOutput> { CheckpointParser.parseRestore("nada\n") }
    }

    @Test
    fun `textos de NOOP`() {
        assertEquals("No se tocó: existe y git lo ignora: no se toca.", CheckpointParser.noopText("I"))
        assertEquals(
            "No había nada que restaurar: el archivo no existe ni existía en ese punto.",
            CheckpointParser.noopText("absent"),
        )
        assertEquals("No se tocó nada (raro).", CheckpointParser.noopText("raro"))
    }

    @Test
    fun `name-status separado por NUL, con rutas que contienen saltos de línea`() {
        val changes = CheckpointParser.parseNameStatus("M\u0000a b.txt\u0000A\u0000x\ny\u0000D\u0000borrado\u0000T\u0000enlace\u0000X\u0000raro\u0000")
        assertEquals(listOf("a b.txt", "x\ny", "borrado", "enlace"), changes.map { it.path })
        assertEquals(listOf(Kind.MODIFIED, Kind.ADDED, Kind.DELETED, Kind.TYPE_CHANGED), changes.map { it.kind })
        assertEquals("b.txt", CheckpointFileChange("a/b.txt", Kind.ADDED).fileName)
        assertEquals("a", CheckpointFileChange("a/b.txt", Kind.ADDED).directory)
        assertEquals("", CheckpointFileChange("b.txt", Kind.ADDED).directory)
    }

    @Test
    fun `archivos y árboles comparados`() {
        val output = "ARGOS_CP_TREES t1 t2\nARGOS_CP_FILES\nM\u0000a.txt\u0000"
        assertEquals("t1" to "t2", CheckpointParser.parseTrees(output))
        assertEquals(listOf(CheckpointFileChange("a.txt", Kind.MODIFIED)), CheckpointParser.parseFiles(output))
        assertNull(CheckpointParser.parseTrees("ARGOS_CP_TREES solo\n"))
        assertFailsWith<CheckpointException.UnexpectedOutput> { CheckpointParser.parseFiles("sin marcador") }
    }

    @Test
    fun `vista previa - pesada, lista y con commits desde entonces`() {
        assertEquals(CheckpointPreviewResult.Heavy("motivo"), CheckpointParser.parsePreview("ARGOS_CP_HEAVY motivo\n", sample))
        val output = "ARGOS_CP_CURRENT t9\nARGOS_CP_HEADMOVED 2\nARGOS_CP_CHECK\nI\u0000.env\u0000C\u0000b.txt\u0000END\u0000\u0000\n" +
            "ARGOS_CP_FILES\nM\u0000a.txt\u0000D\u0000nuevo.txt\u0000A\u0000viejo.txt\u0000M\u0000.env\u0000T\u0000b.txt\u0000"
        val preview = assertIs<CheckpointPreviewResult.Ready>(CheckpointParser.parsePreview(output, sample)).preview
        assertEquals("t9", preview.currentTree)
        assertEquals(listOf("a.txt", ".env", "b.txt"), preview.toModify)
        assertEquals(listOf("nuevo.txt"), preview.toDelete)
        assertEquals(listOf("viejo.txt"), preview.toRecreate)
        assertEquals(2, preview.commitsSince)
        assertEquals(listOf(".env"), preview.untouched)
        assertEquals(listOf("a.txt", "b.txt"), preview.modifies)
        assertFalse(preview.canRestore)
        assertEquals(listOf(CheckpointIssue(CheckpointIssue.Kind.CHANGED_ON_DISK, "b.txt")), preview.conflicts)
        assertFailsWith<CheckpointException.UnexpectedOutput> { CheckpointParser.parsePreview("ARGOS_CP_FILES\n", sample) }
    }

    @Test
    fun `punto a mano`() {
        assertEquals("abc", CheckpointParser.parseSnapshot("ARGOS_CP_NEW abc\n"))
        assertNull(CheckpointParser.parseSnapshot("ARGOS_CP_SAME abc\n"))
        assertEquals(CheckpointException.Failed("git add fallo"), assertFailsWith<CheckpointException.Failed> { CheckpointParser.parseSnapshot("ARGOS_CP_SKIP git add fallo\n") })
        assertFailsWith<CheckpointException.UnexpectedOutput> { CheckpointParser.parseSnapshot("") }
    }

    @Test
    fun `el extracto recortado por bytes no deja caracteres rotos`() {
        assertEquals("hola …", CheckpointParser.cleanLabel("hola �..."))
        assertEquals("normal", CheckpointParser.cleanLabel(" normal "))
        assertEquals(CheckpointTexts.NO_MESSAGE, sample.copy(label = "").title)
        assertEquals("", sample.copy(label = "", kind = CheckpointKind.RESTORE).title)
    }

    @Test
    fun `mensajes de error como Swift`() {
        assertEquals(
            "Hay una operación de git a medias (rebase). Termínala o cancélala en el terminal antes de restaurar.",
            CheckpointException.Busy("rebase-apply").message,
        )
        assertEquals("El servidor no respondió como se esperaba. Vuelve a intentarlo.", CheckpointException.UnexpectedOutput("").message)
        assertEquals("X", CheckpointException.UnexpectedOutput("X").message)
    }

    @Test
    fun `issues - conflictos y sin proteger`() {
        assertFalse(CheckpointIssue(CheckpointIssue.Kind.UNPROTECTED, "a").isConflict)
        assertFalse(CheckpointIssue(CheckpointIssue.Kind.NESTED_UNTOUCHED, "a").isConflict)
        assertTrue(CheckpointIssue(CheckpointIssue.Kind.PERMISSIONS, "a").isConflict)
        assertEquals(emptyList(), CheckpointParser.parseIssues("nada", "ARGOS_CP_CHECK\n"))
    }
}
