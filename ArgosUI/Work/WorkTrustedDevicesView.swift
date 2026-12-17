//
//  WorkTrustedDevicesView.swift
//  ArgosUI
//
//  «Dispositivos que pueden lanzar» (Mac e iPhone/iPad): por servidor, los dispositivos cuyas
//  órdenes firmadas acepta, y quitar uno. La lógica está en `WorkTrustedDevicesModel`.
//

import SwiftUI

struct WorkTrustedDevicesView: View {
    @State private var model: WorkTrustedDevicesModel
    @State private var removing: (device: WorkTrustedDevice, nodeID: UUID)?
    @Environment(\.dismiss) private var dismiss

    init(candidates: [WorkHubCandidate]) {
        _model = State(initialValue: WorkTrustedDevicesModel(candidates: candidates,
                                                             currentKeyID: try? WorkDeviceKey.signer().keyID))
    }

    var body: some View {
        NavigationStack {
            Form { content }
                .formStyle(.grouped)
                .navigationTitle(Text("Dispositivos que pueden lanzar"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cerrar") { dismiss() }
                    }
                }
                .task { await model.load() }
                .confirmationDialog("¿Quitar este dispositivo?", isPresented: removingBinding, titleVisibility: .visible) {
                    Button("Quitar", role: .destructive) { confirmRemoval() }
                } message: {
                    Text("El servidor dejará de lanzar lo que programe ese dispositivo, incluidas las órdenes que ya estén en cola.")
                }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 420)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        Section {
            Text("Cada dispositivo firma lo que programa y el servidor solo lo lanza si tiene su clave. La clave se registra al programar una tarea desde ese dispositivo.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        ForEach(model.nodes) { (node: WorkTrustedDevicesModel.Node) in
            Section(node.name) { nodeRows(node) }
        }
    }

    @ViewBuilder
    private func nodeRows(_ node: WorkTrustedDevicesModel.Node) -> some View {
        if let error = node.error {
            Text(error).foregroundStyle(.red)
        }
        if let devices = node.devices {
            if devices.isEmpty {
                Text("Ningún dispositivo registrado.").foregroundStyle(.secondary)
            }
            ForEach(devices) { (device: WorkTrustedDevice) in
                deviceRow(device, nodeID: node.id)
            }
        } else if node.error == nil {
            ProgressView()
        }
    }

    private func deviceRow(_ device: WorkTrustedDevice, nodeID: UUID) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name.isEmpty ? device.keyID : device.name)
                Text(detail(device)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Quitar", role: .destructive) { removing = (device, nodeID) }
                .buttonStyle(.borderless)
        }
    }

    private func detail(_ device: WorkTrustedDevice) -> String {
        var parts = [device.device.isEmpty ? device.keyID : device.device]
        if let added = device.added {
            parts.append(added.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: WorkCalendar.zone)))
        }
        if device.keyID == model.currentKeyID { parts.append(String(localized: "este dispositivo")) }
        return parts.joined(separator: " · ")
    }

    private var removingBinding: Binding<Bool> {
        Binding<Bool>(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private func confirmRemoval() {
        guard let removing else { return }
        self.removing = nil
        Task { await model.remove(removing.device, from: removing.nodeID) }
    }
}
