//
//  WorkTrustedDevicesModel.swift
//  ArgosCore
//
//  «Dispositivos que pueden lanzar» (Argos 3.0, fase 3): qué claves acepta cada servidor para
//  las órdenes firmadas, y quitar las de un dispositivo perdido o vendido (se borra su clave
//  del servidor por la conexión de este dispositivo; desde ese momento, sus órdenes se
//  rechazan).
//

import Foundation
import Observation

@MainActor
@Observable
final class WorkTrustedDevicesModel {

    struct Node: Identifiable {
        let id: UUID
        let name: String
        var devices: [WorkTrustedDevice]?
        var error: String?
    }

    /// Un dispositivo que firma, con los servidores que aceptan su clave (Confianza).
    struct SigningDevice: Identifiable, Equatable {
        let keyID: String
        let name: String
        let device: String
        /// La fecha de registro más antigua entre los servidores.
        let added: Date?
        let servers: [String]
        let nodeIDs: [UUID]
        let isCurrent: Bool
        var id: String { keyID }
    }

    private(set) var nodes: [Node]
    /// La clave de este dispositivo (para marcarla en la lista).
    let currentKeyID: String?
    @ObservationIgnored private let transports: [UUID: any WorkTransport]

    init(candidates: [WorkHubCandidate], currentKeyID: String?) {
        nodes = candidates.map { Node(id: $0.id, name: $0.name) }
        transports = Dictionary(candidates.map { ($0.id, $0.transport) }, uniquingKeysWith: { first, _ in first })
        self.currentKeyID = currentKeyID
    }

    func load() async {
        for node in nodes { await reload(node.id) }
    }

    var signingDevices: [SigningDevice] {
        Self.signingDevices(nodes: nodes, currentKeyID: currentKeyID)
    }

    /// Los dispositivos de todos los servidores, una vez cada uno: este primero y luego por
    /// fecha de registro.
    static func signingDevices(nodes: [Node], currentKeyID: String?) -> [SigningDevice] {
        var order: [String] = []
        var found: [String: (device: WorkTrustedDevice, servers: [String], nodeIDs: [UUID], added: Date?)] = [:]
        for node in nodes {
            for device in node.devices ?? [] {
                if var entry = found[device.keyID] {
                    entry.servers.append(node.name)
                    entry.nodeIDs.append(node.id)
                    if let added = device.added, entry.added.map({ added < $0 }) ?? true { entry.added = added }
                    found[device.keyID] = entry
                } else {
                    order.append(device.keyID)
                    found[device.keyID] = (device, [node.name], [node.id], device.added)
                }
            }
        }
        return order.compactMap { (keyID: String) -> SigningDevice? in
            guard let entry = found[keyID] else { return nil }
            return SigningDevice(keyID: keyID, name: entry.device.name, device: entry.device.device, added: entry.added,
                                 servers: entry.servers, nodeIDs: entry.nodeIDs, isCurrent: keyID == currentKeyID)
        }
        .sorted { (a: SigningDevice, b: SigningDevice) -> Bool in
            if a.isCurrent != b.isCurrent { return a.isCurrent }
            return (a.added ?? .distantFuture, a.keyID) < (b.added ?? .distantFuture, b.keyID)
        }
    }

    /// Quita la clave de ese dispositivo de todos los servidores que la aceptan.
    func revoke(_ device: SigningDevice) async {
        let key = WorkTrustedDevice(keyID: device.keyID, device: device.device, name: device.name, added: device.added)
        for nodeID in device.nodeIDs {
            await remove(key, from: nodeID)
        }
    }

    /// Servidores que no se pudieron leer (su lista no entra en la de dispositivos).
    var unreadable: [Node] {
        nodes.filter { $0.error != nil }
    }

    func remove(_ device: WorkTrustedDevice, from nodeID: UUID) async {
        guard let transport = transports[nodeID], let command = WorkTrustedDevices.removeCommand(keyID: device.keyID) else { return }
        do {
            let output = try await transport.runWorkCommand(command)
            guard output.stdout.contains("ARGOS_WORK_KEY_REMOVED") else {
                set(nodeID) { $0.error = String(localized: "No se pudo quitar ese dispositivo.") }
                return
            }
        } catch {
            set(nodeID) { $0.error = error.userMessage }
            return
        }
        await reload(nodeID)
    }

    private func reload(_ nodeID: UUID) async {
        guard let transport = transports[nodeID] else { return }
        do {
            let output = try await transport.runWorkCommand(WorkTrustedDevices.listCommand)
            if let devices = WorkTrustedDevices.parse(output.stdout) {
                set(nodeID) { $0.devices = devices; $0.error = nil }
            } else {
                set(nodeID) { $0.error = String(localized: "No se pudo leer la lista de este servidor.") }
            }
        } catch {
            set(nodeID) { $0.error = error.userMessage }
        }
    }

    private func set(_ nodeID: UUID, _ change: (inout Node) -> Void) {
        guard let index = nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        change(&nodes[index])
    }
}
