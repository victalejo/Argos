//
//  OfficeSourcesView.swift
//  ArgosUI
//
//  «Fuentes de la oficina» de un proyecto (Mac e iPhone/iPad): qué es el proyecto, para que
//  la Recepción solo proponga lo suyo, qué chats de WhatsApp escucha y qué correos de Gmail y
//  reuniones de Google Meet son suyos. Los chats se eligen de la sesión de WhatsApp del central por su nombre; nunca se
//  muestran mensajes aquí.
//

import SwiftUI

struct OfficeSourcesView: View {
    @State private var model: OfficeSourcesModel
    @Environment(\.dismiss) private var dismiss

    init(target: OfficeSourcesTarget) {
        _model = State(initialValue: OfficeSourcesModel(project: target.project, transport: target.transport))
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Fuentes de la oficina")
                .toolbar { toolbar }
        }
        .task { await model.load() }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 540)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("No se pudieron leer las fuentes", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Reintentar") { Task { await model.load() } }
            }
        case .ready:
            form
        }
    }

    private var form: some View {
        Form {
            OfficeAboutSection(model: model)
            OfficeChatsSection(model: model)
            OfficeMailSection(model: model)
            OfficeMeetSection(model: model)
            if let error = model.saveError {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancelar") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            if model.saving {
                ProgressView()
            } else {
                Button("Guardar") {
                    Task { if await model.save() { dismiss() } }
                }
                .disabled(!canSave)
            }
        }
    }

    private var canSave: Bool {
        model.phase == .ready && model.hasChanges && !model.aboutIsTooLong
    }
}

/// Qué es el proyecto, en palabras para la Recepción.
private struct OfficeAboutSection: View {
    @Bindable var model: OfficeSourcesModel

    var body: some View {
        Section {
            TextField("Qué es, para quién y en qué fase está", text: $model.about, axis: .vertical)
                .lineLimit(4...10)
        } header: {
            Text("Qué es «\(model.project.name)»")
        } footer: {
            footer
        }
    }

    @ViewBuilder
    private var footer: some View {
        if model.aboutIsTooLong {
            Text("Demasiado largo: como mucho \(OfficeSources.aboutLimit) caracteres.").foregroundStyle(.red)
        } else {
            Text("En sus chats también se habla de otras cosas: la oficina solo propone lo que encaje con esta descripción.")
        }
    }
}

/// Chats elegidos y el enlace para elegir más.
private struct OfficeChatsSection: View {
    @Bindable var model: OfficeSourcesModel

    var body: some View {
        Section {
            ForEach(model.selected) { chat in
                OfficeChatRow(chat: chat) {
                    Button {
                        model.remove(chat)
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Quitar")
                }
            }
            NavigationLink {
                OfficeChatPicker(model: model)
            } label: {
                Label("Elegir chats…", systemImage: "plus.bubble")
            }
        } header: {
            Text("Chats de WhatsApp")
        } footer: {
            Text("La oficina los lee cada 20 minutos y deja en la Bandeja lo que parezca trabajo de este proyecto. Cada chat escucha para un solo proyecto.")
        }
    }
}

/// Correos de Gmail del proyecto: remitentes o dominios y etiquetas.
private struct OfficeMailSection: View {
    @Bindable var model: OfficeSourcesModel

    var body: some View {
        Section {
            TextField("persona@cliente.com, @cliente.com", text: $model.sendersText, axis: .vertical)
                .lineLimit(1...4)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                #endif
            TextField("Etiquetas de Gmail (opcional)", text: $model.labelsText, axis: .vertical)
                .lineLimit(1...3)
                .autocorrectionDisabled()
        } header: {
            Text("Correo")
        } footer: {
            footer
        }
    }

    @ViewBuilder
    private var footer: some View {
        if model.invalidMail.isEmpty {
            Text("La oficina lee tus buzones de Gmail cada 20 minutos y toma los correos de o para estos remitentes, o con estas etiquetas. Separa con comas.")
        } else {
            Text("No se guardará: \(model.invalidMail.joined(separator: ", "))").foregroundStyle(.orange)
        }
    }
}

/// Reuniones de Google Meet del proyecto: asistentes (o sus dominios) y palabras del título.
private struct OfficeMeetSection: View {
    @Bindable var model: OfficeSourcesModel

    var body: some View {
        Section {
            TextField("Palabras del título: Seguimiento, Profile360", text: $model.titlesText, axis: .vertical)
                .lineLimit(1...3)
                .autocorrectionDisabled()
            TextField("Asistentes: persona@cliente.com, @cliente.com", text: $model.attendeesText, axis: .vertical)
                .lineLimit(1...4)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                #endif
            Toggle("El bot entra a estas reuniones", isOn: $model.meetBot)
                .disabled(model.meet.isEmpty)
        } header: {
            Text("Reuniones de Google Meet")
        } footer: {
            footer
        }
    }

    @ViewBuilder
    private var footer: some View {
        if !model.invalidMeet.isEmpty {
            Text("No se guardará: \(model.invalidMeet.joined(separator: ", "))").foregroundStyle(.orange)
        } else if model.meet.bot {
            Text("El bot de la oficina entra a estas reuniones cuando empiezan, las transcribe y, al terminar, la oficina propone lo que te toca. Si no lo dejan entrar, lee las notas de Gemini. No uses tu propio dominio: casaría con todas.")
        } else {
            Text("Cuando termina una reunión con estas palabras en el título o con estos asistentes, la oficina lee sus notas de Gemini y propone lo que te toca. Solo las reuniones con notas de Gemini. No uses tu propio dominio: casaría con todas.")
        }
    }
}

/// Chats recientes de la sesión de WhatsApp, con búsqueda.
private struct OfficeChatPicker: View {
    @Bindable var model: OfficeSourcesModel
    @State private var query = ""

    var body: some View {
        content
            .navigationTitle("Elegir chats")
            .searchable(text: $query, prompt: Text("Buscar chats"))
            .task { await model.loadChats() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.chatsPhase {
        case .idle, .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("No se pudieron leer los chats", systemImage: "bubble.left.and.exclamationmark.bubble.right")
            } description: {
                Text(message)
            } actions: {
                Button("Reintentar") { Task { await model.loadChats() } }
            }
        case .ready(let chats):
            list(filtered(chats))
        }
    }

    private func list(_ chats: [WhatsAppChat]) -> some View {
        List(chats) { (chat: WhatsAppChat) in
            Button {
                model.toggle(chat)
            } label: {
                OfficeChatRow(chat: chat, note: model.otherProject(of: chat)) {
                    if model.isSelected(chat) {
                        Image(systemName: "checkmark").foregroundStyle(.tint)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func filtered(_ chats: [WhatsAppChat]) -> [WhatsAppChat] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return chats }
        return chats.filter { $0.name.localizedStandardContains(text) }
    }
}

/// Un chat: icono de grupo o contacto, nombre y, si lo hay, el proyecto que lo escucha.
private struct OfficeChatRow<Accessory: View>: View {
    let chat: WhatsAppChat
    var note: String?
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: chat.isGroup ? "person.3" : "person")
                .foregroundStyle(.secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.name).lineLimit(1)
                if let note {
                    Text("Ahora escucha para «\(note)»")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            accessory()
        }
        .contentShape(Rectangle())
    }
}
