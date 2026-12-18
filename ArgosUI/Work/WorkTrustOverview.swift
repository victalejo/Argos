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
    @State private var removing: WorkTrustRule?

    var body: some View {
        Form {
            Section {
                if rules.isEmpty {
                    Text("Nada se hace sin preguntarte. Las reglas se activan desde una tarea, una propuesta o una respuesta.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(rules) { (rule: WorkTrustRule) in
                        WorkTrustRuleRow(rule: rule, projectName: projectName(rule.project)) { removing = rule }
                    }
                }
            } header: {
                Text("Lo que se hace sin preguntarte")
            } footer: {
                Text("Todo viene apagado. Cada regla la activas tú y va firmada por un dispositivo tuyo: si alguien entra al central, lo único que puede hacer es meter propuestas falsas en la Bandeja.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Confianza")
        .confirmationDialog("¿Quitar esta regla?", isPresented: removingBinding, titleVisibility: .visible,
                            presenting: removing) { (rule: WorkTrustRule) in
            Button("Quitar", role: .destructive) { remove(rule) }
            Button("Cancelar", role: .cancel) {}
        } message: { (rule: WorkTrustRule) in
            Text(WorkTrustRuleRow.removalMessage(rule))
        }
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
}

/// Una regla: qué es, a qué se aplica, qué puede pasar y quién la firmó.
private struct WorkTrustRuleRow: View {
    let rule: WorkTrustRule
    let projectName: String?
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(subject).font(.callout)
                Text(consequence).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(signature).font(.caption.monospaced()).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            Button("Quitar", role: .destructive, action: onRemove)
                .controlSize(.small)
        }
        .padding(.vertical, 3)
    }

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
        let device: String
        switch rule.signer {
        case .mac: device = "Mac"
        case .mobile: device = "iPhone/iPad"
        case .other: device = rule.device
        }
        let date = rule.created.formatted(.dateTime.day().month(.abbreviated))
        return String(localized: "Firmada · \(device) · \(date)")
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
