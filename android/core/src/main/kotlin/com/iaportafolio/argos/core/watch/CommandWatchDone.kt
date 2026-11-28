package com.iaportafolio.argos.core.watch

/**
 * Un aviso de «Avísame cuando termine» ya terminado (port de
 * `ArgosCore/CommandWatch/CommandWatchDone.swift`): el `.done` que escribe `watch.sh` en
 * `~/.config/argos/watch/`, leído en la sección `watches` del sondeo. Formato compartido con
 * Apple (golden `command-watch-done`):
 *
 * ```
 * argos-watch 1
 * id=<8–32 hex>
 * reason=done|closed|timeout
 * exit=<código o vacío>
 * session=… window=… command=… started=<epoch> finished=<epoch>
 * ```
 *
 * El servidor no es de fiar: se validan id, números y motivo, y el texto se sanea (controles,
 * marcas bidi) y se recorta. La interfaz de Android llegará después.
 */
data class CommandWatchDone(
    val id: String,
    val reason: Reason,
    val exitCode: Int?,
    val session: String,
    val window: Int?,
    val command: String,
    /** Segundos desde 1970. */
    val started: Long?,
    val finished: Long,
) {
    enum class Reason(val raw: String) { DONE("done"), CLOSED("closed"), TIMEOUT("timeout") }

    val durationSeconds: Long? get() = started?.let { finished - it }?.takeIf { it >= 0 }

    /** Terminó con un código distinto de 0. */
    val failed: Boolean get() = reason == Reason.DONE && (exitCode ?: 0) != 0

    /** Resumen corto y seguro de la orden. */
    val title: String get() = CommandWatchText.summary(command)

    companion object {
        const val FORMAT_VERSION = 1
        const val MAX_TEXT_LENGTH = 300

        fun isValidId(text: String): Boolean =
            text.length in 8..32 && text.all { it in '0'..'9' || it in 'a'..'f' }

        /** Un `.done`. [expectedId]: el id del nombre del archivo (debe coincidir). */
        fun parse(text: String, expectedId: String? = null): CommandWatchDone? {
            val lines = text.split("\n", "\r\n", "\r")
            val header = lines.firstOrNull()?.split(" ") ?: return null
            if (header.size != 2 || header[0] != "argos-watch") return null
            val version = header[1].toIntOrNull() ?: return null
            if (version < 1 || version > FORMAT_VERSION) return null
            val fields = HashMap<String, String>()
            for (line in lines.drop(1)) {
                val equal = line.indexOf('=')
                if (equal < 0) continue
                fields.putIfAbsent(line.substring(0, equal), line.substring(equal + 1))
            }
            val id = fields["id"]?.takeIf(::isValidId) ?: return null
            if (expectedId != null && expectedId != id) return null
            val reason = Reason.entries.firstOrNull { it.raw == fields["reason"] } ?: return null
            val finished = fields["finished"]?.let(::epoch) ?: return null
            return CommandWatchDone(
                id = id,
                reason = reason,
                exitCode = fields["exit"]?.takeIf { it.length <= 3 }?.toIntOrNull()?.takeIf { it in 0..255 },
                session = CommandWatchText.clean(fields["session"].orEmpty(), 200),
                window = fields["window"]?.toIntOrNull()?.takeIf { it in 0 until 100_000 },
                command = CommandWatchText.clean(fields["command"].orEmpty(), MAX_TEXT_LENGTH),
                started = fields["started"]?.let(::epoch)?.takeIf { it <= finished },
                finished = finished,
            )
        }

        /** Avisos de la sección del sondeo (`@@watch <id>` + archivo); un id repetido cuenta una vez. */
        fun parsePollLines(lines: List<String>): List<CommandWatchDone> {
            val result = ArrayList<CommandWatchDone>()
            val seen = HashSet<String>()
            var currentId: String? = null
            val body = ArrayList<String>()
            fun flush() {
                val id = currentId
                if (id != null) {
                    parse(body.joinToString("\n"), id)?.let { if (seen.add(it.id)) result.add(it) }
                }
                body.clear()
            }
            for (line in lines) {
                if (line.startsWith("@@watch ")) {
                    flush()
                    currentId = line.removePrefix("@@watch ").trim()
                } else if (currentId != null) {
                    body.add(line)
                }
            }
            flush()
            return result
        }

        private fun epoch(text: String): Long? =
            text.takeIf { it.length <= 12 }?.toLongOrNull()?.takeIf { it > 0 }
    }
}

/** Saneado y resumen del texto que llega del servidor (como `CommandWatchText` de Apple). */
object CommandWatchText {

    private val bidi = setOf(
        0x061C, 0x200B, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
        0x2066, 0x2067, 0x2068, 0x2069, 0xFEFF,
    )

    /** Sin controles ni marcas bidi, espacios seguidos en uno y como mucho [limit] caracteres. */
    fun clean(text: String, limit: Int): String {
        val out = StringBuilder()
        var lastWasSpace = false
        var index = 0
        while (index < text.length) {
            val cp = text.codePointAt(index)
            index += Character.charCount(cp)
            if (cp in bidi) continue
            if (Character.isISOControl(cp) || Character.isWhitespace(cp) || Character.isSpaceChar(cp)) {
                if (!lastWasSpace) out.append(' ')
                lastWasSpace = true
            } else {
                out.appendCodePoint(cp)
                lastWasSpace = false
            }
        }
        val cleaned = out.toString().trim(' ')
        if (cleaned.codePointCount(0, cleaned.length) <= limit) return cleaned
        return cleaned.substring(0, cleaned.offsetByCodePoints(0, limit))
    }

    /** Programa (sin ruta) y sus primeras palabras corrientes: `TOKEN=x make build` → `make build`. */
    fun summary(command: String, maxWords: Int = 3, maxLength: Int = 60): String {
        val words = command.split(' ').filter { it.isNotEmpty() }.dropWhile(::isAssignment)
        val program = words.firstOrNull() ?: return ""
        val kept = arrayListOf(program.substringAfterLast('/'))
        for (word in words.drop(1)) {
            if (kept.size >= maxWords || !isPlainWord(word)) break
            kept.add(word)
        }
        val text = kept.joinToString(" ")
        return if (text.length > maxLength) text.take(maxLength - 1) + "…" else text
    }

    private fun isAssignment(word: String): Boolean {
        val equal = word.indexOf('=')
        return equal > 0 && word.substring(0, equal).all { it.isLetterOrDigit() || it == '_' }
    }

    private fun isPlainWord(word: String): Boolean {
        val first = word.firstOrNull() ?: return false
        return first.isLetter() && word.length <= 24 && word.all { it.isLetterOrDigit() || it in "-_:." }
    }
}
