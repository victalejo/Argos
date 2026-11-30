//
//  ArgosAppModel+Vault.swift
//  Argos
//
//  La bóveda de secretos en el Mac: abrir su hoja, los proyectos que se pueden elegir como
//  alcance y las solicitudes de aprobación de los agentes en la bandeja «Te necesita»
//  (llegan con el sondeo; aprobar pide Touch ID o la contraseña del Mac).
//

import AppKit

enum VaultApprovalDecision: Sendable {
    case once
    case hour
    case deny
}

/// Solicitudes con una decisión en marcha (un segundo clic no manda dos).
@MainActor
enum VaultApprovalInFlight {
    static var ids: Set<String> = []
}

extension ArgosAppModel {

    var attentionVaultInputs: [AttentionList.VaultInput] {
        store.servers.flatMap { server -> [AttentionList.VaultInput] in
            guard let vm = vms[server.id], case .loaded = vm.state else { return [] }
            return vm.vaultRequests.map { AttentionList.VaultInput(serverID: server.id, request: $0) }
        }
    }

    /// Abre la hoja de la bóveda del servidor (antes, la ventana).
    func presentVault(for server: Server) {
        guard let target = sheetTarget(for: server) else { return }
        showMainWindow()
        vaultTarget = target
    }

    /// Botón de la barra y ⇧⌘B: la bóveda del servidor seleccionado o, si no está
    /// conectado, la del primero que lo esté.
    func presentVault() {
        let connected = store.servers.filter { vms[$0.id] != nil }
        guard let server = connected.first(where: { $0.id == selectedServerID }) ?? connected.first else {
            NSSound.beep()
            return
        }
        presentVault(for: server)
    }

    /// ¿Hay algún servidor conectado cuya bóveda se pueda abrir?
    var canPresentVault: Bool {
        store.servers.contains { vms[$0.id] != nil }
    }

    /// Servidores conectados para el selector de la hoja (en el orden de la barra lateral).
    var vaultServerOptions: [VaultServerOption] {
        store.servers.compactMap { server -> VaultServerOption? in
            guard let vm = vms[server.id] else { return nil }
            return VaultServerOption(
                id: server.id, name: server.name,
                transport: vm.service as? any VaultTransport,
                projects: vaultProjectChoices(for: server.id)
            )
        }
    }

    func vaultProjectChoices(for serverID: Server.ID) -> [VaultProjectChoice] {
        VaultProjectChoice.choices(from: vms[serverID]?.projects ?? [])
    }

    func performVaultDecision(_ decision: VaultApprovalDecision, on item: AttentionItem) {
        guard case .vaultApproval(let serverID, let request) = item.destination, let vm = vms[serverID],
              let transport = vm.service as? any VaultTransport else { return }
        guard VaultApprovalInFlight.ids.insert(item.id).inserted else { return }
        Task { @MainActor in
            defer { VaultApprovalInFlight.ids.remove(item.id) }
            do {
                switch decision {
                case .once:
                    try await VaultApprovalAction.approve(request, serverID: serverID, transport: transport, uses: .once)
                case .hour:
                    try await VaultApprovalAction.approve(request, serverID: serverID, transport: transport, uses: .time)
                case .deny:
                    try await VaultApprovalAction.deny(request, transport: transport)
                }
                vm.vaultRequests.removeAll { $0.id == request.id }
            } catch VaultError.presenceDenied {
                return
            } catch VaultError.noDeviceKey {
                vm.operationError = VaultError.noDeviceKey.errorDescription
                if let server = store.server(withID: serverID) { presentVault(for: server) }
            } catch {
                Log.ssh.error("Bóveda: no se pudo responder a la solicitud: \(error.userMessage, privacy: .public)")
                vm.operationError = error.userMessage
                NSSound.beep()
            }
        }
    }
}
