//
//  ArgosAppModel+Links.swift
//  Argos
//
//  Enlaces de los avisos en el Mac (fase 6e): `argos://…`, que abre la página de
//  argos.victalejo.dev desde el navegador. Llevan a la vista y al detalle de `ArgosLink`.
//

import AppKit

extension ArgosAppModel {

    func open(_ url: URL) {
        guard let link = ArgosLink(url: url) else {
            Log.store.notice("Se ignora un enlace que no es de los avisos")
            return
        }
        showMainWindow()
        if let view = link.view { destination = view }
        linkOpenRequest = link.boardOpen
        if case .secret(let node, let request) = link {
            if let server = store.server(withID: ArgosLink.serverID(forNode: node, in: store.servers))
                ?? server(withVaultRequest: request) {
                presentVault(for: server)
            } else {
                presentVault()
            }
        }
    }

    /// El servidor cuya bóveda tiene esa petición (el sondeo trae las de cada servidor).
    private func server(withVaultRequest request: String) -> Server? {
        store.servers.first { server in vms[server.id]?.vaultRequests.contains { $0.id == request } ?? false }
    }
}
