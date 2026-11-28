//
//  WebShotSettingsSection.swift
//  ArgosUI
//
//  Apartado «Capturas de la web» de los encargos de un proyecto (Mac e iPhone/iPad), junto al
//  presupuesto: interruptor (apagado por defecto), puerto y rutas fijas.
//

import SwiftUI

struct WebShotSettingsSection: View {
    @Bindable var model: WebShotSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Capturas de la web").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if model.reading == nil {
                loading
            } else if !model.canEdit {
                Text("Estas capturas las configuró una versión más nueva de Argos: actualiza la app para cambiarlas.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle("Capturar la web antes y después de cada encargo", isOn: $model.enabled)
                if model.enabled {
                    WebShotPortRow(model: model)
                    WebShotRoutesRow(model: model)
                    WebShotSettingsWarnings(model: model)
                }
                footer
            }
        }
        .task { await model.load() }
    }

    @ViewBuilder
    private var loading: some View {
        if let error = model.errorMessage {
            Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("El servidor abre la página del proyecto en localhost con un navegador sin ventana (escritorio a 1440 px y móvil a 390 px, página completa) al empezar y al terminar cada encargo, antes del revisor y del push. Se guardan las de los últimos 10 encargos.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = model.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Guardar capturas") { Task { await model.save() } }
                    .disabled(!model.canSave)
            }
        }
    }
}

/// Puerto: automático (el del proyecto) o uno fijo.
private struct WebShotPortRow: View {
    @Bindable var model: WebShotSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Puerto", selection: $model.fixedPort) {
                Text("Automático").tag(Int?.none)
                ForEach(options, id: \.self) { (port: Int) in
                    Text(label(port)).tag(Int?.some(port))
                }
            }
            Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var options: [Int] {
        var ports = model.selectablePorts.map(\.port)
        if let fixed = model.fixedPort, !ports.contains(fixed) { ports.append(fixed) }
        return ports
    }

    private func label(_ port: Int) -> String {
        let own = model.projectPorts.contains { $0.port == port }
        return own ? String(localized: "\(port) (del proyecto)") : String(port)
    }

    private var status: String {
        if let port = model.detectedPort {
            return String(localized: "Ahora se capturaría http://localhost:\(port). En los encargos en agente solo cuenta un servidor arrancado en su propio worktree.")
        }
        if model.fixedPort != nil {
            return String(localized: "Ese puerto no está escuchando ahora en el servidor.")
        }
        return String(localized: "Ahora no hay ningún servidor web del proyecto escuchando (p. ej. npm run dev): sin él no hay capturas.")
    }
}

/// Rutas fijas además de la raíz.
private struct WebShotRoutesRow: View {
    @Bindable var model: WebShotSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Rutas además de la raíz (una por línea, p. ej. /login)").font(.callout)
            TextEditor(text: $model.routesText)
                .font(.body.monospaced())
                .frame(minHeight: 50, maxHeight: 100)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
                .autocorrectionDisabled()
                .accessibilityLabel(Text("Rutas de la web que capturar"))
            if !model.invalidRoutes.isEmpty {
                Text("No valen: \(model.invalidRoutes.joined(separator: ", ")). Escribe solo la ruta, empezando por /, sin http:// ni el servidor.")
                    .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if !model.routeCountFits {
                Text("Como mucho \(WebShotSettings.maxRoutes) rutas.")
                    .font(.caption).foregroundStyle(.red)
            }
        }
    }
}

private struct WebShotSettingsWarnings: View {
    let model: WebShotSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.lacksBrowser {
                warning("No hay navegador en el servidor: instala chromium o google-chrome (o Playwright). Mientras tanto los encargos siguen, sin capturas.")
            }
            if model.enabled, model.reading?.browser != nil, model.reading?.hasPython == false {
                warning("El servidor no tiene python3: las capturas serán solo de la primera pantalla, no de la página completa.")
            }
            if model.enabled, model.reading?.isLowOnMemory == true {
                warning("Ahora el servidor va justo de memoria: mientras siga así, no se capturará.")
            }
            if model.dispatcherOutdated {
                warning("Otro dispositivo con una versión anterior de Argos instaló un despachador sin capturas: hasta que actualices Argos allí, no se capturará.")
            }
        }
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }
}
