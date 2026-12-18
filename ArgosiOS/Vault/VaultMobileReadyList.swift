//
//  VaultMobileReadyList.swift
//  ArgosiOS
//
//  La bóveda abierta en el iPhone/iPad: desbloqueo para los agentes, solicitudes de
//  aprobación, secretos (deslizar para ver o eliminar, tocar para editar) y actividad.
//

import SwiftUI
import UIKit

struct VaultMobileDraft: Identifiable {
    let id = UUID()
    var draft: VaultSecretDraft
}

struct VaultMobileReadyList: View {
    let model: VaultSheetModel
    let projects: [VaultProjectChoice]

    @State private var editing: VaultMobileDraft?
    @State private var toDelete: String?
    @State private var revealed: (name: String, value: String)?

    var body: some View {
        List {
            VaultMobileLockSection(model: model)
            if !model.requests.isEmpty {
                requestsSection
            }
            secretsSection
            activitySection
            Section {
                Text("En Bash, Claude escribe {{secret:NOMBRE}} y Argos lo inyecta al ejecutar; la salida vuelve con el valor tachado. Los Claude ya abiertos lo verán al reiniciarlos.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .refreshable { await model.refresh() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Añadir secreto…", systemImage: "plus") { editing = VaultMobileDraft(draft: .new()) }
            }
        }
        .sheet(item: $editing) { (item: VaultMobileDraft) in
            VaultMobileEditor(draft: item.draft, projects: projects, model: model)
        }
        .confirmationDialog(deleteTitle, isPresented: deleteBinding, titleVisibility: .visible) {
            Button("Eliminar", role: .destructive) { confirmDelete() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Los agentes dejarán de poder usarlo. Los archivos ya escritos con él no cambian.")
        }
        .alert(revealed?.name ?? "", isPresented: revealBinding) {
            Button("Copiar") { copyRevealed() }
            Button("Cerrar", role: .cancel) {}
        } message: {
            Text(revealed?.value ?? "")
        }
    }

    // MARK: Secciones

    private var requestsSection: some View {
        Section("Solicitudes de los agentes") {
            ForEach(model.requests) { (request: VaultApprovalRequest) in
                VaultMobileRequestRow(request: request, model: model)
            }
        }
    }

    @ViewBuilder
    private var secretsSection: some View {
        Section("Secretos") {
            if model.secrets.isEmpty {
                Text("Añade uno, o pide a Claude que cree uno con argos-secret generate: lo guardará sin verlo.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.secrets) { (secret: VaultSecretSummary) in
                Button { editing = VaultMobileDraft(draft: .editing(secret)) } label: {
                    VaultMobileSecretRow(secret: secret, projects: projects)
                }
                .foregroundStyle(.primary)
                .swipeActions(edge: .trailing) {
                    Button("Eliminar…", role: .destructive) { toDelete = secret.name }
                    Button("Ver") { reveal(secret.name) }.tint(.blue)
                }
            }
        }
    }

    private var activitySection: some View {
        Section {
            DisclosureGroup("Actividad") {
                if model.audit.isEmpty {
                    Text("Sin actividad todavía.").foregroundStyle(.secondary)
                }
                ForEach(Array(model.audit.prefix(50).enumerated()), id: \.offset) { (pair: (offset: Int, element: VaultAuditEntry)) in
                    VaultMobileActivityRow(entry: pair.element)
                }
            }
        }
    }

    // MARK: Acciones

    private var deleteTitle: String {
        String(localized: "¿Eliminar «\(toDelete ?? "")»?")
    }

    private var deleteBinding: Binding<Bool> {
        Binding<Bool>(get: { toDelete != nil }, set: { (shown: Bool) in if !shown { toDelete = nil } })
    }

    private var revealBinding: Binding<Bool> {
        Binding<Bool>(get: { revealed != nil }, set: { (shown: Bool) in if !shown { revealed = nil } })
    }

    private func confirmDelete() {
        guard let name = toDelete else { return }
        toDelete = nil
        Task { await model.delete(name) }
    }

    private func reveal(_ name: String) {
        Task {
            if let value = await model.reveal(name) { revealed = (name, value) }
        }
    }

    /// Al portapapeles solo de este dispositivo y durante un minuto.
    private func copyRevealed() {
        guard let value = revealed?.value else { return }
        UIPasteboard.general.setItems(
            [["public.utf8-plain-text": value]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
        )
        revealed = nil
    }
}

private struct VaultMobileLockSection: View {
    let model: VaultSheetModel

    var body: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: model.isServerUnlocked ? "lock.open.fill" : "lock.fill")
                    .foregroundStyle(model.isServerUnlocked ? Color.green : Color.secondary)
                statusText
            }
            Menu(menuTitle) {
                ForEach(VaultSheetModel.unlockChoices, id: \.self) { (hours: Double) in
                    Button(String(localized: "\(Int(hours)) h")) { Task { await model.unlockServer(hours: hours) } }
                }
                if model.longUnlock == .allowed {
                    Divider()
                    Button("30 días (oficina)") { Task { await model.unlockServerLong() } }
                }
            }
            if model.isServerUnlocked {
                Button("Bloquear", role: .destructive) { Task { await model.lockServer() } }
            }
        } footer: {
            longUnlockFooter
        }
    }

    @ViewBuilder
    private var longUnlockFooter: some View {
        switch model.longUnlock {
        case .allowed:
            Text("Todos sus secretos son de oficina: puedes dejarla desbloqueada 30 días para que los puestos trabajen sin ti.")
        case .notOffice(let names) where names.count < model.secrets.count:
            Text("Para dejarla desbloqueada 30 días, todos sus secretos deben ser de oficina. No lo son: \(names.joined(separator: ", ")).")
        case .notOffice, .empty:
            EmptyView()
        }
    }

    @ViewBuilder
    private var statusText: some View {
        if let until = model.serverUnlockedUntil {
            Text(VaultLongUnlock.untilText(until))
        } else {
            Text("Bloqueada: los agentes no pueden usar ningún secreto")
        }
    }

    private var menuTitle: LocalizedStringKey {
        model.isServerUnlocked ? "Ampliar" : "Desbloquear para los agentes"
    }
}

private struct VaultMobileRequestRow: View {
    let request: VaultApprovalRequest
    let model: VaultSheetModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Quiere usar el secreto «\(request.name)» (\(request.action))")).font(.subheadline)
            Text(request.directory).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            HStack {
                Button("Permitir una vez") { Task { await model.approve(request, uses: .once) } }
                    .buttonStyle(.borderedProminent)
                Button("Durante 1 hora") { Task { await model.approve(request, uses: .time) } }
                    .buttonStyle(.bordered)
                Button("Rechazar", role: .destructive) { Task { await model.deny(request) } }
                    .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

private struct VaultMobileSecretRow: View {
    let secret: VaultSecretSummary
    let projects: [VaultProjectChoice]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(secret.name).font(.body.monospaced().weight(.medium))
                if secret.meta.requiresApproval {
                    Image(systemName: "hand.raised").foregroundStyle(.orange)
                        .accessibilityLabel(Text("Pide aprobación"))
                }
            }
            Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private var details: String {
        var parts: [String]
        switch secret.meta.scope {
        case .global:
            parts = [String(localized: "Todos los proyectos")]
        case .projects(let paths):
            parts = [paths.map { (path: String) -> String in
                projects.first { $0.path == path }?.name ?? (path as NSString).lastPathComponent
            }.joined(separator: ", ")]
        }
        if secret.meta.createdBy == "cli" { parts.append(String(localized: "creado por un agente")) }
        if !secret.meta.description.isEmpty { parts.append(secret.meta.description) }
        return parts.joined(separator: " · ")
    }
}

private struct VaultMobileActivityRow: View {
    let entry: VaultAuditEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(entry.action) \(entry.name) · \(entry.result)").font(.caption.monospaced())
            Text(Date(timeIntervalSince1970: TimeInterval(entry.timestamp)).formatted(date: .abbreviated, time: .shortened))
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
