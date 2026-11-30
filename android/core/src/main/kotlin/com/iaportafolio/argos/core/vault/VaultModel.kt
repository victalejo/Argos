package com.iaportafolio.argos.core.vault

import com.iaportafolio.argos.core.agent.SwiftJson
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import java.util.Base64

/** Nombres válidos (los mismos que acepta el script): letra inicial, letras, dígitos o `_`, hasta 64. */
object VaultSecretName {
    const val MAX_LENGTH = 64
    private val pattern = Regex("[A-Za-z][A-Za-z0-9_]{0,63}")

    fun isValid(name: String): Boolean = pattern.matches(name)
}

/** Alcance de un secreto: todo el servidor o una lista de carpetas. */
sealed interface VaultScope {
    data object Global : VaultScope
    data class Projects(val paths: List<String>) : VaultScope
}

/**
 * `secrets/<NOMBRE>/meta` (port de `VaultSecretMeta`): líneas `clave=valor` que también lee el
 * script. Conserva las líneas que no entiende.
 */
data class VaultSecretMeta(
    val scope: VaultScope,
    val requiresApproval: Boolean = false,
    val createdBy: String = "user",
    val createdAt: Long,
    val updatedAt: Long = createdAt,
    val description: String = "",
    val unknownLines: List<String> = emptyList(),
) {
    val projectPaths: List<String> get() = (scope as? VaultScope.Projects)?.paths ?: emptyList()

    /** Sin saltos de línea y, con alcance por proyectos, al menos uno y ninguno vacío. */
    val isWritable: Boolean
        get() {
            val fields = listOf(createdBy, description) + projectPaths
            if (fields.any { field -> field.any { it in NEWLINES } }) return false
            val projects = scope as? VaultScope.Projects ?: return true
            return projects.paths.isNotEmpty() && projects.paths.all { it.isNotEmpty() }
        }

    fun serialized(): String {
        val lines = mutableListOf(HEADER)
        when (scope) {
            VaultScope.Global -> lines += "scope=global"
            is VaultScope.Projects -> {
                lines += "scope=project"
                lines += scope.paths.map { "project=$it" }
            }
        }
        lines += "approval=${if (requiresApproval) 1 else 0}"
        lines += "created_by=$createdBy"
        lines += "created_at=$createdAt"
        lines += "updated_at=$updatedAt"
        if (description.isNotEmpty()) lines += "description=$description"
        lines += unknownLines
        return lines.joinToString("\n") + "\n"
    }

    companion object {
        const val HEADER = "# argos-vault-meta 1"
        private const val NEWLINES = "\n\r\u000B\u000C\u0085  "
        private val KNOWN = setOf("scope", "project", "approval", "created_by", "created_at", "updated_at", "description")

        fun parse(text: String): VaultSecretMeta {
            var scope = "project"
            val projects = mutableListOf<String>()
            var approval = false
            var createdBy = ""
            var createdAt = 0L
            var updatedAt = 0L
            var description = ""
            val unknown = mutableListOf<String>()
            for (line in text.split("\n").filter { it.isNotEmpty() }) {
                if (line == HEADER) continue
                val equals = line.indexOf('=')
                if (equals < 0 || line.startsWith("#")) {
                    unknown += line
                    continue
                }
                val value = line.substring(equals + 1)
                when (line.substring(0, equals)) {
                    "scope" -> scope = value
                    "project" -> projects += value
                    "approval" -> approval = value == "1"
                    "created_by" -> createdBy = value
                    "created_at" -> createdAt = value.toLongOrNull() ?: 0L
                    "updated_at" -> updatedAt = value.toLongOrNull() ?: 0L
                    "description" -> description = value
                    else -> unknown += line
                }
            }
            return VaultSecretMeta(
                scope = if (scope == "global") VaultScope.Global else VaultScope.Projects(projects),
                requiresApproval = approval, createdBy = createdBy, createdAt = createdAt, updatedAt = updatedAt,
                description = description,
                unknownLines = unknown.filter { line ->
                    val equals = line.indexOf('=')
                    equals < 0 || line.substring(0, equals) !in KNOWN
                },
            )
        }
    }
}

data class VaultSecretSummary(val name: String, val meta: VaultSecretMeta) {
    companion object {
        /** Salida de `argos-secret dump`; `null` si está cortada (sin `@@end`). */
        fun parseDump(output: String): List<VaultSecretSummary>? {
            val result = mutableListOf<VaultSecretSummary>()
            var current: String? = null
            val body = mutableListOf<String>()
            fun flush() {
                current?.takeIf(VaultSecretName::isValid)?.let { result += VaultSecretSummary(it, VaultSecretMeta.parse(body.joinToString("\n"))) }
                body.clear()
            }
            for (line in output.split("\n")) {
                when {
                    line == "@@end" -> {
                        flush()
                        return result.sortedBy { it.name }
                    }
                    line.startsWith("@@ ") -> {
                        flush()
                        current = line.substring(3)
                    }
                    current != null -> body += line
                }
            }
            return null
        }
    }
}

/** Estado del desbloqueo en el servidor. */
sealed interface VaultLockState {
    data object Locked : VaultLockState
    data class Unlocked(val expiresAt: Long, val keyID: String) : VaultLockState

    companion object {
        fun parse(output: String): VaultLockState? {
            for (raw in output.split("\n").filter { it.isNotEmpty() }) {
                val parts = raw.split(" ").filter { it.isNotEmpty() }
                if (parts.firstOrNull() == "ARGOS_VAULT_LOCKED") return Locked
                if (parts.size == 3 && parts[0] == "ARGOS_VAULT_UNLOCKED") {
                    parts[1].toLongOrNull()?.let { return Unlocked(it, parts[2]) }
                }
            }
            return null
        }
    }
}

/** Una línea de `audit.log`. */
data class VaultAuditEntry(val timestamp: Long, val action: String, val name: String, val result: String, val directory: String) {
    companion object {
        fun parse(output: String): List<VaultAuditEntry> = output.split("\n").filter { it.isNotEmpty() }.mapNotNull { line ->
            val fields = line.split("\t")
            val timestamp = fields.getOrNull(0)?.toLongOrNull()
            if (fields.size < 5 || timestamp == null) null
            else VaultAuditEntry(timestamp, fields[1], fields[2], fields[3], fields.drop(4).joinToString("\t"))
        }
    }
}

/** Cuánto dura una aprobación. */
enum class VaultGrantUses(val rawValue: String) {
    ONCE("once"),
    TIME("time");

    companion object {
        const val ONCE_VALIDITY_SECONDS = 600L
    }
}

/** Un agente pidió usar un secreto con aprobación (`requests/<id>`). */
data class VaultApprovalRequest(val id: String, val name: String, val action: String, val createdAt: Long, val directory: String) {

    /** ¿Se pidió desde dentro del proyecto `projectPath` (`~/x` o absoluta)? */
    fun isInside(projectPath: String): Boolean {
        var path = projectPath.trim(' ', '\t')
        while (path.length > 1 && path.endsWith("/")) path = path.dropLast(1)
        if (path.startsWith("~/")) {
            val relative = "/" + path.drop(2)
            return directory.endsWith(relative) || directory.contains("$relative/")
        }
        return directory == path || directory.startsWith("$path/")
    }

    companion object {
        private val idCharacters = Regex("[A-Za-z0-9._]+")

        fun parse(lines: List<String>): List<VaultApprovalRequest> = lines.mapNotNull { line ->
            val fields = line.split("\t")
            val createdAt = fields.getOrNull(3)?.toLongOrNull()
            if (fields.size < 5 || createdAt == null || !VaultSecretName.isValid(fields[1]) ||
                !fields[0].startsWith(fields[1] + ".") || !idCharacters.matches(fields[0])
            ) {
                null
            } else {
                VaultApprovalRequest(fields[0], fields[1], fields[2], createdAt, fields.drop(4).joinToString("\t"))
            }
        }.sortedWith(compareBy({ it.createdAt }, { it.id }))
    }
}

/**
 * `vault.json` (port de `VaultHeader`): la clave maestra envuelta con la frase maestra.
 * Conserva las claves desconocidas al reescribir.
 */
data class VaultHeader(
    val keyID: String,
    val iterations: Int,
    val salt: ByteArray,
    val wrappedKey: ByteArray,
    val createdAt: Long,
    val extra: Map<String, JsonElement> = emptyMap(),
) {
    /** Clave maestra, o `null` si la frase no es la correcta. */
    fun unlock(passphrase: String): ByteArray? {
        val master = VaultCrypto.unwrap(wrappedKey, VaultCrypto.passphraseKey(passphrase, salt, iterations)) ?: return null
        return master.takeIf { VaultKeys(it).keyID == keyID }
    }

    fun changingPassphrase(master: ByteArray, passphrase: String): VaultHeader =
        make(master, passphrase, createdAt, iterations).copy(extra = extra)

    fun serialized(): String {
        val fields = extra + mapOf(
            "format" to JsonPrimitive(FORMAT),
            "version" to JsonPrimitive(VERSION),
            "keyId" to JsonPrimitive(keyID),
            "kdf" to JsonObject(
                mapOf(
                    "name" to JsonPrimitive("pbkdf2-sha256"),
                    "iterations" to JsonPrimitive(iterations),
                    "salt" to JsonPrimitive(Base64.getEncoder().encodeToString(salt)),
                ),
            ),
            "wrappedKey" to JsonPrimitive(Base64.getEncoder().encodeToString(wrappedKey)),
            "createdAt" to JsonPrimitive(createdAt),
        )
        return SwiftJson.pretty(JsonObject(fields), escapeSlashes = false, numbers = SwiftJson.Numbers.SHORTEST) + "\n"
    }

    override fun equals(other: Any?): Boolean = other is VaultHeader && other.keyID == keyID &&
        other.salt.contentEquals(salt) && other.wrappedKey.contentEquals(wrappedKey) && other.iterations == iterations &&
        other.createdAt == createdAt && other.extra == extra
    override fun hashCode(): Int = keyID.hashCode()

    companion object {
        const val FORMAT = "argos-vault"
        const val VERSION = 1
        private val KNOWN = setOf("format", "version", "keyId", "kdf", "wrappedKey", "createdAt")

        fun create(passphrase: String, createdAt: Long, iterations: Int = VaultCrypto.PASSPHRASE_ITERATIONS): Pair<VaultHeader, ByteArray> {
            val master = VaultCrypto.newMasterKey()
            return make(master, passphrase, createdAt, iterations) to master
        }

        fun make(master: ByteArray, passphrase: String, createdAt: Long, iterations: Int): VaultHeader {
            val salt = VaultCrypto.randomBytes(16)
            val key = VaultCrypto.passphraseKey(passphrase, salt, iterations)
            return VaultHeader(VaultKeys(master).keyID, iterations, salt, VaultCrypto.wrap(master, key), createdAt)
        }

        /** `null` si está vacío; lanza [VaultException] si está dañado o es de un formato más nuevo. */
        fun parse(text: String): VaultHeader? {
            if (text.isBlank()) return null
            val obj = runCatching { Json.parseToJsonElement(text) }.getOrNull() as? JsonObject
                ?: throw VaultException(VaultError.CORRUPT_HEADER)
            val format = obj.string("format")
            val version = obj.int("version")
            if (format != FORMAT || version == null) throw VaultException(VaultError.CORRUPT_HEADER)
            if (version > VERSION) throw VaultException(VaultError.NEWER_FORMAT)
            val kdf = obj["kdf"] as? JsonObject
            val iterations = kdf?.int("iterations")
            val salt = kdf?.string("salt")?.let { decode(it) }
            val wrapped = obj.string("wrappedKey")?.let { decode(it) }
            val keyID = obj.string("keyId")
            if (keyID == null || kdf == null || kdf.string("name") != "pbkdf2-sha256" || iterations == null || iterations !in 1..10_000_000 ||
                salt == null || wrapped == null
            ) {
                throw VaultException(VaultError.CORRUPT_HEADER)
            }
            return VaultHeader(keyID, iterations, salt, wrapped, obj.long("createdAt") ?: 0L, obj.filterKeys { it !in KNOWN })
        }

        private fun decode(text: String): ByteArray? = runCatching { Base64.getDecoder().decode(text) }.getOrNull()

        private fun JsonObject.string(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content

        private fun JsonObject.int(key: String): Int? = (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull

        private fun JsonObject.long(key: String): Long? = (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.longOrNull
    }
}

/** Un proyecto que se puede elegir como alcance de un secreto. */
data class VaultProjectChoice(val name: String, val path: String)
