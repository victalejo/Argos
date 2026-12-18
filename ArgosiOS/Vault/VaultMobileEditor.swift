//
//  VaultMobileEditor.swift
//  ArgosiOS
//
//  Alta y edición de un secreto en el iPhone/iPad (mismo borrador que el Mac).
//

import SwiftUI

struct VaultMobileEditor: View {
    @State var draft: VaultSecretDraft
    let projects: [VaultProjectChoice]
    let model: VaultSheetModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsValue = false

    var body: some View {
        NavigationStack {
            Form {
                identitySection
                scopeSection
                approvalSection
                officeSection
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancelar") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Guardar", action: save)
                .disabled(draft.problem != nil || model.isBusy)
        }
    }

    private var identitySection: some View {
        Section {
            TextField("Nombre", text: $draft.name, prompt: Text(verbatim: "DB_PASSWORD"))
                .font(.body.monospaced())
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .disabled(!draft.isNew)
            valueField
            Button("Generar", systemImage: "wand.and.stars") { draft.value = VaultSheetModel.generateValue() }
            TextField("Descripción (opcional)", text: $draft.description)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Los agentes lo usan como {{secret:\(usageName)}}. El valor se cifra en este dispositivo antes de enviarse.")
                if let problem = draft.problem { Text(problem).foregroundStyle(.orange) }
            }
        }
    }

    @ViewBuilder
    private var valueField: some View {
        HStack {
            if showsValue {
                TextField(valuePlaceholder, text: $draft.value)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } else {
                SecureField(valuePlaceholder, text: $draft.value)
            }
            Button(showsValue ? hideTitle : showTitle) { showsValue.toggle() }
                .buttonStyle(.borderless)
        }
    }

    private var scopeSection: some View {
        Section("Dónde se puede usar") {
            Toggle("En todos los proyectos del servidor", isOn: $draft.isGlobal)
            if !draft.isGlobal {
                ForEach(projectOptions) { (project: VaultProjectChoice) in
                    Toggle(isOn: membership(project.path)) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(project.name)
                            Text(project.path).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if projectOptions.isEmpty {
                    Text("Este servidor no tiene proyectos todavía.").foregroundStyle(.secondary)
                }
            }
        }
    }

    private var approvalSection: some View {
        Section {
            Toggle("Pedir mi aprobación cada vez que un agente lo use", isOn: $draft.requiresApproval)
        } footer: {
            Text("Las solicitudes aparecen aquí, en la bóveda, para permitirlas una vez o durante una hora.")
        }
    }

    private var officeSection: some View {
        Section {
            Toggle("Secreto de la oficina", isOn: $draft.isOffice)
        } footer: {
            Text("Una bóveda con todos sus secretos de oficina puede quedar desbloqueada 30 días desde este iPhone, para que los puestos trabajen sin ti.")
        }
    }

    private var title: String {
        draft.isNew ? String(localized: "Nuevo secreto") : draft.name
    }

    private var hideTitle: LocalizedStringKey { "Ocultar" }
    private var showTitle: LocalizedStringKey { "Mostrar" }

    private var usageName: String {
        draft.name.isEmpty ? "NOMBRE" : draft.name
    }

    private var valuePlaceholder: String {
        draft.isNew ? String(localized: "Valor") : String(localized: "Nuevo valor (vacío = no cambiarlo)")
    }

    private var projectOptions: [VaultProjectChoice] {
        let known = Set(projects.map(\.path))
        let extra = (draft.original?.projectPaths ?? []).filter { !known.contains($0) }
            .map { (path: String) in VaultProjectChoice(name: (path as NSString).lastPathComponent, path: path) }
        return projects + extra
    }

    private func membership(_ path: String) -> Binding<Bool> {
        Binding<Bool>(
            get: { draft.projects.contains(path) },
            set: { (isOn: Bool) in
                if isOn { draft.projects.insert(path) } else { draft.projects.remove(path) }
            }
        )
    }

    private func save() {
        let current = draft
        Task {
            if await model.save(current) { dismiss() }
        }
    }
}
