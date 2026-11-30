package com.iaportafolio.argos.ui.vault

import android.content.ClipData
import android.os.PersistableBundle
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.iaportafolio.argos.R
import com.iaportafolio.argos.core.vault.VaultApprovalRequest
import com.iaportafolio.argos.core.vault.VaultAuditEntry
import com.iaportafolio.argos.core.vault.VaultClient
import com.iaportafolio.argos.core.vault.VaultGrantUses
import com.iaportafolio.argos.core.vault.VaultLockState
import com.iaportafolio.argos.core.vault.VaultProjectChoice
import com.iaportafolio.argos.core.vault.VaultScope
import com.iaportafolio.argos.core.vault.VaultSecretDraft
import com.iaportafolio.argos.core.vault.VaultSecretSummary
import com.iaportafolio.argos.ui.common.ProgressMessage
import com.iaportafolio.argos.ui.common.StatusMessage
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

/** «Bóveda de secretos» de un servidor: crearla, abrirla con la frase maestra y gestionar sus secretos. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun VaultScreen(viewModel: VaultViewModel, onBack: () -> Unit) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val snackbar = remember { SnackbarHostState() }
    var editing by remember { mutableStateOf<VaultSecretDraft?>(null) }
    state.error?.let { message ->
        LaunchedEffect(message) {
            snackbar.showSnackbar(message)
            viewModel.errorShown()
        }
    }
    state.revealed?.let { (name, value) -> RevealDialog(name, value, onDismiss = viewModel::revealShown) }
    editing?.let { draft ->
        SecretEditorDialog(
            initial = draft,
            projects = state.projects,
            busy = state.isBusy,
            onSave = { result -> viewModel.save(result) { editing = null } },
            onDismiss = { editing = null },
        )
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text(stringResource(R.string.vault_title))
                        Text(state.serverName, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.action_back)) }
                },
                actions = {
                    if (state.isBusy) {
                        CircularProgressIndicator(Modifier.padding(12.dp).size(24.dp), strokeWidth = 2.dp)
                    } else if (state.phase == VaultPhase.Ready) {
                        IconButton(onClick = viewModel::refresh) {
                            Icon(Icons.Filled.Refresh, contentDescription = stringResource(R.string.vault_refresh))
                        }
                    }
                },
            )
        },
        floatingActionButton = {
            if (state.phase == VaultPhase.Ready) {
                FloatingActionButton(onClick = { editing = VaultSecretDraft.new() }) {
                    Icon(Icons.Filled.Add, contentDescription = stringResource(R.string.vault_add))
                }
            }
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        val modifier = Modifier.padding(padding)
        when (val phase = state.phase) {
            VaultPhase.Loading -> ProgressMessage(stringResource(R.string.vault_loading), modifier)
            is VaultPhase.Unavailable -> StatusMessage(
                icon = rememberVectorPainter(Icons.Filled.Warning),
                title = stringResource(R.string.vault_title),
                body = phase.message,
                modifier = modifier,
                actions = { OutlinedButton(onClick = viewModel::load) { Text(stringResource(R.string.vault_retry)) } },
            )
            VaultPhase.NeedsCreation -> CreateForm(state.isBusy, viewModel::create, modifier)
            VaultPhase.NeedsPassphrase -> OpenForm(state.isBusy, viewModel::open, modifier)
            VaultPhase.Ready -> ReadyList(
                state = state,
                onEdit = { secret -> editing = VaultSecretDraft.editing(secret) },
                actions = viewModel,
                modifier = modifier,
            )
        }
    }
}

@Composable
private fun CreateForm(busy: Boolean, onCreate: (String, String) -> Unit, modifier: Modifier) {
    var passphrase by rememberSaveable { mutableStateOf("") }
    var confirmation by rememberSaveable { mutableStateOf("") }
    Column(modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(stringResource(R.string.vault_intro))
        Text(stringResource(R.string.vault_passphrase_note), style = MaterialTheme.typography.bodySmall)
        PassphraseField(passphrase, { passphrase = it }, stringResource(R.string.vault_passphrase_new))
        PassphraseField(confirmation, { confirmation = it }, stringResource(R.string.vault_passphrase_repeat))
        Button(
            onClick = { onCreate(passphrase, confirmation) },
            enabled = !busy && passphrase.length >= VaultClient.MINIMUM_PASSPHRASE_LENGTH,
        ) { Text(stringResource(R.string.vault_create)) }
    }
}

@Composable
private fun OpenForm(busy: Boolean, onOpen: (String) -> Unit, modifier: Modifier) {
    var passphrase by remember { mutableStateOf("") }
    Column(modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(stringResource(R.string.vault_open_hint))
        PassphraseField(passphrase, { passphrase = it }, stringResource(R.string.vault_passphrase))
        Button(onClick = { onOpen(passphrase) }, enabled = !busy && passphrase.isNotEmpty()) {
            Text(stringResource(R.string.vault_open))
        }
    }
}

@Composable
private fun PassphraseField(value: String, onChange: (String) -> Unit, label: String) {
    OutlinedTextField(
        value = value,
        onValueChange = onChange,
        label = { Text(label) },
        singleLine = true,
        visualTransformation = PasswordVisualTransformation(),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false),
        modifier = Modifier.fillMaxWidth(),
    )
}

@Composable
private fun ReadyList(state: VaultUiState, onEdit: (VaultSecretSummary) -> Unit, actions: VaultViewModel, modifier: Modifier) {
    var deleting by remember { mutableStateOf<String?>(null) }
    deleting?.let { name ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text(stringResource(R.string.vault_delete_title, name)) },
            text = { Text(stringResource(R.string.vault_delete_message)) },
            confirmButton = {
                TextButton(onClick = { deleting = null; actions.delete(name) }) { Text(stringResource(R.string.action_delete)) }
            },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text(stringResource(R.string.action_cancel)) } },
        )
    }
    LazyColumn(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        item { LockCard(state.lockState, actions) }
        items(state.requests, key = { it.id }) { request -> RequestCard(request, actions) }
        item { SectionTitle(stringResource(R.string.vault_secrets)) }
        if (state.secrets.isEmpty()) {
            item { Text(stringResource(R.string.vault_empty), Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.bodyMedium) }
        }
        items(state.secrets, key = { it.name }) { secret ->
            SecretRow(secret, state.projects, onEdit = { onEdit(secret) }, onReveal = { actions.reveal(secret.name) }, onDelete = { deleting = secret.name })
        }
        item { SectionTitle(stringResource(R.string.vault_activity)) }
        items(state.audit.take(50)) { entry -> ActivityRow(entry) }
        item { Text(stringResource(R.string.vault_usage_hint), Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall) }
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(text, Modifier.padding(start = 16.dp, top = 8.dp), style = MaterialTheme.typography.titleSmall)
}

@Composable
private fun LockCard(lockState: VaultLockState, actions: VaultViewModel) {
    Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val unlocked = lockState as? VaultLockState.Unlocked
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Filled.Lock, contentDescription = null)
                Text(
                    if (unlocked != null) {
                        stringResource(R.string.vault_unlocked_until, DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(unlocked.expiresAt * 1000)))
                    } else {
                        stringResource(R.string.vault_locked)
                    },
                )
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf(1L, 8L, 24L).forEach { hours ->
                    OutlinedButton(onClick = { actions.unlockServer(hours) }) { Text(stringResource(R.string.vault_hours, hours)) }
                }
            }
            if (unlocked != null) {
                TextButton(onClick = actions::lockServer) { Text(stringResource(R.string.vault_lock)) }
            }
        }
    }
}

@Composable
private fun RequestCard(request: VaultApprovalRequest, actions: VaultViewModel) {
    Card(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.vault_request, request.name, request.action), style = MaterialTheme.typography.bodyMedium)
            Text(request.directory, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { actions.approve(request, VaultGrantUses.ONCE) }) { Text(stringResource(R.string.vault_allow_once)) }
                OutlinedButton(onClick = { actions.approve(request, VaultGrantUses.TIME) }) { Text(stringResource(R.string.vault_allow_hour)) }
            }
            TextButton(onClick = { actions.deny(request) }) { Text(stringResource(R.string.vault_deny)) }
        }
    }
}

@Composable
private fun SecretRow(
    secret: VaultSecretSummary,
    projects: List<VaultProjectChoice>,
    onEdit: () -> Unit,
    onReveal: () -> Unit,
    onDelete: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onEdit).padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(secret.name, fontFamily = FontFamily.Monospace)
            Text(scopeText(secret, projects), style = MaterialTheme.typography.bodySmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        TextButton(onClick = onReveal) { Text(stringResource(R.string.vault_view)) }
        IconButton(onClick = onDelete) { Icon(Icons.Filled.Delete, contentDescription = stringResource(R.string.action_delete)) }
    }
    HorizontalDivider()
}

@Composable
private fun scopeText(secret: VaultSecretSummary, projects: List<VaultProjectChoice>): String {
    val parts = mutableListOf(
        when (val scope = secret.meta.scope) {
            VaultScope.Global -> stringResource(R.string.vault_scope_global)
            is VaultScope.Projects -> scope.paths.joinToString(", ") { path ->
                projects.firstOrNull { it.path == path }?.name ?: path.substringAfterLast('/')
            }
        },
    )
    if (secret.meta.requiresApproval) parts += stringResource(R.string.vault_needs_approval)
    if (secret.meta.createdBy == "cli") parts += stringResource(R.string.vault_created_by_agent)
    if (secret.meta.description.isNotEmpty()) parts += secret.meta.description
    return parts.joinToString(" · ")
}

@Composable
private fun ActivityRow(entry: VaultAuditEntry) {
    val time = DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT).format(Date(entry.timestamp * 1000))
    Text(
        "$time  ${entry.action} ${entry.name} · ${entry.result}",
        Modifier.padding(horizontal = 16.dp),
        style = MaterialTheme.typography.bodySmall,
        fontFamily = FontFamily.Monospace,
    )
}

/** Valor a la vista (pedido con «Ver»): copiarlo lo marca como sensible para el portapapeles. */
@Composable
private fun RevealDialog(name: String, value: String, onDismiss: () -> Unit) {
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(name, fontFamily = FontFamily.Monospace) },
        text = { Text(value, fontFamily = FontFamily.Monospace) },
        confirmButton = {
            TextButton(
                onClick = {
                    val clip = ClipData.newPlainText(name, value)
                    clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
                    scope.launch { clipboard.setClipEntry(ClipEntry(clip)) }
                    onDismiss()
                },
            ) { Text(stringResource(R.string.vault_copy)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.vault_close)) } },
    )
}
