//
//  ArgosLink.swift
//  ArgosCore
//
//  A qué pantalla lleva un enlace de los avisos (Argos 3.0, fase 6e): Hoy, la Bandeja (o una
//  propuesta), una respuesta por aprobar, una tarea, la Oficina o un secreto que espera
//  aprobación en un servidor. Llega de dos formas:
//
//  - `https://argos.victalejo.dev/a/…`: lo que lleva el WhatsApp de avisos (WhatsApp solo deja
//    tocar enlaces web). En el iPhone es un enlace universal y abre Argos directamente; en un
//    navegador, la página redirige a la forma `argos://`.
//  - `argos://…`: la misma ruta con el esquema de la app (la página web, los atajos).
//
//  El enlace viene de fuera (un chat), así que no se da nada por bueno: identificadores con su
//  formato exacto y nada más. El alta de servidores (`argos://add-server`) es otra cosa y la
//  lee `ServerTransfer`.
//

import Foundation

enum ArgosLink: Equatable, Hashable, Sendable {
    case today
    /// La Bandeja; con un id, esa propuesta.
    case inbox(ULID?)
    /// La respuesta por aprobar de una tarea.
    case reply(ULID)
    case task(ULID)
    case office
    /// Un secreto que un agente pidió y espera aprobación. `node` es el servidor como lo nombra
    /// el log de trabajo (el nombre del servidor en Argos, como `WorkTask.ProjectRef.node`);
    /// `nil` si el aviso no lo sabe (la petición no venía de un proyecto).
    case secret(node: String?, request: String)

    static let scheme = "argos"
    static let host = "argos.victalejo.dev"
    /// Prefijo de las rutas en la web (lo demás del dominio no es de la app).
    static let webPrefix = "a"

    /// `nil` si no es un enlace de avisos o algo no tiene el formato esperado.
    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let path = Self.pathParts(components.percentEncodedPath)
        else { return nil }
        let parts: [String]
        switch components.scheme?.lowercased() {
        case Self.scheme:
            // argos://bandeja/ID: el primer tramo es el host.
            guard let host = components.host, !host.isEmpty else { return nil }
            parts = [host] + path
        case "https":
            guard components.host?.lowercased() == Self.host, components.port == nil, path.first == Self.webPrefix
            else { return nil }
            parts = Array(path.dropFirst())
        default:
            return nil
        }
        guard let link = Self.route(parts) else { return nil }
        self = link
    }

    /// Lo que va en un aviso: el enlace web, el único que WhatsApp deja tocar.
    var webURL: URL {
        URL(string: "https://\(Self.host)/\(Self.webPrefix)/" + encodedPath)!
    }

    /// La misma ruta con el esquema de la app.
    var appURL: URL {
        URL(string: "\(Self.scheme)://" + encodedPath)!
    }

    private var encodedPath: String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/;?#%")
        return parts.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }.joined(separator: "/")
    }

    private var parts: [String] {
        switch self {
        case .today: ["hoy"]
        case .inbox(let id): ["bandeja"] + (id.map { [$0.string] } ?? [])
        case .reply(let id): ["respuesta", id.string]
        case .task(let id): ["tarea", id.string]
        case .office: ["oficina"]
        case .secret(let node, let request): ["secreto"] + (node.map { [$0] } ?? []) + [request]
        }
    }

    /// Tramos de la ruta sin codificar; `nil` si alguno no se puede decodificar.
    private static func pathParts(_ encodedPath: String) -> [String]? {
        let parts = encodedPath.split(separator: "/", omittingEmptySubsequences: true).map { $0.removingPercentEncoding }
        return parts.contains(nil) ? nil : parts.compactMap { $0 }
    }

    private static func route(_ parts: [String]) -> ArgosLink? {
        guard let first = parts.first?.lowercased() else { return nil }
        let rest = Array(parts.dropFirst())
        switch (first, rest.count) {
        case ("hoy", 0): return .today
        case ("bandeja", 0): return .inbox(nil)
        case ("bandeja", 1): return ULID(rest[0]).map { .inbox($0) }
        case ("respuesta", 1): return ULID(rest[0]).map { .reply($0) }
        case ("tarea", 1): return ULID(rest[0]).map { .task($0) }
        case ("oficina", 0): return .office
        case ("secreto", 1):
            return isValidRequest(rest[0]) ? .secret(node: nil, request: rest[0]) : nil
        case ("secreto", 2):
            guard isValidNode(rest[0]), isValidRequest(rest[1]) else { return nil }
            return .secret(node: rest[0], request: rest[1])
        default: return nil
        }
    }

    /// Nombre de un servidor: una línea limpia y corta, sin `/` ni empezar por `.` o `-`.
    static func isValidNode(_ node: String) -> Bool {
        WorkEventRules.isClean(node, limit: 64) && node.trimmingCharacters(in: .whitespaces) == node
            && !node.contains("/") && !node.hasPrefix(".") && !node.hasPrefix("-")
    }

    /// `NOMBRE.<cksum>`, como las solicitudes de la bóveda (`VaultApprovalRequest.id`).
    static func isValidRequest(_ request: String) -> Bool {
        let pieces = request.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard pieces.count == 2, VaultSecretName.isValid(pieces[0]), (1...10).contains(pieces[1].count) else { return false }
        return pieces[1].allSatisfy(\.isASCII) && pieces[1].allSatisfy(\.isNumber)
    }
}

// MARK: - Dónde se abre

/// Lo que un enlace abre dentro de las tareas: una propuesta, una respuesta o una tarea.
enum WorkBoardOpen: Hashable, Sendable {
    case proposal(ULID)
    case reply(ULID)
    case task(ULID)

    /// Mac: filas de la Bandeja que le corresponden (`WorkInboxEntry.id`); se elige la primera
    /// que esté. Si no hay ninguna (ya se resolvió), se abre el detalle por navegación.
    var inboxEntryIDs: [String] {
        switch self {
        case .proposal(let id): ["proposal-" + id.string, "resolved-" + id.string]
        case .reply(let id): ["reply-" + id.string, "drafting-" + id.string]
        case .task(let id): ["blocked-" + id.string, "review-" + id.string]
        }
    }
}

extension ArgosLink {

    /// Vista fija donde se abre (barra lateral del Mac, pestaña del iPhone). Un secreto no
    /// cambia de vista: se abre la bóveda de su servidor encima.
    var view: MainDestination? {
        switch self {
        case .today, .task: .today
        case .inbox, .reply: .inbox
        case .office: .office
        case .secret: nil
        }
    }

    /// Detalle que se abre dentro de esa vista.
    var boardOpen: WorkBoardOpen? {
        switch self {
        case .inbox(let id): id.map { .proposal($0) }
        case .reply(let id): .reply(id)
        case .task(let id): .task(id)
        case .today, .office, .secret: nil
        }
    }

    /// El servidor de un nodo: en el log de trabajo un nodo es el nombre del servidor en Argos
    /// (igual que al lanzar una tarea). Si en este dispositivo se llama distinto, no se
    /// encuentra y la app busca la petición en las bóvedas que conoce.
    static func serverID(forNode node: String?, in servers: [Server]) -> Server.ID? {
        guard let node else { return nil }
        return servers.first(where: { $0.name == node })?.id
    }
}
