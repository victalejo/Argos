//
//  VaultSheet.swift
//  Argos
//
//  Hoja «Bóveda de secretos» de un servidor: crearla, abrirla en este Mac (frase maestra o
//  Touch ID), desbloquearla para los agentes y gestionar sus secretos. Los valores nunca se
//  muestran salvo que el usuario lo pida (con Touch ID).
//

import AppKit
import SwiftUI

struct VaultSheet: View {
    @State private var model: VaultSheetModel
    let serverName: String
    let projects: [VaultProjectChoice]
    let onClose: () -> Void

    init(model: VaultSheetModel, serverName: String, projects: [VaultProjectChoice], onClose: @escaping () -> Void) {
        _model = State(initialValue: model)
        self.serverName = serverName
        self.projects = projects
        self.onClose = onClose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let message = model.errorMessage {
                VaultErrorBanner(message: message) { model.errorMessage = nil }
            }
        }
        .frame(width: 640, height: 560)
        .task { await model.load() }
        .onDisappear { model.close() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "key.fill").font(.title2).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Bóveda de secretos").font(.headline)
                Text(serverName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.isBusy { ProgressView().controlSize(.small) }
            Button("Cerrar", action: onClose).keyboardShortcut(.cancelAction)
        }
        .padding(16)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable(let message), .failed(let message):
            VaultMessageView(message: message) { Task { await model.load() } }
        case .needsCreation:
            VaultCreateForm(model: model)
        case .needsKey(let hasDeviceKey):
            VaultOpenForm(model: model, hasDeviceKey: hasDeviceKey)
        case .ready:
            VaultReadyView(model: model, projects: projects)
        }
    }
}

private struct VaultErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Descartar", action: onDismiss).controlSize(.small)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
    }
}

private struct VaultMessageView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Reintentar", action: onRetry)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Crear y abrir

private struct VaultCreateForm: View {
    let model: VaultSheetModel
    @State private var passphrase = ""
    @State private var confirmation = ""

    var body: some View {
        Form {
            Section {
                Text("Guarda aquí contraseñas y tokens. Claude y los demás agentes los usan por nombre — {{secret:NOMBRE}} en sus comandos o argos-secret — sin ver nunca su valor.")
                    .fixedSize(horizontal: false, vertical: true)
                Text("La frase maestra cifra la bóveda y no sale de tus dispositivos: guárdala bien, sin ella no se recuperan los secretos. Este Mac la recordará en el llavero.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                SecureField("Frase maestra (12 caracteres o más)", text: $passphrase)
                SecureField("Repítela", text: $confirmation)
            }
            Section {
                Button("Crear bóveda") { Task { await model.create(passphrase: passphrase, confirmation: confirmation) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(passphrase.count < VaultClient.minimumPassphraseLength || model.isBusy)
            }
        }
        .formStyle(.grouped)
    }
}

private struct VaultOpenForm: View {
    let model: VaultSheetModel
    let hasDeviceKey: Bool
    @State private var passphrase = ""
    @State private var remember = true

    var body: some View {
        Form {
            if hasDeviceKey {
                Section {
                    Button("Abrir con Touch ID o la contraseña del Mac") { Task { await model.openWithDeviceKey() } }
                        .buttonStyle(.borderedProminent)
                }
            }
            Section("Frase maestra") {
                SecureField("Frase maestra", text: $passphrase)
                    .onSubmit { open() }
                Toggle("Recordar en este Mac", isOn: $remember)
                Button("Abrir", action: open)
                    .disabled(passphrase.isEmpty || model.isBusy)
            }
        }
        .formStyle(.grouped)
    }

    private func open() {
        let text = passphrase
        let keep = remember
        Task { await model.open(passphrase: text, remember: keep) }
    }
}
