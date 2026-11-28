package com.iaportafolio.argos.core.watch

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Paridad con `ArgosTests/CommandWatchTests.swift`: el `.done` del golden `command-watch-done`
 * (generado con el Swift real) se lee igual que en Apple.
 */
class CommandWatchDoneTest {

    private fun golden(name: String): String =
        assertNotNull(javaClass.getResource("/swift-golden/$name.txt"), "falta $name").readText(Charsets.UTF_8)

    @Test
    fun `lee el done del golden`() {
        val done = assertNotNull(CommandWatchDone.parse(golden("command-watch-done")))
        assertEquals("0123456789abcdef", done.id)
        assertEquals(CommandWatchDone.Reason.DONE, done.reason)
        assertEquals(1, done.exitCode)
        assertTrue(done.failed)
        assertEquals("mi web", done.session)
        assertEquals(2, done.window)
        assertEquals("npm run build", done.title)
        assertEquals(192L, done.durationSeconds)
    }

    @Test
    fun `rechaza lo que no es de fiar`() {
        val sample = golden("command-watch-done")
        assertNull(CommandWatchDone.parse(sample.replace("argos-watch 1", "argos-watch 2")))
        assertNull(CommandWatchDone.parse(sample.replace("id=0123456789abcdef", "id=../../x")))
        assertNull(CommandWatchDone.parse(sample.replace("reason=done", "reason=boom")))
        assertNull(CommandWatchDone.parse(sample, expectedId = "ffffffffffffffff"))
        val odd = assertNotNull(CommandWatchDone.parse(sample.replace("exit=1", "exit=999").replace("window=2", "window=-1")))
        assertNull(odd.exitCode)
        assertNull(odd.window)
    }

    @Test
    fun `sanea y resume como Apple`() {
        assertEquals("rmfdp.exe xy", CommandWatchText.clean("rm‮fdp.exe\u0007\t x‏y", 100))
        assertEquals("make build", CommandWatchText.summary("TOKEN=abc make build"))
        assertEquals("mysql", CommandWatchText.summary("mysql -psecreto db"))
        assertEquals("python3", CommandWatchText.summary("/usr/bin/python3 -m pytest tests"))
        assertEquals("git push origin", CommandWatchText.summary("git push origin main extra"))
    }

    @Test
    fun `seccion del sondeo sin repetidos`() {
        val sample = golden("command-watch-done").trimEnd('\n').split("\n")
        val lines = listOf("watch|00000000000000aa|1|api", "@@watch 0123456789abcdef") + sample +
            listOf("@@watch 0123456789abcdef") + sample + listOf("@@watch 1111111111111111", "basura")
        assertEquals(listOf("0123456789abcdef"), CommandWatchDone.parsePollLines(lines).map { it.id })
    }
}
