//
//  PortPreviewPolicy.swift
//  ArgosCore
//
//  Vista previa integrada de un puerto reenviado (lógica pura): a qué dirección apunta y qué
//  navegaciones permite el WebView. El túnel solo reenvía ESE puerto: la vista previa no
//  debe poder llegar a otros puertos de este dispositivo (otros servicios locales), y lo que
//  no es la web del servidor se abre en el navegador solo si el usuario lo toca.
//

import Foundation

/// Qué se está previsualizando: el puerto local del túnel (la web del puerto remoto).
struct PortPreviewTarget: Codable, Hashable, Identifiable, Sendable {
    let localPort: Int
    let remotePort: Int?
    let serverName: String?

    var id: Int { localPort }
    var url: URL { URL(string: "http://localhost:\(localPort)")! }
    var address: String { "localhost:\(localPort)" }

    init(localPort: Int, remotePort: Int? = nil, serverName: String? = nil) {
        self.localPort = localPort
        self.remotePort = remotePort
        self.serverName = serverName
    }

    init(forward: ActivePortForward, serverName: String?) {
        self.init(localPort: forward.localPort, remotePort: forward.remotePort, serverName: serverName)
    }

    /// De una dirección `http://localhost:PUERTO` (la que devuelve «abrir» de una solicitud).
    init?(url: URL, serverName: String? = nil) {
        guard let host = url.host, PortPreviewPolicy.isLoopback(host), let port = url.port, (1...65535).contains(port) else { return nil }
        self.init(localPort: port, serverName: serverName)
    }
}

enum PortPreviewPolicy {

    enum Decision: Equatable {
        case allow
        /// Un enlace tocado por el usuario hacia otra web: al navegador del sistema.
        case openExternally
        case cancel
    }

    static func isLoopback(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
    }

    /// Navegación del marco principal (los subrecursos y marcos internos los decide la página).
    static func decide(url: URL?, target: PortPreviewTarget, isMainFrame: Bool, isUserLink: Bool) -> Decision {
        guard isMainFrame else { return .allow }
        guard let url, let scheme = url.scheme?.lowercased() else { return .cancel }
        if scheme == "about" { return url.absoluteString == "about:blank" ? .allow : .cancel }
        guard scheme == "http" || scheme == "https", let host = url.host else { return .cancel }
        if isLoopback(host) {
            // Solo el puerto del túnel: otro puerto sería un servicio de ESTE dispositivo.
            let port = url.port ?? (scheme == "https" ? 443 : 80)
            return port == target.localPort ? .allow : .cancel
        }
        return isUserLink ? .openExternally : .cancel
    }
}
