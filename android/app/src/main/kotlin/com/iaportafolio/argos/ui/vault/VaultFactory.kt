package com.iaportafolio.argos.ui.vault

import androidx.compose.runtime.Composable
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import com.iaportafolio.argos.AppContainer

/** «Bóveda de secretos» de [serverId]. */
@Composable
internal fun vaultViewModel(container: AppContainer, serverId: String): VaultViewModel = viewModel(
    key = "vault:$serverId",
    factory = viewModelFactory {
        initializer { VaultViewModel(serverId, container.servers, container.services, container.io) }
    },
)
