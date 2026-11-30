package com.iaportafolio.argos.ui.vault

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import com.iaportafolio.argos.R
import com.iaportafolio.argos.core.vault.VaultProjectChoice
import com.iaportafolio.argos.core.vault.VaultSecretDraft

/** Alta y edición de un secreto (mismo borrador que Apple). */
@Composable
internal fun SecretEditorDialog(
    initial: VaultSecretDraft,
    projects: List<VaultProjectChoice>,
    busy: Boolean,
    onSave: (VaultSecretDraft) -> Unit,
    onDismiss: () -> Unit,
) {
    var draft by remember(initial) { mutableStateOf(initial) }
    var showsValue by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (draft.isNew) stringResource(R.string.vault_new_secret) else draft.name) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = draft.name,
                    onValueChange = { draft = draft.copy(name = it) },
                    label = { Text(stringResource(R.string.vault_name)) },
                    enabled = draft.isNew,
                    singleLine = true,
                    textStyle = MaterialTheme.typography.bodyLarge.copy(fontFamily = FontFamily.Monospace),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = draft.value,
                    onValueChange = { draft = draft.copy(value = it) },
                    label = { Text(stringResource(if (draft.isNew) R.string.vault_value else R.string.vault_value_keep)) },
                    singleLine = true,
                    visualTransformation = if (showsValue) VisualTransformation.None else PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false),
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton(onClick = { showsValue = !showsValue }) {
                        Text(stringResource(if (showsValue) R.string.vault_hide else R.string.vault_show))
                    }
                    TextButton(onClick = { draft = draft.copy(value = VaultSecretDraft.generateValue()) }) {
                        Text(stringResource(R.string.vault_generate))
                    }
                }
                OutlinedTextField(
                    value = draft.description,
                    onValueChange = { draft = draft.copy(description = it) },
                    label = { Text(stringResource(R.string.vault_description)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                LabeledSwitch(stringResource(R.string.vault_scope_all), draft.isGlobal) { draft = draft.copy(isGlobal = it) }
                if (!draft.isGlobal) {
                    projectOptions(draft, projects).forEach { project ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(
                                checked = project.path in draft.projects,
                                onCheckedChange = { checked ->
                                    draft = draft.copy(projects = if (checked) draft.projects + project.path else draft.projects - project.path)
                                },
                            )
                            Text(project.name)
                        }
                    }
                }
                LabeledSwitch(stringResource(R.string.vault_approval), draft.requiresApproval) { draft = draft.copy(requiresApproval = it) }
                Text(stringResource(R.string.vault_editor_hint, draft.name.ifEmpty { "NOMBRE" }), style = MaterialTheme.typography.bodySmall)
                draft.problem?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            TextButton(onClick = { onSave(draft) }, enabled = !busy && draft.problem == null) { Text(stringResource(R.string.vault_save)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}

@Composable
private fun LabeledSwitch(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = onChange)
    }
}

/** Los proyectos del servidor y, además, las carpetas que ya tenía el secreto. */
private fun projectOptions(draft: VaultSecretDraft, projects: List<VaultProjectChoice>): List<VaultProjectChoice> {
    val known = projects.map { it.path }.toSet()
    val extra = draft.original?.projectPaths.orEmpty().filter { it !in known }.map { VaultProjectChoice(it.substringAfterLast('/'), it) }
    return projects + extra
}
