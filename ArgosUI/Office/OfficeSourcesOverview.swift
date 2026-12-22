//
//  OfficeSourcesOverview.swift
//  ArgosUI
//
//  «Fuentes» (Mac e iPhone/iPad, Argos 3.0 fase 6d): qué escucha la oficina y a qué proyecto
//  va cada cosa. WhatsApp: los chats que se escuchan, con su proyecto en un menú (y la búsqueda
//  para añadir uno de la sesión). Gmail: las reglas de remitentes y etiquetas de cada proyecto.
//  Reuniones de Meet: las palabras del título y los asistentes de cada proyecto (fase 7).
//  Cada cambio se guarda en seguida; la lógica está en `OfficeSourcesOverviewModel`.
//

import SwiftUI

struct OfficeSourcesOverview: View {
    let officeServerName: String?
    @State private var model: OfficeSourcesOverviewModel?
    @State private var search = ""
    @State private var addingRule = false
    @State private var addingMeetRule = false

    init(projects: [WorkTask.ProjectRef], officeServerName: String?, office: (any WorkTransport)?) {
        self.officeServerName = officeServerName
        _model = State(initialValue: office.map { OfficeSourcesOverviewModel(projects: projects, transport: $0) })
    }

    var body: some View {
        content
            .navigationTitle("Fuentes")
            .toolbar { toolbar }
    }

    @ViewBuilder
    private var content: some View {
        if let model {
            switch model.phase {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task { await model.load() }
            case .failed(let message):
                ContentUnavailableView {
                    Label("No se pudieron leer las fuentes", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Reintentar") { Task { await model.load() } }
                }
            case .ready:
                form(model)
            }
        } else {
            ContentUnavailableView {
                Label("Sin oficina", systemImage: "antenna.radiowaves.left.and.right")
            } description: {
                Text("Las fuentes viven en el servidor de la oficina. Configura el central o conecta su servidor para verlas.")
            } actions: {
                OfficeConnectServersButton()
            }
        }
    }

    private func form(_ model: OfficeSourcesOverviewModel) -> some View {
        Form {
            Section {
                Text(subtitle).foregroundStyle(.secondary)
            }
            if let error = model.saveError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            OfficeWhatsAppSourcesSection(model: model, search: $search)
            OfficeMailSourcesSection(model: model) { addingRule = true }
            OfficeMeetSourcesSection(model: model) { addingMeetRule = true }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $addingRule) {
            OfficeMailRuleSheet(projects: model.projects) { (project: UUID, kind: OfficeSourcesOverviewModel.MailRule.Kind, text: String) in
                await model.addMailRule(project: project, kind: kind, text: text)
            }
        }
        .sheet(isPresented: $addingMeetRule) {
            OfficeMeetRuleSheet(projects: model.projects) { (project: UUID, kind: OfficeSourcesOverviewModel.MeetRule.Kind, text: String) in
                await model.addMeetRule(project: project, kind: kind, text: text)
            }
        }
    }

    private var subtitle: String {
        if let officeServerName {
            return String(localized: "Qué escucha la oficina en «\(officeServerName)» y a qué proyecto va cada cosa.")
        }
        return String(localized: "Qué escucha la oficina y a qué proyecto va cada cosa.")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if model?.saving == true {
                ProgressView().controlSize(.small)
            } else {
                Button("Actualizar", systemImage: "arrow.clockwise") { Task { await model?.load() } }
                    .disabled(model == nil)
            }
        }
    }
}

/// WhatsApp: chat → proyecto, con búsqueda entre los chats de la sesión.
private struct OfficeWhatsAppSourcesSection: View {
    let model: OfficeSourcesOverviewModel
    @Binding var search: String

    var body: some View {
        Section {
            searchField
            let rows = model.chatRows(matching: search)
            if rows.isEmpty {
                Text(emptyText).foregroundStyle(.secondary)
            }
            ForEach(rows) { (row: OfficeSourcesOverviewModel.ChatRow) in
                OfficeChatSourceRow(row: row, model: model)
            }
            sessionChatsStatus
        } header: {
            Text("WhatsApp")
        } footer: {
            Text("La Recepción lee solo los chats que tienen proyecto, cada 20 minutos, y propone tareas: nada se hace sin que lo aceptes o sin una regla de Confianza.")
        }
        .task(id: search.isEmpty) {
            if !search.isEmpty { await model.loadSessionChats() }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Buscar chat", text: $search)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Borrar la búsqueda")
            }
        }
    }

    private var emptyText: String {
        if search.isEmpty {
            return String(localized: "Aún no se escucha ningún chat. Busca uno para darle proyecto.")
        }
        return String(localized: "Ningún chat se llama así.")
    }

    @ViewBuilder
    private var sessionChatsStatus: some View {
        if !search.isEmpty {
            switch model.sessionChats {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Buscando en la sesión de WhatsApp…").foregroundStyle(.secondary)
                }
            case .failed(let message):
                Text(String(localized: "No se pudieron leer los chats de WhatsApp: \(message)")).font(.caption).foregroundStyle(.red)
            case .idle, .ready:
                EmptyView()
            }
        }
    }
}

/// Un chat y el menú de sus proyectos (uno o varios; «No se escucha» los quita todos).
private struct OfficeChatSourceRow: View {
    let row: OfficeSourcesOverviewModel.ChatRow
    let model: OfficeSourcesOverviewModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: row.isGroup ? "person.3" : "person")
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                Text(row.isGroup ? String(localized: "grupo") : String(localized: "contacto"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Menu {
                projectToggles
            } label: {
                Text(label).lineLimit(1)
            }
            .fixedSize()
            .disabled(model.saving)
        }
    }

    @ViewBuilder
    private var projectToggles: some View {
        ForEach(model.projects, id: \.id) { (project: WorkTask.ProjectRef) in
            Toggle(project.name, isOn: listening(project.id))
        }
        // Proyectos que ya no están en la app pero siguen en las fuentes: solo se pueden quitar.
        ForEach(missingProjects, id: \.self) { (id: UUID) in
            Toggle(model.projectName(id) ?? id.uuidString, isOn: listening(id))
        }
        if !row.projects.isEmpty {
            Divider()
            Button("No se escucha", role: .destructive) { Task { await model.stopListening(row) } }
        }
    }

    private var label: String {
        guard !row.projects.isEmpty else { return String(localized: "No se escucha") }
        return row.projects.map { model.projectName($0) ?? $0.uuidString }.joined(separator: ", ")
    }

    private func listening(_ id: UUID) -> Binding<Bool> {
        Binding<Bool>(get: { row.projects.contains(id) }, set: { (on: Bool) in
            Task { await model.set(row, project: id, listening: on) }
        })
    }

    private var missingProjects: [UUID] {
        row.projects.filter { id in !model.projects.contains { $0.id == id } }
    }
}

/// Gmail: a qué proyecto va cada remitente o etiqueta.
private struct OfficeMailSourcesSection: View {
    let model: OfficeSourcesOverviewModel
    let onAdd: () -> Void

    var body: some View {
        Section {
            let rules = model.mailRules
            if rules.isEmpty {
                Text("Ningún proyecto tiene correo todavía.").foregroundStyle(.secondary)
            }
            ForEach(rules) { (rule: OfficeSourcesOverviewModel.MailRule) in
                HStack(spacing: 10) {
                    Image(systemName: rule.kind == .sender ? "envelope" : "tag")
                        .foregroundStyle(.secondary)
                        .frame(width: 22)
                    Text(ruleText(rule))
                    Spacer(minLength: 8)
                    Text(model.projectName(rule.project) ?? "").foregroundStyle(.secondary)
                    Button {
                        Task { await model.removeMailRule(rule) }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.saving)
                    .accessibilityLabel("Quitar la regla")
                }
            }
            Button("Añadir regla…", systemImage: "plus", action: onAdd)
                .disabled(model.projects.isEmpty || model.saving)
        } header: {
            Text("Gmail · a qué proyecto va")
        } footer: {
            Text("Solo se leen los correos de o para estos remitentes, o con estas etiquetas. Las respuestas salen por Comunicación, en el mismo hilo.")
        }
    }

    private func ruleText(_ rule: OfficeSourcesOverviewModel.MailRule) -> String {
        switch rule.kind {
        case .sender: return String(localized: "De \(rule.value)")
        case .label: return String(localized: "Etiqueta «\(rule.value)»")
        }
    }
}

/// Añadir una regla de Gmail: proyecto, tipo y valor.
private struct OfficeMailRuleSheet: View {
    let projects: [WorkTask.ProjectRef]
    let onAdd: (UUID, OfficeSourcesOverviewModel.MailRule.Kind, String) async -> [String]
    @Environment(\.dismiss) private var dismiss
    @State private var project: UUID?
    @State private var kind = OfficeSourcesOverviewModel.MailRule.Kind.sender
    @State private var text = ""
    @State private var invalid: [String] = []
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("Proyecto", selection: $project) {
                    Text("Elige uno").tag(UUID?.none)
                    ForEach(projects, id: \.id) { (project: WorkTask.ProjectRef) in
                        Text(project.name).tag(UUID?.some(project.id))
                    }
                }
                Picker("Tipo", selection: $kind) {
                    Text("Remitente").tag(OfficeSourcesOverviewModel.MailRule.Kind.sender)
                    Text("Etiqueta").tag(OfficeSourcesOverviewModel.MailRule.Kind.label)
                }
                .pickerStyle(.segmented)
                Section {
                    TextField(placeholder, text: $text)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                } footer: {
                    if !invalid.isEmpty {
                        Text(String(localized: "No vale: \(invalid.joined(separator: ", "))")).foregroundStyle(.red)
                    } else if kind == .sender {
                        Text("Una dirección o un dominio. Varios, separados por comas.")
                    } else {
                        Text("Como se llama en Gmail. Varias, separadas por comas.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Nueva regla de Gmail")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Añadir") { add() }
                        .disabled(project == nil || text.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
    }

    private var placeholder: String {
        kind == .sender ? String(localized: "persona@cliente.com o @cliente.com") : String(localized: "Nombre de la etiqueta")
    }

    private func add() {
        guard let project else { return }
        saving = true
        Task {
            let rejected = await onAdd(project, kind, text)
            saving = false
            if rejected.isEmpty {
                dismiss()
            } else {
                invalid = rejected
            }
        }
    }
}

/// Reuniones de Meet: a qué proyecto va cada palabra del título o asistente.
private struct OfficeMeetSourcesSection: View {
    let model: OfficeSourcesOverviewModel
    let onAdd: () -> Void

    var body: some View {
        Section {
            let rules = model.meetRules
            if rules.isEmpty {
                Text("Ningún proyecto tiene reuniones todavía.").foregroundStyle(.secondary)
            }
            ForEach(rules) { (rule: OfficeSourcesOverviewModel.MeetRule) in
                HStack(spacing: 10) {
                    Image(systemName: rule.kind == .title ? "text.quote" : "person.2")
                        .foregroundStyle(.secondary)
                        .frame(width: 22)
                    Text(ruleText(rule))
                    Spacer(minLength: 8)
                    Text(model.projectName(rule.project) ?? "").foregroundStyle(.secondary)
                    Button {
                        Task { await model.removeMeetRule(rule) }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.saving)
                    .accessibilityLabel("Quitar la regla")
                }
            }
            Button("Añadir regla…", systemImage: "plus", action: onAdd)
                .disabled(model.projects.isEmpty || model.saving)
        } header: {
            Text("Reuniones de Meet · a qué proyecto va")
        } footer: {
            Text("Al terminar una reunión con notas de Gemini, la oficina las lee si su título tiene una de estas palabras o si va alguno de estos asistentes. El título manda sobre los asistentes y, entre dos títulos, la frase más larga.")
        }
    }

    private func ruleText(_ rule: OfficeSourcesOverviewModel.MeetRule) -> String {
        switch rule.kind {
        case .title: return String(localized: "Título con «\(rule.value)»")
        case .attendee: return String(localized: "Con \(rule.value)")
        }
    }
}

/// Añadir una regla de reuniones: proyecto, tipo y valor.
private struct OfficeMeetRuleSheet: View {
    let projects: [WorkTask.ProjectRef]
    let onAdd: (UUID, OfficeSourcesOverviewModel.MeetRule.Kind, String) async -> [String]
    @Environment(\.dismiss) private var dismiss
    @State private var project: UUID?
    @State private var kind = OfficeSourcesOverviewModel.MeetRule.Kind.title
    @State private var text = ""
    @State private var invalid: [String] = []
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("Proyecto", selection: $project) {
                    Text("Elige uno").tag(UUID?.none)
                    ForEach(projects, id: \.id) { (project: WorkTask.ProjectRef) in
                        Text(project.name).tag(UUID?.some(project.id))
                    }
                }
                Picker("Tipo", selection: $kind) {
                    Text("Título").tag(OfficeSourcesOverviewModel.MeetRule.Kind.title)
                    Text("Asistente").tag(OfficeSourcesOverviewModel.MeetRule.Kind.attendee)
                }
                .pickerStyle(.segmented)
                Section {
                    TextField(placeholder, text: $text)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                } footer: {
                    footer
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Nueva regla de reuniones")
            .toolbar { toolbar }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
    }

    @ViewBuilder
    private var footer: some View {
        if !invalid.isEmpty {
            Text(String(localized: "No vale: \(invalid.joined(separator: ", "))")).foregroundStyle(.red)
        } else if kind == .title {
            Text("Una palabra o frase del título, sin distinguir mayúsculas. Varias, separadas por comas.")
        } else {
            Text("Una dirección o un dominio. Varios, separados por comas. No uses tu propio dominio: casaría con todas.")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancelar") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Añadir") { add() }
                .disabled(project == nil || text.trimmingCharacters(in: .whitespaces).isEmpty || saving)
        }
    }

    private var placeholder: String {
        kind == .title ? String(localized: "Seguimiento semanal") : String(localized: "persona@cliente.com o @cliente.com")
    }

    private func add() {
        guard let project else { return }
        saving = true
        Task {
            let rejected = await onAdd(project, kind, text)
            saving = false
            if rejected.isEmpty {
                dismiss()
            } else {
                invalid = rejected
            }
        }
    }
}
