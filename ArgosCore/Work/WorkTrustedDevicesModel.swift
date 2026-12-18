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
