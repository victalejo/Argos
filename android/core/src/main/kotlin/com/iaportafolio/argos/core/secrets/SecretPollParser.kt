package com.iaportafolio.argos.core.secrets

/**
 * Port de `ArgosCore/Secrets/SecretRequest.swift` y de la validación de nombres y destinos de
 * `SecretDestination.swift`: lo que la sección `secrets` del sondeo trae del servidor (peticiones
 * de `argos-secret`, buzones de `save` e inventario). TODO es no confiable: se valida campo a campo.
 * Paridad: golden `secret-poll-parse` (`SecretPollParserTest`). La interfaz de Android (aprobar,
 * bóveda) queda pendiente; este formato ya es el compartido.
 *
 *     now <epoch del servidor>
 *     R<TAB><id><TAB>clave=valor        petición (`req/<id>.req`)
 *     B<TAB><id><TAB>clave=valor        buzón de `save` (`box/<id>.meta`)
 *     P<TAB><nombre><TAB><proyecto><TAB><destino><TAB><desde><TAB><1|0|-><TAB><origen>
 */
enum class SecretRequestOperation(val raw: String) {
    REQUEST("request"), EXEC("exec"), GENERATE("generate");

    companion object {
        fun from(raw: String?): SecretRequestOperation? = entries.firstOrNull { it.raw == raw }
    }
}

data class SecretRequest(
    val id: String,
    val operation: SecretRequestOperation,
    val names: List<String>,
    val into: String,
    val reason: String,
    val workingDirectory: String,
    val home: String,
    val createdAt: Long,
    val command: String,
    val length: Int,
)

data class SecretMailboxEntry(
    val id: String,
    val name: String,
    val reason: String,
    val workingDirectory: String,
    val createdAt: Long,
    val raw: Boolean,
)

data class SecretPlacement(
    val name: String,
    val project: String,
    /** Destino canónico (`env:.env`, `tmux`, `systemd:api.service`, `gh`, `file:…`). */
    val destination: String,
    val since: Long,
    val present: Boolean?,
    val origin: String,
)

data class SecretPollReading(
    val serverNow: Long?,
    val requests: List<SecretRequest>,
    val mailbox: List<SecretMailboxEntry>,
    val placements: List<SecretPlacement>,
)

object SecretName {
    const val MAX_LENGTH = 128
    private val pattern = Regex("^[A-Za-z_][A-Za-z0-9_]*$")

    fun isValid(name: String): Boolean = name.isNotEmpty() && name.length <= MAX_LENGTH && pattern.matches(name)
}

object SecretRequestId {
    private val pattern = Regex("^[a-z0-9-]{8,64}$")

    fun isValid(id: String): Boolean = pattern.matches(id) && !id.startsWith("-")
}

/** Validación de destinos (misma regla que `SecretDestination.parse` con base vacía). */
object SecretDestinationRule {
    private val component = Regex("^[A-Za-z0-9._@+-]+$")
    private val service = Regex("^[A-Za-z0-9@._-]+$")

    fun canonical(text: String): String? {
        val raw = text.trim()
        val colon = raw.indexOf(':')
        val kind = if (colon < 0) raw else raw.substring(0, colon)
        val argument = if (colon < 0) null else raw.substring(colon + 1)
        return when (kind) {
            "env" -> path(argument ?: ".env")?.let { "env:$it" }
            "file" -> argument?.let(::path)?.let { "file:$it" }
            "tmux" -> if (argument == null) "tmux" else null
            "gh" -> if (argument == null) "gh" else null
            "exec" -> if (argument == null) "exec" else null
            "systemd" -> argument?.let(::serviceName)?.let { "systemd:$it" }
            else -> null
        }
    }

    fun path(text: String): String? {
        if (text.startsWith("/") || text.startsWith("~")) return null
        val parts = text.split("/").filter { it != "." }
        if (parts.isEmpty()) return null
        for (part in parts) {
            val safe = part.isNotEmpty() && part != ".." && part.lowercase() != ".git" && !part.startsWith("-") &&
                part.toByteArray(Charsets.UTF_8).size <= 128 && component.matches(part)
            if (!safe) return null
        }
        val joined = parts.joinToString("/")
        return if (joined.toByteArray(Charsets.UTF_8).size <= 240) joined else null
    }

    fun serviceName(text: String): String? {
        if (text.isEmpty() || text.length > 100 || text.startsWith(".") || text.startsWith("-") || text.contains("..") ||
            !service.matches(text)
        ) return null
        return if (text.endsWith(".service")) text else "$text.service"
    }
}

object SecretPollParser {
    const val MAX_NAMES = 8
    const val TEXT_LIMIT = 300
    private val lengthRange = 16..256

    fun parse(lines: List<String>): SecretPollReading {
        var now: Long? = null
        val requestFields = linkedMapOf<String, MutableMap<String, String>>()
        val boxFields = linkedMapOf<String, MutableMap<String, String>>()
        val placements = mutableListOf<SecretPlacement>()
        for (line in lines) {
            if (line.startsWith("now ")) {
                now = line.substring(4).trim().toLongOrNull()
                continue
            }
            val parts = line.split("\t")
            when {
                parts.size == 3 && parts[0] == "R" -> append(parts, requestFields)
                parts.size == 3 && parts[0] == "B" -> append(parts, boxFields)
                parts.size == 7 && parts[0] == "P" -> placement(parts)?.let(placements::add)
            }
        }
        val requests = requestFields.mapNotNull { (id, fields) -> request(id, fields) }
            .sortedWith(compareBy<SecretRequest> { it.createdAt }.thenBy { it.id })
        val mailbox = boxFields.mapNotNull { (id, fields) -> mailbox(id, fields) }
            .sortedWith(compareBy<SecretMailboxEntry> { it.createdAt }.thenBy { it.id })
        return SecretPollReading(now, requests, mailbox, placements)
    }

    private fun append(parts: List<String>, target: MutableMap<String, MutableMap<String, String>>) {
        val id = parts[1]
        val equals = parts[2].indexOf('=')
        if (!SecretRequestId.isValid(id) || equals < 0) return
        val fields = target.getOrPut(id) { mutableMapOf() }
        fields.putIfAbsent(parts[2].substring(0, equals), parts[2].substring(equals + 1))
    }

    private fun request(id: String, fields: Map<String, String>): SecretRequest? {
        if (fields["v"] != "1") return null
        val operation = SecretRequestOperation.from(fields["op"]) ?: return null
        val names = names(fields["names"]) ?: return null
        val directory = absolutePath(fields["project"]) ?: return null
        val home = absolutePath(fields["home"]) ?: return null
        val created = fields["created"]?.toLongOrNull() ?: return null
        val into = fields["into"] ?: ""
        when (operation) {
            SecretRequestOperation.REQUEST -> if (names.size != 1 || into.isEmpty() || into == "exec") return null
            SecretRequestOperation.EXEC -> if (into != "exec" || (fields["cmd"] ?: "").isEmpty()) return null
            SecretRequestOperation.GENERATE -> if (names.size != 1 || into == "exec") return null
        }
        var length = 0
        if (operation == SecretRequestOperation.GENERATE) {
            val value = fields["length"]?.toIntOrNull() ?: return null
            if (value !in lengthRange) return null
            length = value
        }
        return SecretRequest(id, operation, names, into, text(fields["reason"]), directory, home, created, text(fields["cmd"]), length)
    }

    private fun mailbox(id: String, fields: Map<String, String>): SecretMailboxEntry? {
        if (fields["v"] != "1" || fields["op"] != "save") return null
        val names = names(fields["names"]) ?: return null
        if (names.size != 1) return null
        val directory = absolutePath(fields["project"]) ?: return null
        val created = fields["created"]?.toLongOrNull() ?: return null
        return SecretMailboxEntry(id, names[0], text(fields["reason"]), directory, created, fields["raw"] == "1")
    }

    private fun placement(parts: List<String>): SecretPlacement? {
        if (!SecretName.isValid(parts[1])) return null
        val project = absolutePath(parts[2]) ?: return null
        val canonical = SecretDestinationRule.canonical(parts[3]) ?: return null
        if (canonical != parts[3]) return null
        val since = parts[4].toLongOrNull() ?: return null
        val present = when (parts[5]) { "1" -> true; "0" -> false; else -> null }
        val origin = if (SecretName.isValid(parts[6])) parts[6] else parts[1]
        return SecretPlacement(parts[1], project, canonical, since, present, origin)
    }

    private fun names(text: String?): List<String>? {
        if (text == null) return null
        val names = text.split(" ").filter { it.isNotEmpty() }
        if (names.isEmpty() || names.size > MAX_NAMES || !names.all(SecretName::isValid) || names.toSet().size != names.size) return null
        return names
    }

    private fun absolutePath(text: String?): String? {
        if (text == null || !text.startsWith("/") || text.toByteArray(Charsets.UTF_8).size > 1024) return null
        if (text.any { it.code < 0x20 || it.code == 0x7F }) return null
        return text
    }

    private fun text(value: String?): String {
        val cleaned = (value ?: "").map { if (it.code < 0x20 || it.code == 0x7F) ' ' else it }.joinToString("")
        return cleaned.trim(' ', '\t').take(TEXT_LIMIT)
    }

    /** Texto canónico (golden `secret-poll-parse`). */
    fun canonical(reading: SecretPollReading): String {
        val lines = mutableListOf("now ${reading.serverNow ?: "-"}")
        for (r in reading.requests) {
            lines += listOf(
                "R", r.id, r.operation.raw, r.names.joinToString(","), r.into, r.reason, r.workingDirectory, r.home,
                r.createdAt.toString(), r.command, r.length.toString(),
            ).joinToString("|")
        }
        for (b in reading.mailbox) {
            lines += listOf("B", b.id, b.name, b.reason, b.workingDirectory, b.createdAt.toString(), if (b.raw) "raw" else "trim")
                .joinToString("|")
        }
        for (p in reading.placements) {
            val present = when (p.present) { true -> "1"; false -> "0"; null -> "-" }
            lines += listOf("P", p.name, p.project, p.destination, p.since.toString(), present, p.origin).joinToString("|")
        }
        return lines.joinToString("\n") + "\n"
    }
}
