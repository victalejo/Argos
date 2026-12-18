//
//  WorkTrustOverview.swift
//  ArgosUI
//
//  «Confianza» (Mac e iPhone/iPad): lo que se hace sin preguntarte, regla por regla, con
//  quién la firmó y cómo quitarla. Todo viene apagado: cada regla la activó un dispositivo tuyo.
//

import SwiftUI

struct WorkTrustOverview: View {
    let store: WorkLogStore
    let projects: [WorkTask.ProjectRef]
    /// Servidores conectados, para la lista de dispositivos que firman.
    let hubCandidates: () -> [WorkHubCandidate]
    @State private var removing: WorkTrustRule?
    @State private var devices: WorkTrustedDevicesModel?
    @State private var revoking: WorkTrustedDevicesModel.SigningDevice?

    var body: some View {
        Form {
            Section {
                Text("Todo viene apagado. Cada regla la activas tú y va firmada por un dispositivo tuyo.")
                    .foregroundStyle(.secondary)
            }
            rulesSection
            devicesSection
        }
        .formStyle(.grouped)
        .navigationTitle("Confianza")
        .task { await loadDevices() }
        .confirmationDialog("¿Quitar esta regla?", isPresented: removingBinding, titleVisibility: .visible,
                            presenting: removing) { (rule: WorkTrustRule) in
            Button("Quitar", role: .destructive) { remove(rule) }
            Button("Cancelar", role: .cancel) {}
        } message: { (rule: WorkTrustRule) in
            Text(WorkTrustRuleRow.removalMessage(rule))
        }
        .confirmationDialog("¿Revocar este dispositivo?", isPresented: revokingBinding, titleVisibility: .visible,
                            presenting: revoking) { (device: WorkTrustedDevicesModel.SigningDevice) in
            Button("Revocar", role: .destructive) { revoke(device) }
            Button("Cancelar", role: .cancel) {}
        } message: { (device: WorkTrustedDevicesModel.SigningDevice) in
            Text(revokeMessage(device))
        }
    }

    // MARK: - Reglas

    private var rulesSection: some View {
        Section {
            if rules.isEmpty {
                Text("Nada se hace sin preguntarte. Las reglas se activan desde una tarea, una propuesta o una respuesta.")
                    .foregroundStyle(.secondary)
            } else {
                #if os(macOS)
                WorkTrustTableHeader()
                #endif
                ForEach(rules) { (rule: WorkTrustRule) in
                    WorkTrustRuleRow(rule: rule, projectName: projectName(rule.project)) { removing = rule }
                }
            }
        } header: {
            HStack {
                Text("Lo que se hace sin preguntarte")
                Spacer()
                if !rules.isEmpty {
                    Text(rulesCount).foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Ningún servidor puede falsificar estas firmas. Si alguien entra al central, lo único que puede hacer es meter propuestas falsas en la Bandeja: nada se ejecuta sin una firma tuya.")
        }
    }

    private var rulesCount: String {
        String(localized: "\(rules.count) reglas activas")
    }

    private var rules: [WorkTrustRule] {
        WorkTrustRule.rules(tasks: store.policies, sources: store.sourcePolicies, replies: store.replyPolicies)
    }

    private func projectName(_ id: UUID) -> String? {
        projects.first { $0.id == id }?.name
    }

    private var removingBinding: Binding<Bool> {
        Binding<Bool>(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private func remove(_ rule: WorkTrustRule) {
        switch rule {
        case .launchChat(let policy): store.removeSourceTrust(policy)
        case .reply(let policy): store.removeReplyTrust(policy)
        case .repeatTask(let policy): store.removeTrust(policy)
        }
    }

    // MARK: - Dispositivos

    @ViewBuilder
    private var devicesSection: some View {
        Section {
            if let devices {
                let list = devices.signingDevices
                if list.isEmpty && devices.unreadable.isEmpty {
                    if devices.nodes.isEmpty {
                        Text("Conecta un servidor para ver qué dispositivos aceptan.").foregroundStyle(.secondary)
                    } else if devices.nodes.contains(where: { $0.devices == nil }) {
                        ProgressView()
                    } else {
                        Text("Ningún dispositivo ha firmado todavía. Su clave se registra al programar una tarea o activar una regla desde él.")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(list) { (device: WorkTrustedDevicesModel.SigningDevice) in
                    WorkSigningDeviceRow(device: device) { revoking = device }
                }
                ForEach(devices.unreadable) { (node: WorkTrustedDevicesModel.Node) in
                    Text(String(localized: "No se pudo leer «\(node.name)»: \(node.error ?? "")")).font(.caption).foregroundStyle(.red)
                }
            } else {
                ProgressView()
            }
        } header: {
            Text("Dispositivos que firman")
        } footer: {
            Text("Cada servidor solo acepta lo firmado por los dispositivos de esta lista. Revocar uno borra su clave de todos los servidores que la tenían.")
        }
    }

    private func loadDevices() async {
        let model = WorkTrustedDevicesModel(candidates: hubCandidates(), currentKeyID: try? WorkDeviceKey.signer().keyID)
        devices = model
        await model.load()
    }

    private var revokingBinding: Binding<Bool> {
        Binding<Bool>(get: { revoking != nil }, set: { if !$0 { revoking = nil } })
    }

    private func revokeMessage(_ device: WorkTrustedDevicesModel.SigningDevice) -> String {
        String(localized: "Los servidores dejarán de aceptar lo que firme «\(WorkSigningDeviceRow.title(device))», también las órdenes y reglas que ya estén en cola.")
    }

    private func revoke(_ device: WorkTrustedDevicesModel.SigningDevice) {
        guard let devices else { return }
        Task { await devices.revoke(device) }
    }
}

/// Un dispositivo que firma: nombre, desde cuándo y qué servidores lo aceptan.
private struct WorkSigningDeviceRow: View {
    let device: WorkTrustedDevicesModel.SigningDevice
    let onRevoke: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(Self.title(device)).font(.body.weight(.semibold))
                    if device.isCurrent {
                        Text("este").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !device.isCurrent {
                Button("Revocar…", role: .destructive, action: onRevoke)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 3)
    }

    static func title(_ device: WorkTrustedDevicesModel.SigningDevice) -> String {
        if !device.name.isEmpty { return device.name }
        return device.device.isEmpty ? device.keyID : device.device
    }

    private var symbol: String {
        switch WorkTrustRule.signer(device: device.device) {
        case .mac: return "laptopcomputer"
        case .mobile: return "iphone"
        case .other: return "key"
        }
    }

    private var detail: String {
        var parts: [String] = []
        if let added = device.added {
            let date = added.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: WorkCalendar.zone))
            parts.append(String(localized: "desde el \(date)"))
        }
        parts.append(String(localized: "lo aceptan: \(device.servers.joined(separator: ", "))"))
        return parts.joined(separator: " · ")
    }
}

#if os(macOS)
/// Las columnas de la tabla de reglas en el Mac.
private struct WorkTrustTableHeader: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Color.clear.frame(width: 20, height: 1)
            Text("REGLA").frame(width: WorkTrustRuleRow.ruleWidth, alignment: .leading)
            Text("QUÉ PUEDE PASAR").frame(maxWidth: .infinity, alignment: .leading)
            Text("FIRMADA").frame(width: WorkTrustRuleRow.signedWidth, alignment: .leading)
            Color.clear.frame(width: 60, height: 1)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)
    }
}
#endif

/// Una regla: qué es, a qué se aplica, qué puede pasar y quién la firmó.
private struct WorkTrustRuleRow: View {
    let rule: WorkTrustRule
    let projectName: String?
    let onRemove: () -> Void

    static let ruleWidth: CGFloat = 230
    static let signedWidth: CGFloat = 120

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 20)
            #if os(macOS)
            tableColumns
            #else
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(subject).font(.callout)
                Text(consequence).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(signature).font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            #endif
            Button("Quitar", role: .destructive, action: onRemove)
                .controlSize(.small)
                .frame(width: 60, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }

    #if os(macOS)
    /// Regla · qué puede pasar · firmada, en columnas como la tabla del diseño.
    @ViewBuilder
    private var tableColumns: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.body.weight(.semibold))
            Text(subject).font(.callout).foregroundStyle(.secondary)
        }
        .frame(width: Self.ruleWidth, alignment: .leading)
        Text(consequence).font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        Text(signedBy).font(.caption).foregroundStyle(.secondary)
            .frame(width: Self.signedWidth, alignment: .leading)
    }
    #endif

    private var symbol: String {
        switch rule {
        case .launchChat: return "bolt.badge.checkmark"
        case .reply(let policy): return policy.auto ? "paperplane.circle" : "checkmark.message"
        case .repeatTask: return "repeat.circle"
        }
    }

    private var title: String {
        switch rule {
        case .launchChat: return String(localized: "Aceptar y lanzar solas")
        case .reply(let policy):
            return policy.auto ? String(localized: "Responder sin borrador") : String(localized: "Acuse de recibo")
        case .repeatTask: return String(localized: "Lanzar sola cada vez")
        }
    }

    private var subject: String {
        switch rule {
        case .launchChat(let policy):
            return String(localized: "WhatsApp · «\(policy.chatName)»")
        case .reply(let policy):
            return String(localized: "Chat · «\(policy.chatName)»")
        case .repeatTask(let policy):
            return String(localized: "Tarea · «\(policy.title)», \(WorkTaskStyle.repeatLabel(policy.recurrence).lowercased())")
        }
    }

    private var consequence: String {
        let project = projectName ?? String(localized: "su proyecto")
        switch rule {
        case .launchChat:
            return String(localized: "Cualquiera en ese chat puede poner a trabajar un agente en \(project) sin que lo revises.")
        case .reply(let policy):
            if policy.auto && !policy.ack.isEmpty {
                return String(localized: "Las respuestas salen sin que las leas antes y, al aceptar una tarea, se responde «\(policy.ack)».")
            }
            if policy.auto {
                return String(localized: "Las respuestas a «\(policy.chatName)» salen sin que las leas antes.")
            }
            return String(localized: "Al aceptar una tarea se responde «\(policy.ack)» a quien la pidió.")
        case .repeatTask:
            return String(localized: "Corre en cada repetición sin que la arranques tú, en \(project).")
        }
    }

    private var signature: String {
        String(localized: "Firmada · \(signedBy)")
    }

    /// Quién y cuándo: «Mac · 2 dic».
    private var signedBy: String {
        let device: String
        switch rule.signer {
        case .mac: device = "Mac"
        case .mobile: device = "iPhone/iPad"
        case .other: device = rule.device
        }
        let date = rule.created.formatted(.dateTime.day().month(.abbreviated))
        return "\(device) · \(date)"
    }

    static func removalMessage(_ rule: WorkTrustRule) -> String {
        switch rule {
        case .launchChat(let policy):
            return String(localized: "Lo que llegue de «\(policy.chatName)» volverá a esperar en la Bandeja.")
        case .reply(let policy):
            return String(localized: "Las respuestas a «\(policy.chatName)» volverán a esperar a que las revises y no se enviará el acuse de recibo.")
        case .repeatTask:
            return String(localized: "Las próximas repeticiones esperarán a que las lances tú.")
        }
    }
}
