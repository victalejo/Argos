//
//  PushSettingsSection.swift
//  ArgosiOS
//
//  «Avisos push (opcional)» dentro de Ajustes → Avisos. Desactivado por defecto: Argos solo
//  habla con tus servidores salvo que actives esto y le des un relay tuyo.
//

import SwiftUI

struct PushSettingsSection: View {
    @State private var relayURL = PushRegistrar.shared.relayURLText
    @State private var registrationToken = ""
    @State private var includesName = PushRegistrar.shared.includesProjectName
    @State private var enabled = PushRegistrar.shared.isEnabled
    @State private var enabledServers = PushRegistrar.shared.enabledServerIDs
    @State private var isBusy = false
    @State private var errorMessage: String?
    private let servers = ServerStore().servers

    var body: some View {
        Section {
            if enabled { enabledContent } else { setupContent }
            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Avisos push (opcional)")
        } footer: {
            Text("Con un relay propio (un Worker de Cloudflare que despliegas tú; ver relay/README.md), el aviso llega al instante aunque Argos esté cerrado. Por el relay y por Apple solo pasa «proyecto X te necesita» o «terminó» (el nombre del proyecto es opcional): nunca el contenido de Claude. Es la única excepción a que Argos solo hable con tus servidores.")
        }
    }

    @ViewBuilder
    private var setupContent: some View {
        TextField("Dirección del relay (https://…)", text: $relayURL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
        SecureField("Token de registro del relay", text: $registrationToken)
        Toggle("Incluir el nombre del proyecto", isOn: $includesName)
        Button { activate() } label: {
            if isBusy { ProgressView() } else { Text("Activar avisos push") }
        }
        .disabled(isBusy || relayURL.isEmpty || registrationToken.isEmpty)
    }

    @ViewBuilder
    private var enabledContent: some View {
        Label("Este dispositivo está registrado en el relay", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        ForEach(servers) { server in
            Toggle(server.name, isOn: binding(for: server)).disabled(isBusy)
        }
        if servers.isEmpty {
            Text("Añade un servidor para elegir dónde se avisa.").font(.footnote).foregroundStyle(.secondary)
        }
        Button("Desactivar y borrar el registro", role: .destructive) { deactivate() }.disabled(isBusy)
    }

    private func binding(for server: Server) -> Binding<Bool> {
        Binding(
            get: { enabledServers.contains(server.id) },
            set: { value in toggle(server, value) }
        )
    }

    private func activate() {
        isBusy = true
        errorMessage = nil
        Task {
            do {
                try await PushRegistrar.shared.enable(
                    relayURL: relayURL, registrationToken: registrationToken, includesProjectName: includesName
                )
                registrationToken = ""
                enabled = true
                enabledServers = []
            } catch {
                errorMessage = error.userMessage
            }
            isBusy = false
        }
    }

    private func toggle(_ server: Server, _ value: Bool) {
        isBusy = true
        errorMessage = nil
        Task {
            do {
                try await PushRegistrar.shared.setServer(server, enabled: value)
            } catch {
                errorMessage = error.userMessage
            }
            enabledServers = PushRegistrar.shared.enabledServerIDs
            isBusy = false
        }
    }

    private func deactivate() {
        isBusy = true
        Task {
            await PushRegistrar.shared.disable()
            enabled = false
            enabledServers = []
            isBusy = false
        }
    }
}
