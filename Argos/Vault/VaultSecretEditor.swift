//
//  VaultSecretEditor.swift
//  Argos
//
//  Alta y edición de un secreto: nombre (con el que lo usan los agentes), valor (oculto;
//  al editar, vacío = no cambiarlo), alcance y si pide aprobación.
//

import SwiftUI

struct VaultSecretEditor: View {
    @State var draft: VaultSecretDraft
    let projects: [VaultProjectChoice]
    let model: VaultSheetModel
    let onClose: () -> Void

    @State private var showsValue = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                identitySection
                scopeSection
                approvalSection
                officeSection
            }
            .formStyle(.grouped)
            Divider()
            buttons
        }
        .frame(width: 500, height: 520)
    }

    // MARK: Secciones

    private var identitySection: some View {
        Section {
            TextField("Nombre", text: $draft.name, prompt: Text(verbatim: "DB_PASSWORD"))
                .font(.body.monospaced())
                .disabled(!draft.isNew)
            valueField
            TextField("Descripción (opcional)", text: $draft.description)
        } footer: {
            Text("Los agentes lo usan como {{secret:\(usageName)}}. El valor se cifra en este Mac antes de enviarse.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var valueField: some View {
        HStack {
            if showsValue {
                TextField(valuePlaceholder, text: $draft.value).font(.body.monospaced())
            } else {
                SecureField(valuePlaceholder, text: $draft.value)
            }
            Toggle("Mostrar", isOn: $showsValue).toggleStyle(.button).controlSize(.small)
            Button("Generar") { draft.value = VaultSheetModel.generateValue() }.controlSize(.small)
        }
    }

    private var usageName: String {
        draft.name.isEmpty ? "NOMBRE" : draft.name
    }

    private var valuePlaceholder: String {
        draft.isNew ? String(localized: "Valor") : String(localized: "Nuevo valor (vacío = no cambiarlo)")
    }

    private var scopeSection: some View {
        Section("Dónde se puede usar") {
            Picker("Alcance", selection: $draft.isGlobal) {
                Text("En todos los proyectos del servidor").tag(true)
                Text("Solo en estos proyectos").tag(false)
            }
            .pickerStyle(.radioGroup)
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
            Text("Aparecerá en «Te necesita» y podrás permitirlo una vez o durante una hora.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var officeSection: some View {
        Section {
            Toggle("Secreto de la oficina", isOn: $draft.isOffice)
        } footer: {
            Text("Una bóveda con todos sus secretos de oficina puede quedar desbloqueada 30 días desde el iPhone, para que los puestos trabajen sin ti.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var buttons: some View {
        HStack {
            if let problem = draft.problem {
                Text(problem).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button("Cancelar", action: onClose).keyboardShortcut(.cancelAction)
            Button("Guardar", action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(draft.problem != nil || model.isBusy)
        }
        .padding(12)
    }

    // MARK: Datos

    /// Los proyectos del servidor y, además, las carpetas que ya tenía el secreto.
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
            if await model.save(current) { onClose() }
        }
    }
}
