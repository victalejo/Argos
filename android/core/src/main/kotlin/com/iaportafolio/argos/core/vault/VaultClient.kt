package com.iaportafolio.argos.core.vault

data class VaultCommandOutput(val stdout: String, val stderr: String, val exitCode: Int)

/** Primitivas que necesita [VaultClient] (port de `VaultTransport`); lo implementa el servicio SSH. */
interface VaultTransport {
    /** Ejecuta un comando de [VaultCommands]. No lanza por el código de salida. */
    suspend fun runVaultCommand(command: String): VaultCommandOutput

    /** Ejecuta [command] con [input] por stdin y devuelve la primera línea con `ARGOS_VAULT_`. */
    suspend fun runVaultCommand(command: String, input: ByteArray): String

    /** Contenido de un archivo de la bóveda (relativo a `$HOME`), o `""` si no existe. */
    suspend fun readVaultFile(relativePath: String): String

    /** Escribe `vault.json`; con [onlyIfAbsent], `false` sin escribir si ya existe. */
    suspend fun writeVaultHeader(text: String, onlyIfAbsent: Boolean): Boolean

    /** Sube `argos-secret` a `~/.config/argos/bin/` (700). */
    suspend fun installVaultScript()

    /** Deja los hooks de la bóveda en `~/.claude/settings.json`. */
    suspend fun installVaultHooks()
}

/**
 * Operaciones de la bóveda de un servidor (port de `VaultClient.swift`). Los valores se cifran
 * y descifran SIEMPRE en el dispositivo; la frase maestra nunca sale de él.
 */
class VaultClient(private val service: VaultTransport) {

    companion object {
        const val DEFAULT_UNLOCK_SECONDS = 8 * 3600L
        const val MINIMUM_PASSPHRASE_LENGTH = 12

        private fun nowSeconds(): Long = System.currentTimeMillis() / 1000

        fun serverError(output: VaultCommandOutput): VaultException {
            val detail = output.stderr.trim()
            return VaultException(VaultError.SERVER, if (detail.isEmpty()) output.exitCode.toString() else detail.take(300))
        }

        fun replyError(reply: String): VaultException {
            if (reply.contains("ARGOS_VAULT_NO_OPENSSL")) return VaultException(VaultError.NO_OPENSSL)
            val detail = reply.replace("argos-secret:", "").replace("ARGOS_VAULT_ERROR", "").trim(' ', '\t')
            return VaultException(VaultError.SERVER, detail.ifEmpty { reply })
        }

        private fun checkCommon(output: VaultCommandOutput) {
            if (output.stderr.contains("ARGOS_VAULT_NO_OPENSSL")) throw VaultException(VaultError.NO_OPENSSL)
        }

        private fun isOk(reply: String): Boolean = reply == VaultCommands.OK_PREFIX || reply.startsWith(VaultCommands.OK_PREFIX + " ")
    }

    suspend fun header(): VaultHeader? = VaultHeader.parse(service.readVaultFile(VaultScript.HEADER_RELATIVE_PATH))

    suspend fun create(passphrase: String, now: Long = nowSeconds(), iterations: Int = VaultCrypto.PASSPHRASE_ITERATIONS): ByteArray {
        if (passphrase.length < MINIMUM_PASSPHRASE_LENGTH) throw VaultException(VaultError.WEAK_PASSPHRASE)
        val (header, master) = VaultHeader.create(passphrase, now, iterations)
        if (!service.writeVaultHeader(header.serialized(), onlyIfAbsent = true)) throw VaultException(VaultError.ALREADY_INITIALIZED)
        service.installVaultScript()
        return master
    }

    suspend fun master(passphrase: String): ByteArray {
        val header = header() ?: throw VaultException(VaultError.NOT_INITIALIZED)
        return header.unlock(passphrase) ?: throw VaultException(VaultError.WRONG_PASSPHRASE)
    }

    suspend fun matches(master: ByteArray): Boolean {
        val header = header() ?: throw VaultException(VaultError.NOT_INITIALIZED)
        return VaultKeys(master).keyID == header.keyID
    }

    suspend fun status(): VaultLockState {
        val output = service.runVaultCommand(VaultCommands.status())
        checkCommon(output)
        return VaultLockState.parse(output.stdout) ?: throw serverError(output)
    }

    /** Deja la clave de trabajo en el servidor hasta `now + seconds`. Devuelve la caducidad. */
    suspend fun unlock(master: ByteArray, seconds: Long = DEFAULT_UNLOCK_SECONDS, now: Long = nowSeconds()): Long {
        val expires = now + maxOf(60L, seconds)
        service.installVaultScript()
        service.installVaultHooks()
        val reply = service.runVaultCommand(VaultCommands.unlock(), VaultCrypto.unlockPayload(VaultKeys(master), expires))
        if (!isOk(reply)) throw replyError(reply)
        return expires
    }

    suspend fun lock() {
        val output = service.runVaultCommand(VaultCommands.lock())
        checkCommon(output)
        if (output.exitCode != 0) throw serverError(output)
    }

    suspend fun list(): List<VaultSecretSummary> {
        val output = service.runVaultCommand(VaultCommands.dump())
        checkCommon(output)
        if (output.exitCode != 0) throw serverError(output)
        return VaultSecretSummary.parseDump(output.stdout) ?: throw serverError(output)
    }

    suspend fun store(name: String, value: ByteArray, meta: VaultSecretMeta, master: ByteArray, isNew: Boolean) {
        if (!VaultSecretName.isValid(name)) throw VaultException(VaultError.INVALID_NAME, name)
        if (!meta.isWritable) throw VaultException(VaultError.INVALID_META)
        storeSealed(name, VaultCrypto.sealValue(value, VaultKeys(master)), meta, isNew)
    }

    suspend fun updateMeta(name: String, meta: VaultSecretMeta) {
        if (!VaultSecretName.isValid(name)) throw VaultException(VaultError.INVALID_NAME, name)
        if (!meta.isWritable) throw VaultException(VaultError.INVALID_META)
        val valueFile = service.readVaultFile(VaultScript.valueRelativePath(name))
        if (!valueFile.startsWith(VaultCrypto.VALUE_HEADER)) throw VaultException(VaultError.CORRUPT_VALUE, name)
        storeSealed(name, valueFile, meta, isNew = false)
    }

    suspend fun reveal(name: String, master: ByteArray): ByteArray {
        if (!VaultSecretName.isValid(name)) throw VaultException(VaultError.INVALID_NAME, name)
        val valueFile = service.readVaultFile(VaultScript.valueRelativePath(name))
        return try {
            VaultCrypto.openValue(valueFile, VaultKeys(master))
        } catch (_: VaultCryptoException) {
            throw VaultException(VaultError.CORRUPT_VALUE, name)
        }
    }

    suspend fun delete(name: String) {
        if (!VaultSecretName.isValid(name)) throw VaultException(VaultError.INVALID_NAME, name)
        val output = service.runVaultCommand(VaultCommands.delete(name))
        checkCommon(output)
        if (output.exitCode != 0) throw serverError(output)
    }

    suspend fun approve(request: VaultApprovalRequest, master: ByteArray, uses: VaultGrantUses, seconds: Long = 3600, now: Long = nowSeconds()) {
        if (!VaultSecretName.isValid(request.name)) throw VaultException(VaultError.INVALID_NAME, request.name)
        val validity = if (uses == VaultGrantUses.ONCE) VaultGrantUses.ONCE_VALIDITY_SECONDS else maxOf(60L, seconds)
        val expires = now + validity
        val signature = VaultCrypto.grantSignature(VaultKeys(master), request.name, expires, uses)
        val output = service.runVaultCommand(VaultCommands.grant(request.name, expires, uses, signature, request.id))
        if (output.exitCode != 0 || !output.stdout.contains(VaultCommands.OK_PREFIX)) throw serverError(output)
    }

    suspend fun pendingRequests(): List<VaultApprovalRequest> {
        val output = service.runVaultCommand(VaultCommands.POLL_COMMAND)
        if (output.exitCode != 0) throw serverError(output)
        return VaultApprovalRequest.parse(output.stdout.split("\n").filter { it.isNotEmpty() })
    }

    suspend fun deny(request: VaultApprovalRequest) {
        val output = service.runVaultCommand(VaultCommands.deny(request.id))
        if (output.exitCode != 0) throw serverError(output)
    }

    suspend fun audit(limit: Int = 200): List<VaultAuditEntry> {
        val output = service.runVaultCommand(VaultCommands.audit(limit))
        checkCommon(output)
        if (output.exitCode != 0) throw serverError(output)
        return VaultAuditEntry.parse(output.stdout)
    }

    private suspend fun storeSealed(name: String, valueFile: String, meta: VaultSecretMeta, isNew: Boolean) {
        val reply = service.runVaultCommand(VaultCommands.store(name, isNew), VaultCommands.storeInput(meta, valueFile))
        if (reply.contains("ARGOS_VAULT_EXISTS")) throw VaultException(VaultError.EXISTS, name)
        if (!isOk(reply)) throw replyError(reply)
    }
}
