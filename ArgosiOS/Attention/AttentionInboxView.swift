//
//  AttentionInboxView.swift
//  ArgosiOS
//
//  La bandeja «Te necesita» en iPhone/iPad: la fila de acceso al principio de la lista de
//  servidores y la hoja con lo pendiente agrupado por servidor. Elegir un elemento lo abre
//  en su sitio por el mismo camino que un aviso tocado (respeta Face ID).
//

import SwiftUI
import UserNotifications

/// Fila al principio de la lista de servidores (solo si hay algo pendiente).
struct AttentionInboxRow: View {
    let items: [AttentionItem]
    let action: () -> Void

    private var responseCount: Int { AttentionList.responseCount(items) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: responseCount > 0 ? "bell.badge.fill" : "bell")
                    .foregroundStyle(responseCount > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .frame(width: 28)
                Text("Te necesita").font(.body.weight(.medium))
                Spacer()
                Text(items.count, format: .number)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Te necesita"))
        .accessibilityValue(Text("\(items.count) pendientes"))
    }
}

/// Hoja con lo pendiente, agrupado por servidor en el orden de la lista.
struct AttentionInboxView: View {
    @Environment(ServerHub.self) private var hub
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Te necesita")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Hecho") { dismiss() }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        let items = hub.attentionItems()
        if items.isEmpty {
            ContentUnavailableView(
                "Nada pendiente",
                systemImage: "checkmark.circle",
                description: Text("Aquí aparece lo que espera tu respuesta en los servidores conectados.")
            )
        } else {
            List {
                ForEach(groups(items), id: \.server.id) { (group: (server: Server, items: [AttentionItem])) in
                    Section(group.server.name) {
                        ForEach(group.items) { (item: AttentionItem) in
                            row(item, serverName: group.server.name)
                        }
                    }
                }
            }
        }
    }

    private func groups(_ items: [AttentionItem]) -> [(server: Server, items: [AttentionItem])] {
        hub.store.servers.compactMap { (server: Server) -> (server: Server, items: [AttentionItem])? in
            let own = items.filter { $0.serverID == server.id }
            return own.isEmpty ? nil : (server, own)
        }
    }

    private func row(_ item: AttentionItem, serverName: String) -> some View {
        Button {
            dismiss()
            hub.openAttention(item)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: item.kind.systemImage)
                    .foregroundStyle(item.needsResponse ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.body.weight(.medium))
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(item.accessibilityLabel(serverName: serverName)))
    }
}

/// «Te necesita» dentro de Ajustes → Avisos: el número del icono de la app.
struct AttentionBadgeSection: View {
    @AppStorage(AttentionCenter.showsBadgeKey) private var showsBadge = true

    var body: some View {
        Section {
            Toggle("Número en el icono de la app", isOn: $showsBadge)
                .onChange(of: showsBadge) { _, on in
                    if !on { Task { try? await UNUserNotificationCenter.current().setBadgeCount(0) } }
                }
        } header: {
            Text("Te necesita")
        } footer: {
            Text("Cuenta lo que espera tu respuesta (Claude pide permiso o te pregunta algo) en los servidores conectados. Se actualiza con Argos abierta.")
        }
    }
}
