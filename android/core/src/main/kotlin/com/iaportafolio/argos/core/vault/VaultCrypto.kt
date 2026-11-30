package com.iaportafolio.argos.core.vault

import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.PKCS5S2ParametersGenerator
import org.bouncycastle.crypto.params.KeyParameter
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.SecureRandom
import java.text.Normalizer
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Fallos de la cripto de la bóveda (port de `VaultCryptoError`). */
class VaultCryptoException(val kind: Kind) : Exception(kind.name) {
    enum class Kind { MALFORMED_VALUE, WRONG_KEY, INTEGRITY, CIPHER }
}

/**
 * Claves de trabajo derivadas de la clave maestra (port de `VaultKeys`): la contraseña de
 * `openssl enc` (64 hex), la clave del MAC (32 bytes) y el identificador público (16 hex).
 */
class VaultKeys(master: ByteArray) {
    val encryptionPassword: String
    val macKey: ByteArray
    val keyID: String

    init {
        require(master.size == VaultCrypto.MASTER_KEY_LENGTH) { "la clave maestra tiene 32 bytes" }
        encryptionPassword = VaultCrypto.hex(VaultCrypto.hmac(master, "argos-vault-enc".toByteArray()))
        macKey = VaultCrypto.hmac(master, "argos-vault-mac".toByteArray())
        keyID = VaultCrypto.hex(VaultCrypto.hmac(master, "argos-vault-id".toByteArray())).take(16)
    }

    /** Bloques de 64 bytes del HMAC (clave rellenada con ceros XOR 0x36 / 0x5c). */
    val macPads: Pair<ByteArray, ByteArray>
        get() {
            val padded = macKey.copyOf(64)
            return ByteArray(64) { (padded[it].toInt() xor 0x36).toByte() } to
                ByteArray(64) { (padded[it].toInt() xor 0x5c).toByte() }
        }

    override fun equals(other: Any?): Boolean =
        other is VaultKeys && other.keyID == keyID && other.encryptionPassword == encryptionPassword
    override fun hashCode(): Int = keyID.hashCode()
}

/**
 * Criptografía de la bóveda (port de `ArgosCore/Vault/VaultCrypto.swift`), compatible con el
 * script del servidor: `openssl enc -aes-256-cbc -salt -pbkdf2 -iter 10000 -md sha256` más
 * HMAC-SHA256 del texto cifrado, y la clave maestra envuelta con AES-GCM bajo la frase.
 * PBKDF2 va con BouncyCastle sobre los bytes UTF-8 (igual en la JVM y en Android).
 */
object VaultCrypto {
    const val MASTER_KEY_LENGTH = 32
    const val VALUE_ITERATIONS = 10_000
    const val PASSPHRASE_ITERATIONS = 600_000
    const val VALUE_HEADER = "argos-vault-value 1"
    private val SALTED_MAGIC = "Salted__".toByteArray()
    private val random = SecureRandom()

    fun randomBytes(count: Int): ByteArray = ByteArray(count).also { random.nextBytes(it) }

    fun newMasterKey(): ByteArray = randomBytes(MASTER_KEY_LENGTH)

    // MARK: Valores

    /** Archivo `value` (4 líneas). [salt] solo se fija en los tests y goldens. */
    fun sealValue(plaintext: ByteArray, keys: VaultKeys, salt: ByteArray? = null): String {
        val usedSalt = salt ?: randomBytes(8)
        require(usedSalt.size == 8)
        val derived = pbkdf2(keys.encryptionPassword.toByteArray(), usedSalt, VALUE_ITERATIONS, 48)
        val encrypted = aesCbc(Cipher.ENCRYPT_MODE, plaintext, derived.copyOfRange(0, 32), derived.copyOfRange(32, 48))
        val ciphertext = SALTED_MAGIC + usedSalt + encrypted
        val mac = hmac(keys.macKey, ciphertext)
        return "$VALUE_HEADER\nkeyid=${keys.keyID}\nmac=${hex(mac)}\n${Base64.getEncoder().encodeToString(ciphertext)}\n"
    }

    fun openValue(file: String, keys: VaultKeys): ByteArray {
        val lines = file.split("\n")
        val ciphertext = if (lines.size >= 4) runCatching { Base64.getDecoder().decode(lines[3]) }.getOrNull() else null
        if (lines.size < 4 || lines[0] != VALUE_HEADER || !lines[1].startsWith("keyid=") || !lines[2].startsWith("mac=") ||
            ciphertext == null || ciphertext.size <= 16 || !ciphertext.copyOfRange(0, 8).contentEquals(SALTED_MAGIC)
        ) {
            throw VaultCryptoException(VaultCryptoException.Kind.MALFORMED_VALUE)
        }
        if (lines[1].removePrefix("keyid=") != keys.keyID) throw VaultCryptoException(VaultCryptoException.Kind.WRONG_KEY)
        val expected = fromHex(lines[2].removePrefix("mac="))
        if (expected == null || !MessageDigest.isEqual(expected, hmac(keys.macKey, ciphertext))) {
            throw VaultCryptoException(VaultCryptoException.Kind.INTEGRITY)
        }
        val derived = pbkdf2(keys.encryptionPassword.toByteArray(), ciphertext.copyOfRange(8, 16), VALUE_ITERATIONS, 48)
        return try {
            aesCbc(Cipher.DECRYPT_MODE, ciphertext.copyOfRange(16, ciphertext.size), derived.copyOfRange(0, 32), derived.copyOfRange(32, 48))
        } catch (_: GeneralSecurityException) {
            throw VaultCryptoException(VaultCryptoException.Kind.INTEGRITY)
        }
    }

    // MARK: Desbloqueo y aprobaciones

    /** Lo que recibe `argos-secret unlock` por stdin (nunca por argumentos). */
    fun unlockPayload(keys: VaultKeys, expiresAt: Long): ByteArray {
        val (inner, outer) = keys.macPads
        val encoder = Base64.getEncoder()
        return ("key=${keys.encryptionPassword}\nkeyid=${keys.keyID}\n" +
            "ipad=${encoder.encodeToString(inner)}\nopad=${encoder.encodeToString(outer)}\n" +
            "expires=$expiresAt\nend\n").toByteArray()
    }

    /** Firma de una concesión: HMAC de `argos-vault-grant\nNOMBRE\nCADUCIDAD\nUSOS\n`. */
    fun grantSignature(keys: VaultKeys, name: String, expiresAt: Long, uses: VaultGrantUses): String =
        hex(hmac(keys.macKey, "argos-vault-grant\n$name\n$expiresAt\n${uses.rawValue}\n".toByteArray()))

    // MARK: Frase maestra

    fun passphraseKey(passphrase: String, salt: ByteArray, iterations: Int): ByteArray =
        pbkdf2(Normalizer.normalize(passphrase, Normalizer.Form.NFC).toByteArray(Charsets.UTF_8), salt, iterations, 32)

    /** AES-GCM en el formato combinado de CryptoKit: nonce (12) | cifrado | etiqueta (16). */
    fun wrap(master: ByteArray, key: ByteArray): ByteArray {
        val nonce = randomBytes(12)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        return nonce + cipher.doFinal(master)
    }

    /** `null` si la frase no es la correcta (o la cabecera está dañada). */
    fun unwrap(wrapped: ByteArray, key: ByteArray): ByteArray? {
        if (wrapped.size < 12 + 16) return null
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, wrapped.copyOfRange(0, 12)))
            cipher.doFinal(wrapped.copyOfRange(12, wrapped.size)).takeIf { it.size == MASTER_KEY_LENGTH }
        } catch (_: GeneralSecurityException) {
            null
        }
    }

    // MARK: Primitivas

    fun pbkdf2(password: ByteArray, salt: ByteArray, iterations: Int, length: Int): ByteArray {
        val generator = PKCS5S2ParametersGenerator(SHA256Digest())
        generator.init(password, salt, iterations)
        return (generator.generateDerivedParameters(length * 8) as KeyParameter).key
    }

    fun hmac(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(data)
    }

    private fun aesCbc(mode: Int, data: ByteArray, key: ByteArray, iv: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(mode, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
        return cipher.doFinal(data)
    }

    fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }

    fun fromHex(text: String): ByteArray? {
        if (text.length % 2 != 0) return null
        val bytes = ByteArray(text.length / 2)
        for (index in bytes.indices) {
            bytes[index] = text.substring(index * 2, index * 2 + 2).toIntOrNull(16)?.toByte() ?: return null
        }
        return bytes
    }
}
