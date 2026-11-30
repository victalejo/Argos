package com.iaportafolio.argos.ui.vault

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.iaportafolio.argos.core.userMessage
import com.iaportafolio.argos.core.vault.VaultApprovalRequest
import com.iaportafolio.argos.core.vault.VaultAuditEntry
import com.iaportafolio.argos.core.vault.VaultClient
import com.iaportafolio.argos.core.vault.VaultError
import com.iaportafolio.argos.core.vault.VaultException
import com.iaportafolio.argos.core.vault.VaultGrantUses
import com.iaportafolio.argos.core.vault.VaultLockState
import com.iaportafolio.argos.core.vault.VaultProjectChoice
import com.iaportafolio.argos.core.vault.VaultSecretDraft
import com.iaportafolio.argos.core.vault.VaultSecretSummary
import com.iaportafolio.argos.core.vault.VaultTransport
import com.iaportafolio.argos.data.ArgosLog
import com.iaportafolio.argos.data.ServerRepository
import com.iaportafolio.argos.data.ServiceProvider
import com.iaportafolio.argos.ui.common.logFailures
import com.iaportafolio.argos.ui.files.FileServerMissingException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

sealed interface VaultPhase {
    data object Loading : VaultPhase
    data class Unavailable(val message: String) : VaultPhase
    data object NeedsCreation : VaultPhase
    data object NeedsPassphrase : VaultPhase
    data object Ready : VaultPhase
}

data class VaultUiState(
    val serverName: String = "",
    val phase: VaultPhase = VaultPhase.Loading,
    val secrets: List<VaultSecretSummary> = emptyList(),
    val lockState: VaultLockState = VaultLockState.Locked,
    val requests: List<VaultApprovalRequest> = emptyList(),
    val audit: List<VaultAuditEntry> = emptyList(),
    val projects: List<VaultProjectChoice> = emptyList(),
    val isBusy: Boolean = false,
    val error: String? = null,
    /** Valor pedido con «Ver» (nombre, valor); se borra al cerrar el diálogo. */
    val revealed: Pair<String, String>? = null,
)

/**
 * «Bóveda de secretos» de un servidor en Android (mismo `VaultClient` que Apple). La clave
 * maestra solo vive en memoria mientras la pantalla está abierta: en Android aún no se recuerda
 * en el dispositivo, así que se pide la frase maestra cada vez.
 */
class VaultViewModel(
    private val serverId: String,
    private val repository: ServerRepository,
    private val services: ServiceProvider,
    private val io: CoroutineDispatcher,
) : ViewModel() {

    private val mutableState = MutableStateFlow(VaultUiState(serverName = repository.server(serverId)?.name.orEmpty()))
    val state: StateFlow<VaultUiState> = mutableState.asStateFlow()
    private var master: ByteArray? = null

    init {
        load()
    }

    fun load() = perform {
        mutableState.update { it.copy(phase = VaultPhase.Loading) }
        val client = client() ?: return@perform
        val header = withContext(io) { client.header() }
        val current = master
        when {
            header == null -> mutableState.update { it.copy(phase = VaultPhase.NeedsCreation) }
            current != null && withContext(io) { client.matches(current) } -> reload(client)
            else -> {
                master = null
                mutableState.update { it.copy(phase = VaultPhase.NeedsPassphrase) }
            }
        }
    }

    fun create(passphrase: String, confirmation: String) {
        if (passphrase != confirmation) {
            mutableState.update { it.copy(error = "Las dos frases no coinciden.") }
            return
        }
        perform {
            val client = client() ?: return@perform
            val created = withContext(io) { client.create(passphrase) }
            master = created
            withContext(io) { client.unlock(created) }
            reload(client)
        }
    }

    fun open(passphrase: String) = perform {
        val client = client() ?: return@perform
        master = withContext(io) { client.master(passphrase) }
        reload(client)
    }

    fun unlockServer(hours: Long) = withMaster { client, key ->
        withContext(io) { client.unlock(key, seconds = hours * 3600) }
        reload(client)
    }

    fun lockServer() = withMaster { client, _ ->
        withContext(io) { client.lock() }
        reload(client)
    }

    fun save(draft: VaultSecretDraft, onSaved: () -> Unit) {
        draft.problem?.let { problem ->
            mutableState.update { it.copy(error = problem) }
            return
        }
        withMaster { client, key ->
            val meta = draft.meta(System.currentTimeMillis() / 1000)
            withContext(io) {
                if (draft.isNew || draft.value.isNotEmpty()) {
                    client.store(draft.name, draft.value.toByteArray(Charsets.UTF_8), meta, key, draft.isNew)
                } else {
                    client.updateMeta(draft.name, meta)
                }
            }
            onSaved()
            reload(client)
        }
    }

    fun delete(name: String) = withMaster { client, _ ->
        withContext(io) { client.delete(name) }
        reload(client)
    }

    fun reveal(name: String) = withMaster { client, key ->
        val value = withContext(io) { client.reveal(name, key) }.toString(Charsets.UTF_8)
        mutableState.update { it.copy(revealed = name to value) }
    }

    fun approve(request: VaultApprovalRequest, uses: VaultGrantUses) = withMaster { client, key ->
        withContext(io) { client.approve(request, key, uses) }
        reload(client)
    }

    fun deny(request: VaultApprovalRequest) = withMaster { client, _ ->
        withContext(io) { client.deny(request) }
        reload(client)
    }

    fun refresh() = withMaster { client, _ -> reload(client) }

    fun revealShown() = mutableState.update { it.copy(revealed = null) }

    fun errorShown() = mutableState.update { it.copy(error = null) }

    override fun onCleared() {
        master?.fill(0)
        master = null
    }

    // MARK: Interno

    private suspend fun reload(client: VaultClient) {
        val loaded = withContext(io) {
            val secrets = client.list()
            val lock = client.status()
            val requests = runCatching { client.pendingRequests() }.getOrDefault(emptyList())
            val audit = runCatching { client.audit(100) }.getOrDefault(emptyList()).reversed()
            val projects = runCatching { service().loadProjects() }.getOrDefault(emptyList())
                .distinctBy { it.path }
                .map { VaultProjectChoice(it.name, it.path) }
                .sortedBy { it.name.lowercase() }
            VaultUiState(
                serverName = state.value.serverName, phase = VaultPhase.Ready, secrets = secrets, lockState = lock,
                requests = requests, audit = audit, projects = projects,
            )
        }
        mutableState.update { loaded.copy(isBusy = it.isBusy, error = it.error, revealed = it.revealed) }
    }

    private suspend fun service() = services.service(repository.server(serverId) ?: throw FileServerMissingException())

    /** `null` (y la pantalla lo explica) si la conexión no admite la bóveda. */
    private suspend fun client(): VaultClient? {
        val transport = service() as? VaultTransport
        if (transport == null) {
            mutableState.update { it.copy(phase = VaultPhase.Unavailable(VaultException(VaultError.UNAVAILABLE).message)) }
            return null
        }
        return VaultClient(transport)
    }

    private fun withMaster(block: suspend (VaultClient, ByteArray) -> Unit) = perform {
        val key = master ?: return@perform
        val client = client() ?: return@perform
        block(client, key)
    }

    private fun perform(block: suspend () -> Unit) {
        if (state.value.isBusy) return
        mutableState.update { it.copy(isBusy = true) }
        viewModelScope.launch {
            logFailures(ArgosLog.TAG_SSH, "Bóveda de $serverId") { block() }
                .onFailure { error ->
                    mutableState.update { state ->
                        val phase = if (state.phase == VaultPhase.Loading) VaultPhase.Unavailable(error.userMessage) else state.phase
                        state.copy(error = error.userMessage, phase = phase)
                    }
                }
            mutableState.update { it.copy(isBusy = false) }
        }
    }
}
