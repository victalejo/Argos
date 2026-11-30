package com.iaportafolio.argos.core.vault

/** Errores de la bóveda (port de `VaultError`), con los mismos mensajes que Apple. */
enum class VaultError {
    NOT_INITIALIZED,
    ALREADY_INITIALIZED,
    CORRUPT_HEADER,
    NEWER_FORMAT,
    WRONG_PASSPHRASE,
    WEAK_PASSPHRASE,
    INVALID_NAME,
    INVALID_META,
    EXISTS,
    CORRUPT_VALUE,
    LOCKED,
    NO_OPENSSL,
    SERVER,
    UNAVAILABLE,
    NO_DEVICE_KEY,
    PRESENCE_DENIED,
}

class VaultException(val error: VaultError, val detail: String = "") : Exception() {
    override val message: String
        get() = when (error) {
            VaultError.NOT_INITIALIZED -> "Este servidor aún no tiene bóveda. Créala con una frase maestra."
            VaultError.ALREADY_INITIALIZED -> "Este servidor ya tiene una bóveda: desbloquéala con su frase maestra."
            VaultError.CORRUPT_HEADER -> "El archivo de la bóveda (~/.config/argos/vault/vault.json) está dañado; no se modificó."
            VaultError.NEWER_FORMAT -> "La bóveda la creó una versión más nueva de Argos. Actualiza la app para usarla."
            VaultError.WRONG_PASSPHRASE -> "La frase maestra no es correcta."
            VaultError.WEAK_PASSPHRASE -> "La frase maestra debe tener al menos 12 caracteres."
            VaultError.INVALID_NAME ->
                "«$detail» no es un nombre válido: usa letras, números y _ (empieza por letra, hasta 64)."
            VaultError.INVALID_META ->
                "Los datos del secreto no son válidos: sin saltos de línea y, si es por proyecto, al menos un proyecto."
            VaultError.EXISTS -> "Ya existe un secreto llamado «$detail»."
            VaultError.CORRUPT_VALUE -> "El secreto «$detail» no supera la verificación de integridad o se cifró con otra clave."
            VaultError.LOCKED -> "La bóveda está bloqueada en el servidor."
            VaultError.NO_OPENSSL -> "El servidor no tiene openssl (≥ 1.1.1), que la bóveda necesita."
            VaultError.SERVER -> "La bóveda del servidor respondió con un error: $detail"
            VaultError.UNAVAILABLE -> "La bóveda no está disponible en esta conexión."
            VaultError.NO_DEVICE_KEY ->
                "Este dispositivo no recuerda la clave de la bóveda: ábrela con su frase maestra en «Bóveda de secretos»."
            VaultError.PRESENCE_DENIED -> "No se confirmó tu identidad."
        }

    override fun equals(other: Any?): Boolean = other is VaultException && other.error == error && other.detail == detail
    override fun hashCode(): Int = error.hashCode() * 31 + detail.hashCode()
}
