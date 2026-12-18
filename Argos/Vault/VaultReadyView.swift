//
//  VaultReadyView.swift
//  Argos
//
//  La bóveda abierta: estado del desbloqueo en el servidor, la lista de secretos (sin
//  valores) con sus acciones y la actividad reciente de los agentes.
//

import AppKit
import SwiftUI

/// Borrador del formulario como elemento de `.sheet(item:)`.
struct VaultDraftItem: Identifiable {
    let id = UUID()
    var draft: VaultSecretDraft
}

struct VaultReadyView: View {
    let model: VaultSheetModel
    let projects: [VaultProjectChoice]
    /// En la pestaña Secretos de un proyecto: solo lo que toca a esa carpeta.
    var filter: VaultProjectFilter? = nil

    @State private var editing: VaultDraftItem?
    @State private var toDelete: String?
    @State private var revoking: VaultGrant?
    @State private var revealed: (name: String, value: String)?
    @State private var showsActivity = false
    @State private var searchText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VaultServerLockBar(model: model)
            Divider()
            if !requests.isEmpty {
                VaultRequestsList(model: model, requests: requests)
                Divider()
            }
            secretsList
            Divider()
            footer
        }
        .sheet(item: $editing) { (item: VaultDraftItem) in
            VaultSecretEditor(draft: item.draft, projects: projects, model: model) { editing = nil }
        }
        .confirmationDialog(deleteTitle, isPresented: deleteBinding, titleVisibility: .visible) {
            Button("Eliminar", role: .destructive) { confirmDelete() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Los agentes dejarán de poder usarlo. Los archivos ya escritos con él no cambian.")
        }
        .confirmationDialog(revokeTitle, isPresented: revokeBinding, titleVisibility: .visible,
                            presenting: revoking) { (grant: VaultGrant) in
            Button("Retirar", role: .destructive) { Task { await model.revokeGrant(grant) } }
            Button("Cancelar", role: .cancel) {}
        } message: { (_: VaultGrant) in
            Text("Los agentes volverán a pedir tu aprobación para usarlo.")
        }
        .alert(revealTitle, isPresented: revealBinding) {
            Button("Copiar") { copyRevealed() }
            Button("Cerrar", role: .cancel) {}
        } message: {
            Text(revealed?.value ?? "")
        }
    }

    // MARK: Lista

    @ViewBuilder
    private var secretsList: some View {
        if visibleSecrets.isEmpty {
            VStack(spacing: 8) {
                Text(filter == nil ? String(localized: "Aún no hay secretos.") : String(localized: "Ningún secreto alcanza a este proyecto."))
                    .font(.headline)
                Text("Añade uno, o pide a Claude que cree uno con argos-secret generate: lo guardará sin verlo.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                searchBar
                secretListBody
            }
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Buscar secreto…", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .disableAutocorrection(true)
            if !searchText.isEmpty {
                Button(action: { searchText = "" }) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var secretListBody: some View {
        if filteredSecrets.isEmpty {
            VStack(spacing: 8) {
                Text("No hay secretos que coincidan con la búsqueda.").font(.headline)
                Text("Prueba con un nombre diferente o revisa si el secreto existe.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(filteredSecrets) { (secret: VaultSecretSummary) in
                VaultSecretRow(secret: secret, projects: projects, grantText: grantText(secret),
                               onRevoke: model.grant(for: secret.name).map { (grant: VaultGrant) in { revoking = grant } },
                               onEdit: { editing = VaultDraftItem(draft: .editing(secret)) },
                               onReveal: { reveal(secret.name) },
                               onDelete: { toDelete = secret.name })
            }
            .listStyle(.inset)
        }
    }

    /// Los de la bóveda o, en un proyecto, los que lo alcanzan.
    private var visibleSecrets: [VaultSecretSummary] {
        guard let filter else { return model.secrets }
        return model.secrets.filter { filter.includes($0) }
    }

    private var requests: [VaultApprovalRequest] {
        guard let filter else { return model.requests }
        return model.requests.filter { filter.includes($0) }
    }

    private var activity: [VaultAuditEntry] {
        guard let filter else { return model.audit }
        return model.audit.filter { filter.includes($0) }
    }

    /// Solo en los que piden aprobación: la concesión vigente o que se pedirá al usarlo.
    private func grantText(_ secret: VaultSecretSummary) -> String? {
        guard secret.meta.requiresApproval else { return nil }
        return model.grant(for: secret.name)?.label ?? String(localized: "ninguna: se pide al usarlo")
    }

    /// Filtra por nombre o descripción (nunca por el valor, que no está aquí).
    private var filteredSecrets: [VaultSecretSummary] {
        guard !searchText.isEmpty else { return visibleSecrets }
        return visibleSecrets.filter {
            $0.name.localizedStandardContains(searchText)
                || $0.meta.description.localizedStandardContains(searchText)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Añadir secreto…", systemImage: "plus") {
                    editing = VaultDraftItem(draft: .new(projects: filter.map { [$0.path] } ?? []))
                }
                Spacer()
                Toggle("Actividad", isOn: $showsActivity).toggleStyle(.button)
                Button("Actualizar", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .labelStyle(.iconOnly)
                    .help("Actualizar")
            }
            if showsActivity {
                VaultActivityList(entries: activity)
            }
            Text("En Bash, Claude escribe {{secret:NOMBRE}} y Argos lo inyecta al ejecutar; la salida vuelve con el valor tachado. Los Claude ya abiertos lo verán al reiniciarlos.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
    }

    // MARK: Acciones

    private var deleteTitle: String {
        String(localized: "¿Eliminar «\(toDelete ?? "")»?")
    }

    private var deleteBinding: Binding<Bool> {
        Binding<Bool>(get: { toDelete != nil }, set: { (shown: Bool) in if !shown { toDelete = nil } })
    }

    private var revokeTitle: String {
        String(localized: "¿Retirar la concesión de «\(revoking?.name ?? "")»?")
    }

    private var revokeBinding: Binding<Bool> {
        Binding<Bool>(get: { revoking != nil }, set: { (shown: Bool) in if !shown { revoking = nil } })
    }

    private var revealTitle: String {
        revealed?.name ?? ""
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

    private func copyRevealed() {
        guard let value = revealed?.value else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        revealed = nil
    }
}

/// Agentes que esperan aprobación (también llegan a «Te necesita»).
private struct VaultRequestsList: View {
    let model: VaultSheetModel
    let requests: [VaultApprovalRequest]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Solicitudes de los agentes").font(.subheadline.weight(.semibold))
            ForEach(requests) { (request: VaultApprovalRequest) in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(localized: "Quiere usar el secreto «\(request.name)» (\(request.action))")).font(.callout)
                        Text(request.directory).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                    Spacer()
                    Button(VaultGrantChoice.once.title) { Task { await model.approve(request, choice: .once) } }
                        .buttonStyle(.borderedProminent)
                        .help(VaultGrantChoice.once.help)
                    Menu("Más tiempo") {
                        ForEach([VaultGrantChoice.hour, .month]) { (choice: VaultGrantChoice) in
                            Button(choice.title) { Task { await model.approve(request, choice: choice) } }
                                .help(choice.help)
                        }
                    }
                    .fixedSize()
                    Button("Rechazar", role: .destructive) { Task { await model.deny(request) } }
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(Color.orange.opacity(0.08))
    }
}

/// Estado del desbloqueo para los agentes y sus botones.
private struct VaultServerLockBar: View {
    let model: VaultSheetModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: model.isServerUnlocked ? "lock.open.fill" : "lock.fill")
                .foregroundStyle(model.isServerUnlocked ? Color.green : Color.secondary)
            statusText
            Spacer()
            Menu(menuTitle) {
                ForEach(VaultSheetModel.unlockChoices, id: \.self) { (hours: Double) in
                    Button(hoursLabel(hours)) { Task { await model.unlockServer(hours: hours) } }
                }
            }
            .fixedSize()
            if model.isServerUnlocked {
                Button("Bloquear") { Task { await model.lockServer() } }
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var statusText: some View {
        if let until = model.serverUnlockedUntil {
            Text(VaultLongUnlock.untilText(until))
                .font(.callout)
        } else {
            Text("Bloqueada: los agentes no pueden usar ningún secreto").font(.callout)
        }
    }

    private var menuTitle: LocalizedStringKey {
        model.isServerUnlocked ? "Ampliar" : "Desbloquear para los agentes"
    }

    private func hoursLabel(_ hours: Double) -> String {
        String(localized: "\(Int(hours)) h")
    }
}

private struct VaultSecretRow: View {
    let secret: VaultSecretSummary
    let projects: [VaultProjectChoice]
    /// Concesión activa (solo en los que piden aprobación).
    let grantText: String?
    let onRevoke: (() -> Void)?
    let onEdit: () -> Void
    let onReveal: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(secret.name).font(.body.monospaced().weight(.medium))
                    if secret.meta.requiresApproval {
                        Label("Pide aprobación", systemImage: "hand.raised").font(.caption).foregroundStyle(.orange)
                    }
                }
                Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let grantText {
                    Label(grantText, systemImage: "checkmark.seal").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Ver", action: onReveal).controlSize(.small)
            Button("Editar…", action: onEdit).controlSize(.small)
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button("Editar…", action: onEdit)
            Button("Ver el valor…", action: onReveal)
            if let onRevoke {
                Button("Retirar la concesión…", action: onRevoke)
            }
            Divider()
            Button("Eliminar…", role: .destructive, action: onDelete)
        }
    }

    private var details: String {
        var parts: [String] = [scopeText]
        if secret.meta.createdBy == "cli" { parts.append(String(localized: "creado por un agente")) }
        if !secret.meta.description.isEmpty { parts.append(secret.meta.description) }
        return parts.joined(separator: " · ")
    }

    private var scopeText: String {
        switch secret.meta.scope {
        case .global:
            return String(localized: "Todos los proyectos")
        case .projects(let paths):
            let names = paths.map { (path: String) -> String in
                projects.first { $0.path == path }?.name ?? (path as NSString).lastPathComponent
            }
            return names.joined(separator: ", ")
        }
    }
}

private struct VaultActivityList: View {
    let entries: [VaultAuditEntry]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if entries.isEmpty {
                    Text("Sin actividad todavía.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(entries.prefix(50).enumerated()), id: \.offset) { (pair: (offset: Int, element: VaultAuditEntry)) in
                    VaultActivityRow(entry: pair.element)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 120)
    }
}

private struct VaultActivityRow: View {
    let entry: VaultAuditEntry

    var body: some View {
        HStack(spacing: 6) {
            Text(Date(timeIntervalSince1970: TimeInterval(entry.timestamp)).formatted(date: .abbreviated, time: .shortened))
                .foregroundStyle(.secondary)
            Text(verbatim: "\(entry.action) \(entry.name)").font(.caption.monospaced())
            Text(entry.result).foregroundStyle(entry.result == "ok" || entry.result == "approved" ? Color.secondary : Color.orange)
            Text((entry.directory as NSString).lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.caption)
    }
}
