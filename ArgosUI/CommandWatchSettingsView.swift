//
//  CommandWatchSettingsView.swift
//  ArgosUI
//
//  Hoja «Avisos de comandos» (Mac e iPhone/iPad): la integración de shell que guarda el
//  código de salida, mostrada TAL CUAL antes de instalarla; el aviso automático de comandos
//  largos (necesita la integración) y el plazo máximo del vigilante (en el dispositivo).
//

import SwiftUI

struct CommandWatchSettingsView: View {
    @Bindable var model: CommandWatchModel
    @AppStorage(CommandWatchSettings.maxHoursKey) private var maxHours = CommandWatchSettings.defaultMaxHours
    @Environment(\.dismiss) private var dismiss
    @State private var shell: ShellIntegrationBlock.Shell = .zsh
    @State private var confirmingInstall = false
    @State private var minutes = CommandWatchModel.defaultThresholdMinutes

    var body: some View {
        NavigationStack {
            form
                .navigationTitle("Avisos de comandos")
                .toolbar { toolbar }
        }
        .task { await load() }
        .alert("Avisos de comandos", isPresented: hasError) {
            Button("Aceptar", role: .cancel) { model.settingsError = nil }
        } message: {
            Text(model.settingsError ?? "")
        }
    }

    private var form: some View {
        Form {
            hookSection
            thresholdSection
            deadlineSection
        }
        .formStyle(.grouped)
        .disabled(!model.settingsLoaded || model.isBusy)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Listo") { dismiss() }
        }
    }

    private var hasError: Binding<Bool> {
        Binding<Bool>(
            get: { model.settingsError != nil },
            set: { (shown: Bool) in if !shown { model.settingsError = nil } }
        )
    }

    // MARK: - Integración de shell

    private var hookSection: some View {
        Section {
            Picker("Shell", selection: $shell) {
                Text("zsh").tag(ShellIntegrationBlock.Shell.zsh)
                Text("bash").tag(ShellIntegrationBlock.Shell.bash)
            }
            .pickerStyle(.segmented)
            ScrollView(.horizontal) {
                Text(CommandWatchHook.block(for: shell))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.vertical, 4)
            }
            hookButton
        } header: {
            Text("Código de salida")
        } footer: {
            Text(hookFooter)
        }
    }

    private var hookFooter: String {
        if let warning = model.hookWarning { return warning }
        return String(localized: "Sin esto, el aviso dice que el comando terminó pero no si falló. Se añade este bloque, marcado, al final de ~/.zshrc y ~/.bashrc del servidor (con copia en .argos-backup); se activa en las shells que abras después.")
    }

    @ViewBuilder
    private var hookButton: some View {
        if model.isHookInstalled {
            Button("Quitar del servidor", role: .destructive) {
                Task { await model.setHookInstalled(false) }
            }
        } else {
            Button("Instalar en el servidor…") { confirmingInstall = true }
                .confirmationDialog("¿Añadir este bloque a los archivos de arranque del servidor?", isPresented: $confirmingInstall) {
                    Button("Instalar") { Task { await model.setHookInstalled(true) } }
                    Button("Cancelar", role: .cancel) {}
                }
        }
    }

    // MARK: - Comandos largos

    private var thresholdSection: some View {
        Section {
            Toggle("Avisar siempre de comandos largos", isOn: thresholdEnabled)
                .disabled(!model.isHookInstalled)
            if model.thresholdMinutes != nil {
                Stepper(value: $minutes, in: CommandWatchModel.thresholdRange, step: 1) {
                    Text("De más de \(minutes) min")
                }
                .onChange(of: minutes) { (_: Int, value: Int) in
                    Task { await model.setThreshold(value) }
                }
            }
        } footer: {
            Text("Desactivado por defecto. Necesita la integración de shell: avisa de cualquier comando de este servidor que tarde más que eso, sin armarlo antes.")
        }
    }

    private var thresholdEnabled: Binding<Bool> {
        Binding<Bool>(
            get: { model.thresholdMinutes != nil },
            set: { (enabled: Bool) in Task { await model.setThreshold(enabled ? minutes : nil) } }
        )
    }

    // MARK: - Plazo

    private var deadlineSection: some View {
        Section {
            Stepper(value: $maxHours, in: CommandWatchSettings.maxHoursRange, step: 1) {
                Text("Dejar de vigilar a las \(maxHours) h")
            }
        } footer: {
            Text("Si el comando sigue en marcha pasado ese plazo, el vigilante se va y te avisa.")
        }
    }

    private func load() async {
        await model.loadSettings()
        if let current = model.thresholdMinutes { minutes = current }
    }
}
