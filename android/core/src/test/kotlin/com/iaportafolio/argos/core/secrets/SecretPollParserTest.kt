package com.iaportafolio.argos.core.secrets

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/**
 * Paridad con `SecretPollParser` de Swift: la MISMA entrada que `GoldenCatalog.secretPollSample`
 * da byte a byte el golden `secret-poll-parse` generado con el código Swift real.
 */
class SecretPollParserTest {

    private fun golden(name: String): String =
        assertNotNull(javaClass.getResource("/swift-golden/$name.txt"), "falta $name").readText(Charsets.UTF_8)

    private val sample = listOf(
        "now 1700000100",
        "R\t1700000000-42-a1b2c3\tv=1",
        "R\t1700000000-42-a1b2c3\top=request",
        "R\t1700000000-42-a1b2c3\tnames=STRIPE_KEY",
        "R\t1700000000-42-a1b2c3\tinto=env:.env.local",
        "R\t1700000000-42-a1b2c3\treason=Pagos\u0001en local",
        "R\t1700000000-42-a1b2c3\tproject=/srv/web/apps/api",
        "R\t1700000000-42-a1b2c3\thome=/home/u",
        "R\t1700000000-42-a1b2c3\tcreated=1700000000",
        "R\t1700000001-7-ffff00\tv=1",
        "R\t1700000001-7-ffff00\top=exec",
        "R\t1700000001-7-ffff00\tnames=AWS_KEY AWS_SECRET",
        "R\t1700000001-7-ffff00\tinto=exec",
        "R\t1700000001-7-ffff00\treason=",
        "R\t1700000001-7-ffff00\tproject=/srv/web",
        "R\t1700000001-7-ffff00\thome=/home/u",
        "R\t1700000001-7-ffff00\tcreated=1700000001",
        "R\t1700000001-7-ffff00\tcmd=./deploy.sh --prod",
        "R\t1699999999-3-abcdef\tv=1",
        "R\t1699999999-3-abcdef\top=generate",
        "R\t1699999999-3-abcdef\tnames=JWT_SECRET",
        "R\t1699999999-3-abcdef\tinto=",
        "R\t1699999999-3-abcdef\tproject=/srv/web",
        "R\t1699999999-3-abcdef\thome=/home/u",
        "R\t1699999999-3-abcdef\tcreated=1699999999",
        "R\t1699999999-3-abcdef\tlength=64",
        "R\t1700000002-1-bad000\tv=1",
        "R\t1700000002-1-bad000\top=request",
        "R\t1700000002-1-bad000\tnames=A;rm",
        "R\t1700000002-1-bad000\tinto=env",
        "R\t1700000002-1-bad000\tproject=/srv/web",
        "R\t1700000002-1-bad000\thome=/home/u",
        "R\t1700000002-1-bad000\tcreated=1",
        "R\t../escape\tv=1",
        "B\t1700000003-5-cafe00\tv=1",
        "B\t1700000003-5-cafe00\top=save",
        "B\t1700000003-5-cafe00\tnames=RESEND_KEY",
        "B\t1700000003-5-cafe00\traw=1",
        "B\t1700000003-5-cafe00\treason=Creada en Resend",
        "B\t1700000003-5-cafe00\tproject=/srv/web",
        "B\t1700000003-5-cafe00\tcreated=1700000003",
        "P\tSTRIPE_KEY\t/srv/web\tenv:apps/api/.env.local\t1700000050\t1\tSTRIPE_LIVE",
        "P\tGCP_SA\t/srv/web\tfile:keys/sa.json\t1700000051\t0\tGCP_SA",
        "P\tAPI_TOKEN\t/srv/web\tsystemd:api.service\t1700000052\t-\tAPI_TOKEN",
        "P\tDEPLOY\t/srv/web\tgh\t1700000053\t-\t9bad",
        "P\tX\t/srv/web\tenv:../fuera\t1\t1\tX",
        "P\tY\trelativa\ttmux\t1\t-\tY",
        "basura sin tabuladores",
    )

    @Test
    fun `el parser da lo mismo que Swift byte a byte`() {
        assertEquals(golden("secret-poll-parse"), SecretPollParser.canonical(SecretPollParser.parse(sample)))
    }

    @Test
    fun `los destinos se validan como en Swift`() {
        assertEquals("env:.env", SecretDestinationRule.canonical("env"))
        assertEquals("env:config/.env", SecretDestinationRule.canonical("env:./config/.env"))
        assertEquals("systemd:api.service", SecretDestinationRule.canonical("systemd:api"))
        for (bad in listOf("env:../x", "env:/etc/x", "env:.git/config", "file:", "tmux:x", "systemd:a/b", "otro")) {
            assertNull(SecretDestinationRule.canonical(bad), bad)
        }
    }
}
