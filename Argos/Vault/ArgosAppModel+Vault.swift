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

    func vaultProjectChoices(for serverID: Server.ID) -> [VaultProjectChoice] {
        var seen = Set<String>()
        return (vms[serverID]?.projects ?? [])
            .filter { seen.insert($0.path).inserted }
            .map { VaultProjectChoice(name: $0.name, path: $0.path) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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
