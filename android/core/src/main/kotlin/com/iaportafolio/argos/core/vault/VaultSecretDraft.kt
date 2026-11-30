package com.iaportafolio.argos.core.vault

import java.security.SecureRandom

/** Lo que se edita en el formulario de un secreto (port de `VaultSecretDraft`). */
data class VaultSecretDraft(
    val name: String,
    /** Vacío al editar = conservar el valor actual. */
    val value: String,
    val isGlobal: Boolean,
    val projects: Set<String>,
    val requiresApproval: Boolean,
    val description: String,
    val original: VaultSecretMeta?,
) {
    val isNew: Boolean get() = original == null

    /** Qué falta para poder guardar (`null` = listo). */
    val problem: String?
        get() = when {
            !VaultSecretName.isValid(name) -> VaultException(VaultError.INVALID_NAME, name).message
            isNew && value.isEmpty() -> "Escribe el valor o genera uno."
            !isGlobal && projects.isEmpty() -> "Elige al menos un proyecto o hazlo global."
            description.any { it == '\n' || it == '\r' } -> VaultException(VaultError.INVALID_META).message
            else -> null
        }

    fun meta(now: Long): VaultSecretMeta {
        val base = original ?: VaultSecretMeta(VaultScope.Global, createdAt = now)
        return base.copy(
            scope = if (isGlobal) VaultScope.Global else VaultScope.Projects(projects.sorted()),
            requiresApproval = requiresApproval,
            description = description.trim(' ', '\t'),
            updatedAt = now,
            createdBy = if (original == null) "user" else base.createdBy,
        )
    }

    companion object {
        fun new(): VaultSecretDraft = VaultSecretDraft("", "", true, emptySet(), false, "", null)

        fun editing(secret: VaultSecretSummary): VaultSecretDraft = VaultSecretDraft(
            name = secret.name, value = "", isGlobal = secret.meta.scope == VaultScope.Global,
            projects = secret.meta.projectPaths.toSet(), requiresApproval = secret.meta.requiresApproval,
            description = secret.meta.description, original = secret.meta,
        )

        private const val ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
        private val random = SecureRandom()

        /** Valor aleatorio de letras y números, sin sesgo. */
        fun generateValue(length: Int = 32): String = buildString {
            while (this.length < length) {
                val byte = random.nextInt(256)
                if (byte < 248) append(ALPHABET[byte % ALPHABET.length])
            }
        }
    }
}
