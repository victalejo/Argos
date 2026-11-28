//
//  SecretsScreen.swift
//  ArgosUI
//
//  Pantalla «Secretos» (Mac e iPhone/iPad): pendientes de aprobar, la bóveda, el inventario
//  por servidor y proyecto, las aprobaciones recordadas, los avisos de fuga y la actividad.
//  Nunca muestra un valor; copiar exige Face ID y lo hace la plataforma (`copy`).
//

import SwiftUI

struct SecretsScreen: View {
    let broker: SecretBroker
    /// Copia al portapapeles (la plataforma decide caducidad y «solo este dispositivo»).
    let copy: (String) -> Void
    /// Proyectos de cada servidor conectado (para buscar fugas).
    let projects: (UUID) -> [Project]

    @State private var tab: Tab = .pending
    @State private var selected: PendingSecret?

    enum Tab: String, CaseIterable, Identifiable {
        case pending, vault, inventory, remembered, leaks, activity
        var id: String { rawValue }
        var label: String {
            switch self {
            case .pending: return String(localized: "Pendientes")
            case .vault: return String(localized: "Bóveda")
            case .inventory: return String(localized: "Inventario")
            case .remembered: return String(localized: "Recordadas")
            case .leaks: return String(localized: "Avisos")
            case .activity: return String(localized: "Actividad")
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker(String(localized: "Sección"), selection: $tab) {
                ForEach(Tab.allCases) { tab in Text(tab.label).tag(tab) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding()
            content
        }
        .sheet(item: $selected) { item in approvalSheet(item) }
        .onAppear { broker.reloadVault() }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .pending: SecretPendingList(broker: broker) { selected = $0 }
        case .vault: SecretVaultList(broker: broker, copy: copy)
        case .inventory: SecretInventoryList(broker: broker, projects: projects)
        case .remembered: SecretApprovalsList(broker: broker)
        case .leaks: SecretLeaksList(broker: broker)
        case .activity: SecretActivityList(broker: broker)
        }
    }

    private func approvalSheet(_ item: PendingSecret) -> some View {
        NavigationStack {
            SecretApprovalView(broker: broker, item: item) { selected = nil }
                .navigationTitle(String(localized: "Aprobar secreto"))
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cerrar")) { selected = nil }
                    }
                }
        }
        .frame(minWidth: 460, minHeight: 520)
    }
}

// MARK: - Pendientes

struct SecretPendingList: View {
    let broker: SecretBroker
    let open: (PendingSecret) -> Void

    var body: some View {
        List {
            if broker.pending.isEmpty {
                Text("Nada pendiente. Cuando Claude pida un secreto («argos-secret request»), aparecerá aquí y en «Te necesita».")
                    .foregroundStyle(.secondary)
            }
            ForEach(broker.pending) { item in
                Button { open(item) } label: { row(item) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func row(_ item: PendingSecret) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title).font(.headline)
            Text("\(item.serverName) · \(item.projectRoot)").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Inventario

struct SecretInventoryList: View {
    let broker: SecretBroker
    let projects: (UUID) -> [Project]

    var body: some View {
        List {
            if broker.placements.values.allSatisfy(\.isEmpty) {
                Text("Aún no se ha escrito ningún secreto en un servidor conectado.").foregroundStyle(.secondary)
            }
            ForEach(serverIDs, id: \.self) { serverID in
                Section(broker.contexts[serverID]?.serverName ?? String(localized: "Servidor")) {
                    ForEach(broker.placements[serverID] ?? []) { placement in
                        row(placement, serverID: serverID)
                    }
                    scanButtons(serverID)
                }
            }
        }
    }

    private var serverIDs: [UUID] {
        broker.placements.keys.sorted { (broker.contexts[$0]?.serverName ?? "") < (broker.contexts[$1]?.serverName ?? "") }
    }

    private func projectName(_ serverID: UUID, _ root: String) -> String {
        projects(serverID).first { $0.path == root }?.name ?? root
    }

    private func row(_ placement: SecretPlacement, serverID: UUID) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(placement.name).font(.body.monospaced())
                Text("\(projectName(serverID, placement.project)) · \(placement.destination.canonical)")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Desde \(Date(timeIntervalSince1970: TimeInterval(placement.since)).formatted(date: .abbreviated, time: .shortened)) · bóveda: \(placement.origin)")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if placement.present == false {
                Label(String(localized: "Falta"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if broker.isUnregistered(placement, serverID: serverID) {
                Label(String(localized: "No lo escribió este dispositivo"), systemImage: "questionmark.diamond")
                    .foregroundStyle(.secondary)
                    .help(String(localized: "Rotar y revocar solo actúan sobre lo que escribió este dispositivo."))
            }
            Button(String(localized: "Quitar"), role: .destructive) {
                Task { await broker.removePlacement(placement, serverID: serverID) }
            }
        }
    }

    @ViewBuilder
    private func scanButtons(_ serverID: UUID) -> some View {
        let roots = Set((broker.placements[serverID] ?? []).map(\.project))
        ForEach(projects(serverID).filter { roots.contains($0.path) }) { project in
            Button(String(localized: "Buscar fugas en \(project.name)")) {
                Task { await broker.scanLeaks(serverID: serverID, project: project) }
            }
        }
    }
}

// MARK: - Recordadas

struct SecretApprovalsList: View {
    let broker: SecretBroker

    var body: some View {
        List {
            if broker.approvals.approvals.isEmpty {
                Text("No hay aprobaciones recordadas en este dispositivo.").foregroundStyle(.secondary)
            }
            ForEach(broker.approvals.approvals) { approval in row(approval) }
        }
    }

    private func row(_ approval: SecretApproval) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(approval.name) → \(approval.destination)").font(.body.monospaced())
                Text("\(broker.contexts[approval.serverID]?.serverName ?? String(localized: "Servidor")) · \(approval.projectRoot)")
                    .font(.caption).foregroundStyle(.secondary)
                if approval.destination == SecretDestination.exec.canonical {
                    Text("Solo preselecciona el valor: ejecutar siempre pide Face ID.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(String(localized: "Revocar"), role: .destructive) { broker.revokeApproval(approval) }
        }
    }
}

// MARK: - Avisos y actividad

struct SecretLeaksList: View {
    let broker: SecretBroker

    var body: some View {
        List {
            if broker.leaks.isEmpty {
                Text("Sin avisos. Argos avisa si un archivo con secretos no está en .gitignore, si git lo sigue o si un valor aparece en git o en el terminal.")
                    .foregroundStyle(.secondary)
            }
            ForEach(broker.leaks) { leak in row(leak) }
        }
    }

    private func row(_ leak: SecretLeak) -> some View {
        HStack {
            Label(leak.message, systemImage: "exclamationmark.shield").foregroundStyle(.orange)
            Spacer()
            if leak.kind == .notIgnored {
                Button(String(localized: "Añadir a .gitignore")) { Task { await broker.addToGitignore(leak) } }
            }
            Button(String(localized: "Descartar")) { broker.dismissLeak(leak) }
        }
    }
}

struct SecretActivityList: View {
    let broker: SecretBroker

    var body: some View {
        List(broker.activity) { entry in
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text).foregroundStyle(entry.failed ? Color.red : Color.primary)
                Text("\(entry.serverName) · \(entry.date.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
