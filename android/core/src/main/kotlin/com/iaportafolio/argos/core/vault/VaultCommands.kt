package com.iaportafolio.argos.core.vault

import com.iaportafolio.argos.core.ShellQuoting

/** Script `argos-secret` (port de `VaultScript.swift`): recurso copiado de la salida Swift (golden `vault-script`). */
object VaultScript {
    const val VERSION = 1
    const val INSTALLED_RELATIVE_PATH = ".config/argos/bin/argos-secret"
    const val DIRECTORY = ".config/argos/vault"
    const val HEADER_RELATIVE_PATH = ".config/argos/vault/vault.json"
    const val PROCESS_NAME = "argos-secret"

    val source: String by lazy {
        checkNotNull(VaultScript::class.java.getResource("/argos-vault/argos-secret.sh")) { "falta el recurso argos-secret.sh" }
            .readText(Charsets.UTF_8)
    }

    fun valueRelativePath(name: String): String = "$DIRECTORY/secrets/$name/value"
}

/** Comandos de la app para la bóveda (port de `VaultCommands.swift`; goldens `vault-*`). */
object VaultCommands {
    const val OK_PREFIX = "ARGOS_VAULT_OK"

    private fun posixShell(script: String): String = "sh -c " + ShellQuoting.singleQuoted(script)

    fun command(mode: String, arguments: List<String> = emptyList()): String =
        (listOf(posixShell(VaultScript.source), VaultScript.PROCESS_NAME, mode) + arguments.map(ShellQuoting::singleQuoted))
            .joinToString(" ")

    fun status(): String = command("status")
    fun lock(): String = command("lock")

    /** Los modos con stdin responden con UNA línea; stderr se une a stdout para que llegue. */
    fun unlock(): String = command("unlock") + " 2>&1"
    fun dump(): String = command("dump")
    fun audit(limit: Int): String = command("audit", listOf(maxOf(1, limit).toString()))
    fun store(name: String, isNew: Boolean): String = command("store", if (isNew) listOf(name, "--new") else listOf(name)) + " 2>&1"
    fun delete(name: String): String = command("delete", listOf(name))

    fun grant(name: String, expiresAt: Long, uses: VaultGrantUses, signature: String, requestID: String?): String =
        command("grant", listOf(name, expiresAt.toString(), uses.rawValue, signature) + listOfNotNull(requestID))

    fun deny(requestID: String): String = command("deny", listOf(requestID))

    fun markInstalledExecutable(): String = "chmod 700 \"\$HOME/${VaultScript.INSTALLED_RELATIVE_PATH}\""

    /** Sección del sondeo: solicitudes de aprobación pendientes. */
    const val POLL_COMMAND = "{ d=\"\$HOME/.config/argos/vault/requests\"; if [ -d \"\$d\" ]; then " +
        "find \"\$d\" -type f -mmin +60 -exec rm -f {} + 2>/dev/null; " +
        "for f in \"\$d\"/*; do [ -f \"\$f\" ] && head -n 1 \"\$f\"; done; fi; :; }"

    /** stdin de `store`: meta, `--`, el archivo de valor y `end`. */
    fun storeInput(meta: VaultSecretMeta, valueFile: String): ByteArray {
        var text = meta.serialized() + "--\n" + valueFile
        if (!text.endsWith("\n")) text += "\n"
        return (text + "end\n").toByteArray()
    }
}
