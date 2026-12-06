//
//  ProjectMemoryView.swift
//  ArgosUI
//
//  «Memoria del proyecto» (Mac e iPhone/iPad), dentro de la pantalla de Encargos: notas por
//  tipo (comandos de build, convenciones, trampas), las sugerencias cuando Claude tropieza
//  dos veces con lo mismo y el editor de una nota.
//

import SwiftUI

struct ProjectMemorySection: View {
    @Bindable var model: ProjectMemoryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Memoria del proyecto").font(.headline)
            Text("Notas que Claude recibe al arrancar en este proyecto (también los agentes), junto con el contexto de Argos.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.suggestions.isEmpty { suggestionList }
            if model.isLoading {
                ProgressView().controlSize(.small)
            } else if model.memory.entries.isEmpty {
                Text("Aún no hay notas. Añade cómo se compila, qué convenciones se siguen y con qué se suele tropezar.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(MemoryEntry.Kind.allCases, id: \.self) { (kind: MemoryEntry.Kind) in
                    kindSection(kind)
                }
            }
            if let error = model.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if !model.memory.isWritable {
                Text("El servidor tiene la memoria en un formato más nuevo: actualiza Argos para cambiarla.")
                    .font(.callout).foregroundStyle(.orange)
            } else {
                Button { model.startNew() } label: { Label("Añadir nota", systemImage: "plus") }
                    .disabled(!model.canAdd)
            }
        }
        .task { await model.load() }
        .sheet(item: $model.editing) { (entry: MemoryEntry) in
            ProjectMemoryEditor(model: model, entry: entry)
        }
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Claude tropezó varias veces con lo mismo", systemImage: "lightbulb.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
            ForEach(model.suggestions) { (stumble: MemoryStumble) in
                VStack(alignment: .leading, spacing: 4) {
                    Text("«\(stumble.program)» falló \(stumble.count) veces con «\(stumble.error)»")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Añadir a la memoria") { model.startAccepting(stumble) }
                        Button("Descartar") { Task { await model.dismiss(stumble) } }
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isWorking)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
    }

    @ViewBuilder
    private func kindSection(_ kind: MemoryEntry.Kind) -> some View {
        let items = model.entries(kind)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(kind.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(items) { (entry: MemoryEntry) in
                    HStack(alignment: .top) {
                        Text(entry.displayText).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button("Editar") { model.startEditing(entry) }.buttonStyle(.borderless)
                        Button("Borrar", role: .destructive) { Task { await model.delete(entry) } }
                            .buttonStyle(.borderless)
                    }
                    .disabled(model.isWorking)
                }
            }
        }
    }
}

extension MemoryEntry.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .build: return "Comandos de build y pruebas"
        case .convention: return "Convenciones"
        case .trap: return "Trampas conocidas"
        }
    }
}

private struct ProjectMemoryEditor: View {
    @Bindable var model: ProjectMemoryModel
    @State var entry: MemoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Nota de memoria").font(.headline)
            Picker("Tipo", selection: $entry.kind) {
                ForEach(MemoryEntry.Kind.allCases, id: \.self) { (kind: MemoryEntry.Kind) in
                    Text(kind.title).tag(kind)
                }
            }
            TextEditor(text: $entry.text)
                .frame(minHeight: 100, maxHeight: 200)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
                .accessibilityLabel(Text("Texto de la nota"))
            Text("\(entry.text.count)/\(MemoryEntry.maxTextLength)")
                .font(.caption).foregroundStyle(entry.text.count > MemoryEntry.maxTextLength ? .red : .secondary)
            if let error = model.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Button("Cancelar") { model.cancelEditing() }
                Spacer()
                Button("Guardar") {
                    model.editing = entry
                    Task { await model.saveEditing() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || entry.text.count > MemoryEntry.maxTextLength || model.isWorking)
            }
        }
        .padding()
        #if os(macOS)
        .frame(minWidth: 420)
        #endif
    }
}
