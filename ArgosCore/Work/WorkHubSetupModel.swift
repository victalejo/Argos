//
//  WorkHubSetupModel.swift
//  ArgosCore
//
//  Asistente «Configurar central» de las tareas: crea la clave de cada nodo, instala el
//  central con el usuario de Argos en ese servidor (sin root) y conecta cada nodo fijando la
//  host key del central que coincide con la huella TOFU.
//

import Foundation

/// Un servidor de Argos que puede ser central o nodo.
struct WorkHubCandidate: Identifiable, Sendable {
    let id: UUID
    let name: String
    let host: String
    let port: Int
    /// Usuario SSH con el que Argos entra: el central corre con él y los nodos entran con él.
    let user: String
    /// Huella de su host key que la app ya verificó (`nil` si aún no se conectó).
    let fingerprint: String?
    let transport: any WorkTransport
}

@MainActor
@Observable
final class WorkHubSetupModel {

    enum Step: Equatable {
        case choose
        case working(String)
        case done
    }

    struct NodeResult: Identifiable, Equatable {
        let id: UUID
        let name: String
        let error: String?
        /// Conectado, pero con algo que saber.
        var note: String?
    }

    let candidates: [WorkHubCandidate]
    var centralID: UUID? { didSet { if let central { hubHost = central.host; hubPort = central.port } } }
    var hubHost = ""
    var hubPort = 22
    var nodeIDs: Set<UUID>
    private(set) var step = Step.choose
    private(set) var results: [NodeResult] = []
    private(set) var error: String?

    init(candidates: [WorkHubCandidate], centralID: UUID? = nil) {
        self.candidates = candidates
        self.nodeIDs = Set(candidates.map(\.id))
        self.centralID = centralID ?? candidates.first?.id
        if let central { hubHost = central.host; hubPort = central.port }
    }

    var central: WorkHubCandidate? { candidates.first { $0.id == centralID } }

    var canStart: Bool {
        central?.fingerprint != nil && !nodeIDs.isEmpty && !hubHost.isEmpty && (1...65_535).contains(hubPort)
    }

    /// Paso 1: claves de los nodos e instalación del central.
    func prepare() async {
        guard let central, central.fingerprint != nil else {
            error = String(localized: "Abre antes el central en Argos para que su huella quede verificada.")
            return
        }
        error = nil
        let nodes = candidates.filter { nodeIDs.contains($0.id) }
        let names = WorkHubSetup.nodeNames(for: nodes.map(\.name))
        step = .working(String(localized: "Instalando el central en \(central.name)…"))
        guard let home = try? await central.transport.runWorkCommand(WorkHubSetup.homeCommand),
              let hubPath = WorkHubSetup.hubPath(home: home.stdout) else {
            fail(String(localized: "No se pudo leer la carpeta personal del usuario en el central."))
            return
        }
        var lines: [String] = []
        for (node, name) in zip(nodes, names) {
            step = .working(String(localized: "Preparando la clave de \(node.name)…"))
            do {
                let key = try await publicKey(of: node)
                guard let line = WorkHubScript.authorizedKeyLine(node: name, publicKey: key, hubPath: hubPath) else {
                    throw WorkLogError.unexpected(String(key.prefix(120)))
                }
                lines.append(line)
            } catch {
                fail(String(localized: "\(node.name): \(error.userMessage)"))
                return
            }
        }
        let script = WorkHubSetup.installScript(authorizedKeys: lines, nodes: names)
        step = .working(String(localized: "Instalando el central en \(central.name)…"))
        do {
            let reply = WorkHubSetup.InstallReply(try await central.transport.runWorkCommand("sh -s", input: Data(script.utf8)))
            if let message = reply.message {
                fail(message)
                return
            }
        } catch {
            fail(String(localized: "\(central.name): \(error.userMessage)"))
            return
        }
        await connectNodes()
    }

    /// Paso 2: cada nodo fija la host key del central y sincroniza.
    func connectNodes() async {
        guard let central, let fingerprint = central.fingerprint else { return }
        var results: [NodeResult] = []
        for node in candidates where nodeIDs.contains(node.id) {
            step = .working(String(localized: "Conectando \(node.name) con el central…"))
            results.append(await connect(node, fingerprint: fingerprint, hubUser: central.user))
        }
        self.results = results
        step = .done
    }

    func reset() {
        step = .choose
        results = []
        error = nil
    }

    // MARK: - Pasos sueltos

    private func publicKey(of node: WorkHubCandidate) async throws -> String {
        let output = try await node.transport.runWorkCommand("\(WorkScript.installCommand) && \(WorkScript.hubKeyCommand)")
        guard output.exitCode == 0,
              let line = output.stdout.split(separator: "\n").first(where: { $0.hasPrefix("ssh-ed25519 ") }) else {
            throw WorkLogError.failed(String(output.stderr.prefix(300)))
        }
        return String(line)
    }

    private func connect(_ node: WorkHubCandidate, fingerprint: String, hubUser: String) async -> NodeResult {
        func result(error: String? = nil, note: String? = nil) -> NodeResult {
            NodeResult(id: node.id, name: node.name, error: error, note: note)
        }
        do {
            let scan = try await node.transport.runWorkCommand(WorkHubSetup.scanCommand(host: hubHost, port: hubPort))
            guard let key = WorkHubSetup.matchingKey(scanOutput: scan.stdout, fingerprint: fingerprint) else {
                return result(error: String(localized: "No ve en \(hubHost) la misma host key que Argos verificó del central."))
            }
            let command = "\(WorkScript.installCommand) && \(WorkScript.hubSetCommand(host: hubHost, port: hubPort, user: hubUser))"
            let reply = try await node.transport.runWorkCommand(command, input: Data((key + "\n").utf8))
            guard reply.hasPrefix("ARGOS_WORK_HUB_SET") else { return result(error: reply) }
            let note = reply.hasSuffix(" nocron")
                ? String(localized: "No se pudo programar en su crontab: sincroniza solo mientras alguna app de Argos está abierta.")
                : nil
            let sync = try await node.transport.runWorkCommand(WorkScript.syncCommand)
            guard sync.exitCode == 0 else {
                let reason = String(sync.stderr.split(separator: "\n").first ?? "").replacingOccurrences(of: "argos-work: ", with: "")
                return result(error: reason, note: note)
            }
            return result(note: note)
        } catch {
            return result(error: error.userMessage)
        }
    }

    private func fail(_ message: String) {
        error = message
        step = .choose
    }
}
