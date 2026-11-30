package com.iaportafolio.argos.core.vault

import com.iaportafolio.argos.core.status.ClaudeHookInstaller
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Paridad con `ArgosTests/GoldenCatalog+Vault.swift` (MISMAS entradas), `VaultCryptoTests.swift`
 * y `VaultHookTests.swift`: el formato cifrado, los comandos y los hooks son byte a byte los de
 * Apple, porque Mac, iPhone y Android comparten la bóveda del servidor.
 */
class VaultTest {

    private val master = ByteArray(32) { (it * 7 + 3).toByte() }
    private val keys = VaultKeys(master)

    private fun golden(name: String): String =
        assertNotNull(javaClass.getResource("/swift-golden/$name.txt"), "falta $name").readText(Charsets.UTF_8)

    private val meta = VaultSecretMeta(
        scope = VaultScope.Projects(listOf("~/proyectos/tienda", "/srv/a b")), requiresApproval = true,
        createdBy = "user", createdAt = 1_800_000_000, updatedAt = 1_800_000_060, description = "BD de producción",
    )

    private val value: String
        get() = VaultCrypto.sealValue("p@ss 'ñ'\n\$(id)".toByteArray(), keys, salt = byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8))

    // MARK: Goldens

    @Test
    fun `el script es el de Apple byte a byte`() {
        assertEquals(golden("vault-script"), VaultScript.source)
    }

    @Test
    fun `claves y valor cifrado identicos a Swift`() {
        assertEquals(golden("vault-keys"), "enc=${keys.encryptionPassword}\nmac=${VaultCrypto.hex(keys.macKey)}\nkeyid=${keys.keyID}\n")
        assertEquals(golden("vault-value"), value)
        assertEquals("p@ss 'ñ'\n\$(id)", VaultCrypto.openValue(golden("vault-value"), keys).toString(Charsets.UTF_8))
    }

    @Test
    fun `meta, desbloqueo y entrada de store`() {
        assertEquals(golden("vault-meta"), meta.serialized())
        assertEquals(golden("vault-meta-global"), VaultSecretMeta(VaultScope.Global, createdAt = 5).serialized())
        assertEquals(golden("vault-unlock-payload"), VaultCrypto.unlockPayload(keys, 1_800_028_800).toString(Charsets.UTF_8))
        assertEquals(golden("vault-store-input"), VaultCommands.storeInput(meta, value).toString(Charsets.UTF_8))
    }

    @Test
    fun `comandos de la app`() {
        assertEquals(golden("vault-status"), VaultCommands.status())
        assertEquals(golden("vault-unlock"), VaultCommands.unlock())
        assertEquals(golden("vault-lock"), VaultCommands.lock())
        assertEquals(golden("vault-dump"), VaultCommands.dump())
        assertEquals(golden("vault-audit"), VaultCommands.audit(200))
        assertEquals(golden("vault-store-new"), VaultCommands.store("DB_PASS", isNew = true))
        assertEquals(golden("vault-store"), VaultCommands.store("DB_PASS", isNew = false))
        assertEquals(golden("vault-delete"), VaultCommands.delete("DB_PASS"))
        val once = VaultCrypto.grantSignature(keys, "DB_PASS", 1_800_000_600, VaultGrantUses.ONCE)
        assertEquals(golden("vault-grant"), VaultCommands.grant("DB_PASS", 1_800_000_600, VaultGrantUses.ONCE, once, "DB_PASS.123456"))
        val time = VaultCrypto.grantSignature(keys, "DB_PASS", 1_800_003_600, VaultGrantUses.TIME)
        assertEquals(golden("vault-grant-time"), VaultCommands.grant("DB_PASS", 1_800_003_600, VaultGrantUses.TIME, time, null))
        assertEquals(golden("vault-deny"), VaultCommands.deny("DB_PASS.123456"))
        assertEquals(golden("vault-poll"), VaultCommands.POLL_COMMAND)
    }

    @Test
    fun `hooks de Claude Code`() {
        assertEquals(golden("vault-hook-pretooluse"), VaultHookInstaller.command("hook"))
        assertEquals(golden("vault-hook-sessionstart"), VaultHookInstaller.command("context"))
        val withStatus = ClaudeHookInstaller.installing(JsonObject(emptyMap()))
        assertEquals(golden("hooks-with-vault"), ClaudeHookInstaller.serialize(VaultHookInstaller.installing(withStatus)))
    }

    // MARK: Cripto

    @Test
    fun `ida y vuelta, otra clave y manipulacion`() {
        val data = "contraseña 'con' \"comillas\"\n\$(rm -rf ~)\nfin\n".toByteArray()
        val file = VaultCrypto.sealValue(data, keys)
        assertContentEquals(data, VaultCrypto.openValue(file, keys))
        val other = VaultKeys(ByteArray(32) { 1 })
        assertEquals(VaultCryptoException.Kind.WRONG_KEY, assertFailsWith<VaultCryptoException> { VaultCrypto.openValue(file, other) }.kind)
        val lines = file.split("\n").toMutableList()
        lines[2] = "mac=" + "0".repeat(64)
        assertEquals(
            VaultCryptoException.Kind.INTEGRITY,
            assertFailsWith<VaultCryptoException> { VaultCrypto.openValue(lines.joinToString("\n"), keys) }.kind,
        )
        assertEquals(VaultCryptoException.Kind.MALFORMED_VALUE, assertFailsWith<VaultCryptoException> { VaultCrypto.openValue("x", keys) }.kind)
    }

    @Test
    fun `frase maestra con unicode normalizado y cambio de frase`() {
        val (header, created) = VaultHeader.create("café con leche!", 5, iterations = 1_000)
        assertContentEquals(created, header.unlock("café con leche!"))
        assertNull(header.unlock("otra frase cualquiera"))
        val text = header.serialized().replace("\"createdAt\"", "\"futuro\" : {\"x\" : [1, true]},\n  \"createdAt\"")
        val parsed = assertNotNull(VaultHeader.parse(text))
        assertEquals(JsonObject(mapOf("x" to JsonArray(listOf(JsonPrimitive(1), JsonPrimitive(true))))), parsed.extra["futuro"])
        val changed = assertNotNull(VaultHeader.parse(parsed.changingPassphrase(created, "nueva frase maestra larga").serialized()))
        assertEquals(header.keyID, changed.keyID)
        assertNotNull(changed.extra["futuro"])
        assertContentEquals(created, changed.unlock("nueva frase maestra larga"))
        assertNull(VaultHeader.parse("  \n"))
        assertEquals(VaultError.CORRUPT_HEADER, assertFailsWith<VaultException> { VaultHeader.parse("{") }.error)
        assertEquals(
            VaultError.NEWER_FORMAT,
            assertFailsWith<VaultException> { VaultHeader.parse("{\"format\":\"argos-vault\",\"version\":2}") }.error,
        )
    }

    // MARK: Formatos

    @Test
    fun `meta con lineas desconocidas, nombres y validez`() {
        val text = "# argos-vault-meta 1\nscope=project\nproject=~/app\nproject=/srv/otra app\napproval=1\n" +
            "created_by=cli\ncreated_at=10\nupdated_at=20\ndescription=BD de producción\nfuturo=sí\n"
        val parsed = VaultSecretMeta.parse(text)
        assertEquals(VaultScope.Projects(listOf("~/app", "/srv/otra app")), parsed.scope)
        assertEquals(listOf("futuro=sí"), parsed.unknownLines)
        assertEquals(text, parsed.serialized())
        assertFalse(VaultSecretMeta(VaultScope.Projects(emptyList()), createdAt = 0).isWritable)
        assertFalse(VaultSecretMeta(VaultScope.Projects(listOf("/a\nscope=global")), createdAt = 0).isWritable)
        assertTrue(VaultSecretName.isValid("DB_PASS"))
        listOf("_x", "1abc", "con-guion", "ñandu", "", "a".repeat(65)).forEach { assertFalse(VaultSecretName.isValid(it), it) }
    }

    @Test
    fun `dump, estado, auditoria y solicitudes`() {
        val secrets = VaultSecretSummary.parseDump("@@ B\nscope=global\n@@ A\nscope=project\nproject=/x\n@@ mal-nombre\nscope=global\n@@end\n")
        assertEquals(listOf("A", "B"), secrets?.map { it.name })
        assertEquals(emptyList(), VaultSecretSummary.parseDump("@@end\n"))
        assertNull(VaultSecretSummary.parseDump("@@ A\nscope=global\n"))
        assertEquals(VaultLockState.Locked, VaultLockState.parse("ARGOS_VAULT_LOCKED\n"))
        assertEquals(VaultLockState.Unlocked(1_800_000_000, "0123456789abcdef"), VaultLockState.parse("ruido\nARGOS_VAULT_UNLOCKED 1800000000 0123456789abcdef\n"))
        assertEquals(
            listOf(VaultAuditEntry(11, "write", "X", "denied", "/a\tb")),
            VaultAuditEntry.parse("basura\n11\twrite\tX\tdenied\t/a\tb\n"),
        )
        val requests = VaultApprovalRequest.parse(
            listOf("DB.123\tDB\texec\t100\t/srv/app", "x\tDB\texec\t1\t/a", "a b.1\ta b\texec\t1\t/a", "API.9\tAPI\tpipe\t50\t/srv/con"),
        )
        assertEquals(listOf("API.9", "DB.123"), requests.map { it.id })
        assertTrue(requests[1].isInside("/srv/app/"))
        assertFalse(requests[1].isInside("/srv/ap"))
        assertTrue(VaultApprovalRequest("DB.1", "DB", "exec", 1, "/home/u/proyectos/web/src").isInside("~/proyectos/web"))
    }

    @Test
    fun `el instalador conserva lo ajeno y es idempotente`() {
        val user = JsonObject(
            mapOf(
                "model" to JsonPrimitive("opus"),
                "hooks" to JsonObject(
                    mapOf("PreToolUse" to JsonArray(listOf(JsonObject(mapOf(
                        "matcher" to JsonPrimitive("Bash"),
                        "hooks" to JsonArray(listOf(JsonObject(mapOf("type" to JsonPrimitive("command"), "command" to JsonPrimitive("mi-hook"))))),
                    ))))),
                ),
            ),
        )
        val installed = VaultHookInstaller.installing(user)
        assertTrue(VaultHookInstaller.isInstalled(installed))
        assertFalse(VaultHookInstaller.isInstalled(user))
        assertEquals(2, ((installed["hooks"] as JsonObject)["PreToolUse"] as JsonArray).size)
        assertEquals(installed, VaultHookInstaller.installing(installed))
        assertEquals(user, VaultHookInstaller.removing(installed))
        assertTrue(VaultHookInstaller.hasAny(ClaudeHookInstaller.installing(installed)), "el indicador no quita los de la bóveda")
    }

    // MARK: Cliente (con un transporte de mentira)

    private class FakeTransport : VaultTransport {
        var header = ""
        val files = mutableMapOf<String, String>()
        val commands = mutableListOf<String>()
        var reply = "ARGOS_VAULT_OK"
        var output = VaultCommandOutput("", "", 0)
        override suspend fun runVaultCommand(command: String): VaultCommandOutput = output.also { commands += command }
        override suspend fun runVaultCommand(command: String, input: ByteArray): String = reply.also { commands += command }
        override suspend fun readVaultFile(relativePath: String): String =
            if (relativePath == VaultScript.HEADER_RELATIVE_PATH) header else files[relativePath] ?: ""
        override suspend fun writeVaultHeader(text: String, onlyIfAbsent: Boolean): Boolean {
            if (onlyIfAbsent && header.isNotBlank()) return false
            header = text
            return true
        }
        override suspend fun installVaultScript() { commands += "install-script" }
        override suspend fun installVaultHooks() { commands += "install-hooks" }
    }

    @Test
    fun `cliente crear, abrir, desbloquear, guardar y revelar`() = runBlocking {
        val transport = FakeTransport()
        val client = VaultClient(transport)
        assertEquals(VaultError.WEAK_PASSPHRASE, assertFailsWith<VaultException> { client.create("corta") }.error)
        val created = client.create("caballo correcto batería grapa", iterations = 1_000)
        assertEquals(VaultError.ALREADY_INITIALIZED, assertFailsWith<VaultException> { client.create("caballo correcto batería grapa", iterations = 1_000) }.error)
        assertContentEquals(created, client.master("caballo correcto batería grapa"))
        assertEquals(VaultError.WRONG_PASSPHRASE, assertFailsWith<VaultException> { client.master("no es esta frase") }.error)
        assertTrue(client.matches(created))

        assertEquals(1_000 + 3600L, client.unlock(created, seconds = 3600, now = 1_000))
        assertTrue(transport.commands.containsAll(listOf("install-script", "install-hooks", VaultCommands.unlock())))
        transport.reply = "argos-secret: ARGOS_VAULT_NO_OPENSSL falta openssl"
        assertEquals(VaultError.NO_OPENSSL, assertFailsWith<VaultException> { client.unlock(created) }.error)

        transport.reply = "ARGOS_VAULT_EXISTS DB"
        assertEquals(VaultError.EXISTS, assertFailsWith<VaultException> {
            client.store("DB", "x".toByteArray(), VaultSecretMeta(VaultScope.Global, createdAt = 1), created, isNew = true)
        }.error)
        assertEquals(VaultError.INVALID_NAME, assertFailsWith<VaultException> {
            client.store("1x", "x".toByteArray(), VaultSecretMeta(VaultScope.Global, createdAt = 1), created, isNew = true)
        }.error)

        transport.files[VaultScript.valueRelativePath("DB")] = VaultCrypto.sealValue("hola".toByteArray(), VaultKeys(created))
        assertEquals("hola", client.reveal("DB", created).toString(Charsets.UTF_8))
        assertEquals(VaultError.CORRUPT_VALUE, assertFailsWith<VaultException> { client.reveal("DB", master) }.error)

        transport.output = VaultCommandOutput("ARGOS_VAULT_UNLOCKED 1800000000 0123456789abcdef\n", "", 0)
        assertEquals(VaultLockState.Unlocked(1_800_000_000, "0123456789abcdef"), client.status())
        transport.output = VaultCommandOutput("@@ DB\nscope=global\n", "", 0)
        assertEquals(VaultError.SERVER, assertFailsWith<VaultException> { client.list() }.error, "cortado no es una lista vacía")
        transport.output = VaultCommandOutput("ARGOS_VAULT_OK\n", "", 0)
        client.approve(VaultApprovalRequest("DB.1", "DB", "exec", 1, "/a"), created, VaultGrantUses.ONCE, now = 100)
        val signature = VaultCrypto.grantSignature(VaultKeys(created), "DB", 700, VaultGrantUses.ONCE)
        assertEquals(VaultCommands.grant("DB", 700, VaultGrantUses.ONCE, signature, "DB.1"), transport.commands.last())
    }
}

class VaultSecretDraftTest {
    @Test
    fun `el borrador valida, conserva lo desconocido y genera valores`() {
        var draft = VaultSecretDraft.new().copy(name = "NUEVO")
        assertNotNull(draft.problem, "sin valor no se guarda")
        draft = draft.copy(value = VaultSecretDraft.generateValue(24), isGlobal = false)
        assertEquals(24, draft.value.length)
        assertTrue(draft.value.all { it.isLetterOrDigit() })
        assertNotNull(draft.problem, "por proyecto, sin proyectos no")
        draft = draft.copy(projects = setOf("/b", "/a"), requiresApproval = true)
        assertNull(draft.problem)
        val meta = draft.meta(now = 50)
        assertEquals(VaultScope.Projects(listOf("/a", "/b")), meta.scope)
        assertEquals("user", meta.createdBy)
        val original = VaultSecretMeta.parse("scope=global\ncreated_by=cli\ncreated_at=7\nfuturo=1\n")
        val edited = VaultSecretDraft.editing(VaultSecretSummary("DB", original)).copy(requiresApproval = true).meta(now = 9)
        assertEquals("cli", edited.createdBy)
        assertEquals(7L, edited.createdAt)
        assertEquals(9L, edited.updatedAt)
        assertEquals(listOf("futuro=1"), edited.unknownLines)
        assertNull(VaultSecretDraft.editing(VaultSecretSummary("DB", original)).problem, "editar sin valor conserva el actual")
    }
}
