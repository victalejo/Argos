//
//  OfficeNoticesView.swift
//  ArgosUI
//
//  Oficina → Avisos (Mac e iPhone/iPad, Argos 3.0 fase 6e): el número de WhatsApp al que la
//  oficina escribe desde su sesión de WAHA cuando algo te necesita, con su resumen de las 8:00
//  y las 19:00, y una prueba. La lógica está en `WorkNotifyModel`.
//

import SwiftUI

struct OfficeNoticesView: View {
    @State private var model: WorkNotifyModel
    let officeServerName: String?
    @State private var confirmingOff = false

    init(store: WorkLogStore, office: (any WorkTransport)?, officeServerName: String?) {
        _model = State(initialValue: WorkNotifyModel(store: store, office: office))
        self.officeServerName = officeServerName
    }

    var body: some View {
        Form {
            intro
            destination
            test
            whatGoes
        }
        .formStyle(.grouped)
        .navigationTitle("Avisos")
        .confirmationDialog("¿Dejar de enviar avisos por WhatsApp?", isPresented: $confirmingOff) {
            Button("Dejar de enviar", role: .destructive) { model.turnOff() }
        } message: {
            Text("La oficina sigue trabajando; solo deja de escribirte. Lo ves todo en Argos.")
        }
    }

    private var intro: some View {
        Section {
            Text("La oficina te escribe por WhatsApp, desde su número, cuando algo te necesita. Cada aviso trae un enlace que abre la pantalla exacta en Argos.")
                .foregroundStyle(.secondary)
        }
    }

    private var destination: some View {
        Section {
            phoneField
            Toggle("Resumen a las 8:00 y a las 19:00", isOn: $model.summary)
            saveRow
        } header: {
            Text("Tu WhatsApp")
        } footer: {
            destinationFooter
        }
    }

    @ViewBuilder
    private var phoneField: some View {
        #if os(iOS)
        TextField("Número con indicativo, p. ej. +57 300 123 4567", text: $model.phone)
            .keyboardType(.phonePad)
            .textContentType(.telephoneNumber)
        #else
        TextField("Número", text: $model.phone, prompt: Text("Con indicativo, p. ej. +57 300 123 4567"))
            .textContentType(.telephoneNumber)
        #endif
    }

    private var saveRow: some View {
        HStack {
            Button("Guardar") { Task { await model.save() } }
                .disabled(!model.canSave)
            if model.saving { ProgressView().controlSize(.small) }
            Spacer()
            if model.current != nil {
                Button("Dejar de enviar", role: .destructive) { confirmingOff = true }
            }
            if !model.hasOffice { OfficeConnectServersButton(compact: true) }
        }
    }

    @ViewBuilder
    private var destinationFooter: some View {
        if !model.hasOffice {
            Text("Conecta el servidor de la oficina para elegir a dónde van los avisos.")
        } else if let current = model.current {
            Text("Los avisos van a \(current.phone), firmado por este dispositivo o por otro tuyo. Solo puede ser una persona, nunca un grupo.")
        } else if !model.phone.isEmpty, model.chat == nil {
            Text("Escribe el número con el indicativo del país, por ejemplo +57 300 123 4567.")
        } else {
            Text("Sin destino: la oficina no envía avisos. Guardar lo confirma con Face ID, Touch ID o el código de este dispositivo.")
        }
    }

    private var test: some View {
        Section {
            HStack {
                Button("Enviar prueba") { Task { await model.sendTest() } }
                    .disabled(!model.canTest)
                if model.testing { ProgressView().controlSize(.small) }
                Spacer()
                if model.testSent {
                    Label("Enviada: mira tu WhatsApp", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        } footer: {
            Text(officeFooter)
        }
    }

    private var officeFooter: String {
        guard let officeServerName else { return String(localized: "Sale del número de WhatsApp que tiene conectado la oficina.") }
        return String(localized: "Sale del número de WhatsApp que tiene conectado la oficina en \(officeServerName).")
    }

    private var whatGoes: some View {
        Section {
            noticeRow("Respuesta lista", detail: "Comunicación redactó una respuesta y espera que la apruebes.", symbol: "text.bubble")
            noticeRow("Bloqueada", detail: "Una tarea se quedó quieta y necesita algo de ti.", symbol: "hand.raised")
            noticeRow("Secreto", detail: "Un agente pide un secreto de la bóveda que aún no aprobaste.", symbol: "key")
            noticeRow("Oficina", detail: "La bóveda de la oficina se bloqueó, caducó su sesión de claude.ai (Gmail y reuniones) o un puesto falla seguido.",
                      symbol: "building.2")
        } header: {
            Text("Qué te avisa")
        } footer: {
            Text("Se agrupan en un mensaje y cada cosa llega una vez. Nunca llevan secretos ni el texto de los mensajes. Este chat solo avisa: lo que respondas allí no llega a la oficina.")
        }
    }

    private func noticeRow(_ title: LocalizedStringKey, detail: LocalizedStringKey, symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
        }
    }
}
