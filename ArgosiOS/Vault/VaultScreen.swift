//
//  VaultScreen.swift
//  ArgosiOS
//
//  «Bóveda de secretos» de un servidor en el iPhone/iPad: crearla, abrirla (frase maestra o
//  Face ID), desbloquearla para los agentes, responder a sus solicitudes de aprobación y
//  gestionar los secretos. Mismo modelo que el Mac (`VaultSheetModel`).
//

import SwiftUI
import UIKit

struct VaultScreen: View {
    @State private var model: VaultSheetModel
    let serverName: String
    let projects: [VaultProjectChoice]
    /// Abierta desde un proyecto: solo lo que toca a esa carpeta.
    let filter: VaultProjectFilter?
    @Environment(\.dismiss) private var dismiss

    init(model: VaultSheetModel, serverName: String, projects: [VaultProjectChoice], filter: VaultProjectFilter? = nil) {
        _model = State(initialValue: model)
        self.serverName = serverName
        self.projects = projects
        self.filter = filter
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(filter == nil ? String(localized: "Bóveda de secretos") : String(localized: "Secretos"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .task { await model.load() }
        .onDisappear { model.close() }
        .alert("Bóveda de secretos", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
        case .unavailable(let message), .failed(let message):
            VaultMobileMessage(message: message) { Task { await model.load() } }
        case .needsCreation:
            VaultMobileCreateForm(model: model, serverName: serverName)
        case .needsKey(let hasDeviceKey):
            VaultMobileOpenForm(model: model, hasDeviceKey: hasDeviceKey)
        case .ready:
            VaultMobileReadyList(model: model, projects: projects, filter: filter)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cerrar") { dismiss() }
        }
        ToolbarItem(placement: .primaryAction) {
            if model.isBusy { ProgressView() }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding<Bool>(get: { model.errorMessage != nil }, set: { (shown: Bool) in if !shown { model.errorMessage = nil } })
    }
}

private struct VaultMobileMessage: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Reintentar", action: onRetry)
        }
        .padding(30)
    }
}

// MARK: - Crear y abrir

private struct VaultMobileCreateForm: View {
    let model: VaultSheetModel
    let serverName: String
    @State private var passphrase = ""
    @State private var confirmation = ""

    var body: some View {
        Form {
            Section {
                Text("Guarda aquí contraseñas y tokens. Claude y los demás agentes los usan por nombre — {{secret:NOMBRE}} en sus comandos o argos-secret — sin ver nunca su valor.")
                Text("La frase maestra cifra la bóveda y no sale de tus dispositivos: guárdala bien, sin ella no se recuperan los secretos. Este dispositivo la recordará con Face ID.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                SecureField("Frase maestra (12 caracteres o más)", text: $passphrase)
                SecureField("Repítela", text: $confirmation)
            }
            Section {
                Button("Crear bóveda") { Task { await model.create(passphrase: passphrase, confirmation: confirmation) } }
                    .disabled(passphrase.count < VaultClient.minimumPassphraseLength || model.isBusy)
            }
        }
    }
}

private struct VaultMobileOpenForm: View {
    let model: VaultSheetModel
    let hasDeviceKey: Bool
    @State private var passphrase = ""
    @State private var remember = true

    var body: some View {
        Form {
            if hasDeviceKey {
                Section {
                    Button("Abrir con Face ID o el código", systemImage: "faceid") { Task { await model.openWithDeviceKey() } }
                }
            }
            Section("Frase maestra") {
                SecureField("Frase maestra", text: $passphrase)
                    .onSubmit { open() }
                Toggle("Recordar en este dispositivo", isOn: $remember)
                Button("Abrir", action: open)
                    .disabled(passphrase.isEmpty || model.isBusy)
            }
        }
    }

    private func open() {
        let text = passphrase
        let keep = remember
        Task { await model.open(passphrase: text, remember: keep) }
    }
}
