//
//  OfficeOverviewView.swift
//  ArgosUI
//
//  «Oficina» (Mac e iPhone/iPad): dónde está el central y la oficina, si sincronizan, qué
//  escucha cada proyecto (Fuentes) y los dispositivos que pueden lanzar.
//

import SwiftUI

struct OfficeOverviewView: View {
    let store: WorkLogStore
    let projects: [WorkTask.ProjectRef]
    /// Nombre del servidor que tiene la oficina (nil si ninguno de este dispositivo).
    let officeServerName: String?
    /// Conexión con el servidor de la oficina (nil si no está conectado).
    let office: () -> (any WorkTransport)?
    let hubCandidates: () -> [WorkHubCandidate]
    @State private var sources: OfficeSourcesTarget?
    @State private var settingUpHub: [WorkHubCandidate]?
    @State private var trustedDevices: [WorkHubCandidate]?

    var body: some View {
        Form {
            statusSection
            #if os(iOS)
            Section {
                NavigationLink {
                    WorkTrustOverview(store: store, projects: projects)
                } label: {
                    Label("Confianza", systemImage: "checkmark.shield")
                }
            } footer: {
                Text("Lo que se hace sin preguntarte, regla por regla.")
            }
            #endif
            sourcesSection
        }
        .formStyle(.grouped)
        .navigationTitle("Oficina")
        .toolbar { toolbar }
        .sheet(item: $sources) { (target: OfficeSourcesTarget) in OfficeSourcesView(target: target) }
        .sheet(isPresented: hubSheetBinding) { WorkHubSetupView(candidates: settingUpHub ?? []) }
        .sheet(isPresented: trustedSheetBinding) { WorkTrustedDevicesView(candidates: trustedDevices ?? []) }
    }

    // MARK: - Estado

    private var statusSection: some View {
        Section {
            LabeledContent("Central") {
                Text(store.hasHub ? String(localized: "Configurado") : String(localized: "Sin configurar"))
                    .foregroundStyle(store.hasHub ? Color.primary : Color.orange)
            }
            LabeledContent("Oficina") {
                Text(officeServerName ?? String(localized: "Ningún servidor la tiene"))
                    .foregroundStyle(officeServerName == nil ? Color.secondary : Color.primary)
            }
            if let lastSync {
                LabeledContent("Última sincronización") {
                    Text(lastSync, format: .relative(presentation: .named))
                }
            }
            WorkSyncNotice(store: store) { settingUpHub = hubCandidates() }
        } header: {
            Text("Estado")
        } footer: {
            Text("La oficina lee tus chats y correos en su servidor y deja propuestas en la Bandeja. Nada se ejecuta sin una firma de un dispositivo tuyo.")
        }
    }

    private var lastSync: Date? {
        store.statuses.values.compactMap(\.lastSync).max()
    }

    // MARK: - Fuentes

    @ViewBuilder
    private var sourcesSection: some View {
        Section {
            if projects.isEmpty {
                Text("Conecta un servidor para ver sus proyectos.").foregroundStyle(.secondary)
            } else {
                ForEach(projects, id: \.id) { (project: WorkTask.ProjectRef) in
                    sourceRow(project)
                }
            }
        } header: {
            Text("Qué escucha cada proyecto")
        } footer: {
            if office() == nil {
                Text("Para cambiar las fuentes, conecta el servidor de la oficina.")
            }
        }
    }

    private func sourceRow(_ project: WorkTask.ProjectRef) -> some View {
        LabeledContent {
            Button("Fuentes…") { openSources(project) }
                .disabled(office() == nil)
        } label: {
            Text(project.name)
            Text(project.node).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func openSources(_ project: WorkTask.ProjectRef) {
        guard let transport = office() else { return }
        sources = OfficeSourcesTarget(project: project, transport: transport)
    }

    // MARK: - Barra y hojas

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .secondaryAction) {
            Button("Configurar central…") { settingUpHub = hubCandidates() }
        }
        ToolbarItem(placement: .secondaryAction) {
            Button("Dispositivos que pueden lanzar…") { trustedDevices = hubCandidates() }
        }
    }

    private var hubSheetBinding: Binding<Bool> {
        Binding<Bool>(get: { settingUpHub != nil }, set: { if !$0 { settingUpHub = nil } })
    }

    private var trustedSheetBinding: Binding<Bool> {
        Binding<Bool>(get: { trustedDevices != nil }, set: { if !$0 { trustedDevices = nil } })
    }
}
