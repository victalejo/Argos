package com.iaportafolio.argos.ui.servers

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.iaportafolio.argos.R
import com.iaportafolio.argos.core.Server
import com.iaportafolio.argos.core.agent.ClaudeAgentCommand
import com.iaportafolio.argos.ui.agents.GlobalPermissionDialog
import com.iaportafolio.argos.ui.common.MessageEffect
import com.iaportafolio.argos.ui.common.StatusMessage

/** Lista de servidores (equivale a `ServerList` de Apple). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ServersScreen(
    state: ServersUiState,
    selectedServerId: String?,
    onAdd: () -> Unit,
    /** «Importar desde el Mac (QR)»: el servidor que manda «Enviar al iPhone…». */
    onImport: () -> Unit,
    /** «Acerca de» y «Licencias de código abierto» (menú de ajustes). */
    onOpenAbout: () -> Unit,
    onOpenLicenses: () -> Unit,
    onOpen: (Server) -> Unit,
    onEdit: (Server) -> Unit,
    onRequestDelete: (Server) -> Unit,
    onConfirmDelete: () -> Unit,
    onCancelDelete: () -> Unit,
    onForgetHostKey: (Server) -> Unit,
    onMessageShown: () -> Unit,
    onAgentPermissionModeChange: (ClaudeAgentCommand.PermissionMode) -> Unit,
    onAgentNotificationsChange: (Boolean) -> Unit,
    onKeepTerminalAliveChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    /** Diagnóstico de los avisos (desde «Avisos y segundo plano»). */
    diagnostics: @Composable (onDismiss: () -> Unit) -> Unit = {},
    /** «Activar indicador de Claude» del menú de un servidor. */
    onEnableClaude: (Server) -> Unit = {},
    /** «Doctor del servidor» del menú de un servidor. */
    onOpenDoctor: (Server) -> Unit = {},
    /** «Bóveda de secretos» del menú de un servidor. */
    onOpenVault: (Server) -> Unit = {},
    /** «Límites de Claude» del menú de un servidor. */
    onOpenClaudeLimits: (Server) -> Unit = {},
    /** Ajustes globales extra del menú (p. ej. el comando de arranque). */
    extraSettings: @Composable (closeMenu: () -> Unit) -> Unit = {},
) {
    val snackbar = remember { SnackbarHostState() }
    MessageEffect(state.message, snackbar, onMessageShown)
    var menuOpen by remember { mutableStateOf(false) }
    var editingPermissions by rememberSaveable { mutableStateOf(false) }
    var editingBackground by rememberSaveable { mutableStateOf(false) }
    var showingDiagnostics by rememberSaveable { mutableStateOf(false) }

    Scaffold(
        modifier = modifier,
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.servers_title)) },
                actions = {
                    Box {
                        IconButton(onClick = { menuOpen = true }) {
                            Icon(Icons.Filled.Settings, contentDescription = stringResource(R.string.servers_settings))
                        }
                        DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.agents_permissions_global_title)) },
                                leadingIcon = { Icon(painterResource(R.drawable.ic_sparkles), contentDescription = null) },
                                onClick = {
                                    menuOpen = false
                                    editingPermissions = true
                                },
                            )
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.background_settings_title)) },
                                leadingIcon = { Icon(Icons.Filled.Notifications, contentDescription = null) },
                                onClick = {
                                    menuOpen = false
                                    editingBackground = true
                                },
                            )
                            extraSettings { menuOpen = false }
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.about_title)) },
                                leadingIcon = { Icon(Icons.Filled.Info, contentDescription = null) },
                                onClick = {
                                    menuOpen = false
                                    onOpenAbout()
                                },
                            )
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.licenses_title)) },
                                leadingIcon = { Icon(painterResource(R.drawable.ic_file_text), contentDescription = null) },
                                onClick = {
                                    menuOpen = false
                                    onOpenLicenses()
                                },
                            )
                        }
                    }
                },
            )
        },
        floatingActionButton = {
            Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                ExtendedFloatingActionButton(
                    onClick = onImport,
                    icon = { Icon(painterResource(R.drawable.ic_qr_code), contentDescription = null) },
                    text = { Text(stringResource(R.string.servers_import)) },
                    containerColor = MaterialTheme.colorScheme.secondaryContainer,
                    contentColor = MaterialTheme.colorScheme.onSecondaryContainer,
                )
                ExtendedFloatingActionButton(
                    onClick = onAdd,
                    icon = { Icon(Icons.Filled.Add, contentDescription = null) },
                    text = { Text(stringResource(R.string.servers_add)) },
                )
            }
        },
        snackbarHost = { SnackbarHost(snackbar) },
    ) { padding ->
        if (state.servers.isEmpty()) {
            StatusMessage(
                icon = painterResource(R.drawable.ic_server),
                title = stringResource(R.string.servers_empty_title),
                body = stringResource(R.string.servers_empty),
                modifier = Modifier.padding(padding),
            ) {
                Button(onClick = onAdd) { Text(stringResource(R.string.servers_add)) }
                OutlinedButton(onClick = onImport) {
                    Icon(painterResource(R.drawable.ic_qr_code), contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(stringResource(R.string.servers_import))
                }
            }
        } else {
            LazyColumn(
                modifier = Modifier.fillMaxSize().padding(padding),
                contentPadding = PaddingValues(bottom = FAB_CLEARANCE),
            ) {
                items(state.servers, key = { it.id }) { server ->
                    ServerRow(
                        server = server,
                        selected = server.id == selectedServerId,
                        onOpen = { onOpen(server) },
                        onEdit = { onEdit(server) },
                        onDelete = { onRequestDelete(server) },
                        onForgetHostKey = { onForgetHostKey(server) },
                        onEnableClaude = { onEnableClaude(server) },
                        onOpenDoctor = { onOpenDoctor(server) },
                        onOpenVault = { onOpenVault(server) },
                        onOpenClaudeLimits = { onOpenClaudeLimits(server) },
                    )
                }
            }
        }
    }

    if (editingPermissions) {
        GlobalPermissionDialog(
            mode = state.agentPermissionMode,
            onSelect = onAgentPermissionModeChange,
            onDismiss = { editingPermissions = false },
        )
    }

    if (showingDiagnostics) diagnostics { showingDiagnostics = false }

    if (editingBackground) {
        BackgroundSettingsDialog(
            agentNotificationsEnabled = state.agentNotificationsEnabled,
            keepTerminalAlive = state.keepTerminalAlive,
            onAgentNotificationsChange = onAgentNotificationsChange,
            onKeepTerminalAliveChange = onKeepTerminalAliveChange,
            onOpenDiagnostics = {
                editingBackground = false
                showingDiagnostics = true
            },
            onDismiss = { editingBackground = false },
        )
    }

    state.pendingDeletion?.let { server ->
        AlertDialog(
            onDismissRequest = onCancelDelete,
            title = { Text(stringResource(R.string.servers_delete_title, server.name)) },
            text = { Text(stringResource(R.string.servers_delete_message)) },
            confirmButton = {
                TextButton(onClick = onConfirmDelete) {
                    Text(stringResource(R.string.servers_delete_confirm), color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton(onClick = onCancelDelete) { Text(stringResource(R.string.action_cancel)) } },
        )
    }
}

@Composable
private fun ServerRow(
    server: Server,
    selected: Boolean,
    onOpen: () -> Unit,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
    onForgetHostKey: () -> Unit,
    onEnableClaude: () -> Unit,
    onOpenDoctor: () -> Unit,
    onOpenVault: () -> Unit,
    onOpenClaudeLimits: () -> Unit,
) {
    var menuOpen by remember { mutableStateOf(false) }
    ListItem(
        modifier = Modifier
            .semantics { this.selected = selected }
            .clickable(role = Role.Button, onClick = onOpen),
        colors = if (selected) {
            ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.secondaryContainer)
        } else {
            ListItemDefaults.colors()
        },
        leadingContent = {
            Icon(painterResource(R.drawable.ic_server), contentDescription = null, tint = MaterialTheme.colorScheme.primary)
        },
        headlineContent = { Text(server.name) },
        supportingContent = { Text(server.address()) },
        trailingContent = {
            Box {
                IconButton(onClick = { menuOpen = true }) {
                    Icon(Icons.Filled.MoreVert, contentDescription = stringResource(R.string.servers_more_for, server.name))
                }
                DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.action_edit)) },
                        leadingIcon = { Icon(Icons.Filled.Edit, contentDescription = null) },
                        onClick = { menuOpen = false; onEdit() },
                    )
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.servers_forget_host_key)) },
                        leadingIcon = { Icon(Icons.Filled.Lock, contentDescription = null) },
                        onClick = { menuOpen = false; onForgetHostKey() },
                    )
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.claude_hooks_menu)) },
                        leadingIcon = { Icon(painterResource(R.drawable.ic_sparkles), contentDescription = null) },
                        onClick = { menuOpen = false; onEnableClaude() },
                    )
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.claude_limits_menu)) },
                        leadingIcon = { Icon(painterResource(R.drawable.ic_gauge), contentDescription = null) },
                        onClick = { menuOpen = false; onOpenClaudeLimits() },
                    )
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.doctor_menu)) },
                        leadingIcon = { Icon(Icons.Filled.Build, contentDescription = null) },
                        onClick = { menuOpen = false; onOpenDoctor() },
                    )
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.vault_menu)) },
                        leadingIcon = { Icon(Icons.Filled.Lock, contentDescription = null) },
                        onClick = { menuOpen = false; onOpenVault() },
                    )
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.action_delete), color = MaterialTheme.colorScheme.error) },
                        leadingIcon = { Icon(Icons.Filled.Delete, contentDescription = null, tint = MaterialTheme.colorScheme.error) },
                        onClick = { menuOpen = false; onDelete() },
                    )
                }
            }
        },
    )
}

/** `usuario@host` y el puerto solo si no es el 22 (como `ServerRowView`). */
private fun Server.address(): String =
    "$username@$host" + if (port == Server.DEFAULT_PORT) "" else ":$port"

/** Hueco al final de la lista para los dos botones flotantes apilados. */
private val FAB_CLEARANCE = 160.dp
