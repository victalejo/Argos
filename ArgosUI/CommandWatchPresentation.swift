//
//  CommandWatchPresentation.swift
//  ArgosUI
//
//  Lo que enseña «Avísame cuando termine» en el terminal (Mac e iPhone/iPad): la alerta
//  tras armar o cancelar (con acceso a la integración de shell si el aviso no tendrá código)
//  y la hoja «Avisos de comandos».
//

import SwiftUI

struct CommandWatchPresentation: ViewModifier {
    @Bindable var model: CommandWatchModel

    func body(content: Content) -> some View {
        content
            .alert("Avísame cuando termine", isPresented: hasMessage) {
                alertButtons
            } message: {
                Text(model.message ?? "")
            }
            .sheet(isPresented: $model.isShowingSettings) {
                settings
            }
    }

    @ViewBuilder
    private var alertButtons: some View {
        if model.offersHook {
            Button("Avisos de comandos…") { model.isShowingSettings = true }
        }
        Button("Aceptar", role: .cancel) {}
    }

    @ViewBuilder
    private var settings: some View {
        #if os(macOS)
        CommandWatchSettingsView(model: model).frame(minWidth: 560, minHeight: 520)
        #else
        CommandWatchSettingsView(model: model)
        #endif
    }

    private var hasMessage: Binding<Bool> {
        Binding<Bool>(
            get: { model.message != nil },
            set: { (shown: Bool) in if !shown { model.message = nil } }
        )
    }
}

/// `CommandWatchPresentation` cuando el modelo existe (se crea al aparecer o con el view model).
struct OptionalCommandWatchPresentation: ViewModifier {
    let model: CommandWatchModel?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let model {
            content.commandWatchPresentation(model)
        } else {
            content
        }
    }
}

extension View {
    func commandWatchPresentation(_ model: CommandWatchModel) -> some View {
        modifier(CommandWatchPresentation(model: model))
    }
}
