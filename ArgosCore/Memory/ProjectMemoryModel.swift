//
//  ProjectMemoryModel.swift
//  ArgosCore
//
//  Apartado «Memoria del proyecto» (Mac e iPhone/iPad): las notas del proyecto, crear,
//  editar y borrar, y las sugerencias cuando Claude tropieza dos veces con lo mismo. Cada
//  cambio se aplica sobre el projects.json recién leído (no pisa a otro dispositivo) y
//  después se actualiza la copia que lee el hook de arranque de Claude.
//

import Foundation
import Observation

@MainActor
@Observable
final class ProjectMemoryModel {

    private(set) var memory: ProjectMemory = .empty
    private(set) var suggestions: [MemoryStumble] = []
    private(set) var isLoading = true
    private(set) var isWorking = false
    private(set) var isScanning = false
    private(set) var errorMessage: String?

    /// Nota en edición (nueva o existente) o sugerencia que se está completando.
    var editing: MemoryEntry?
    private(set) var editingSignature: String?

    @ObservationIgnored private let service: any SSHServicing
    @ObservationIgnored let project: Project

    init(service: any SSHServicing, project: Project) {
        self.service = service
        self.project = project
    }

    var canAdd: Bool { memory.isWritable && memory.canAddEntry && !isWorking }

    func entries(_ kind: MemoryEntry.Kind) -> [MemoryEntry] { memory.entries.filter { $0.kind == kind } }

    /// Lee la memoria y, sin esperar a nada más, busca tropiezos repetidos.
    func load() async {
        do {
            let report = try await ConnectionPriority.background { try await self.service.loadProjectsReport() }
            memory = report.memory[project.id] ?? .empty
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            Log.ssh.error("Memoria: \(error.userMessage, privacy: .public)")
            errorMessage = error.userMessage
        }
        isLoading = false
        await scan()
    }

    func scan() async {
        guard !isScanning, memory.isWritable else { return }
        isScanning = true
        defer { isScanning = false }
        do {
            let output = try await ConnectionPriority.background {
                try await self.service.scanProjectTranscripts(projectPath: self.project.path)
            }
            suggestions = ProjectStumbles.detect(from: output, memory: memory)
        } catch is CancellationError {
            return
        } catch {
            // Sugerir es un extra: un fallo de lectura no molesta al usuario.
            Log.ssh.notice("Memoria: no se pudieron leer las conversaciones: \(error.userMessage, privacy: .public)")
            suggestions = []
        }
    }

    // MARK: - Edición

    func startNew(kind: MemoryEntry.Kind = .convention) {
        editingSignature = nil
        editing = MemoryEntry(kind: kind, text: "")
    }

    func startEditing(_ entry: MemoryEntry) {
        editingSignature = nil
        editing = entry
    }

    /// Una sugerencia pasa a ser una nota nueva que el usuario completa antes de guardar.
    func startAccepting(_ stumble: MemoryStumble) {
        editingSignature = stumble.signature
        editing = MemoryEntry(kind: .trap, text: stumble.suggestedText)
    }

    func cancelEditing() {
        editing = nil
        editingSignature = nil
    }

    func saveEditing() async {
        guard var entry = editing else { return }
        entry.text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.text.isEmpty else { return }
        guard entry.text.count <= MemoryEntry.maxTextLength else {
            errorMessage = ProjectMemoryError.tooLong.errorDescription
            return
        }
        let isNew = !memory.entries.contains { $0.id == entry.id }
        guard !isNew || memory.canAddEntry else {
            errorMessage = ProjectMemoryError.tooMany.errorDescription
            return
        }
        let signature = editingSignature
        let saved = entry
        if await persist({ current in
            let updated = current.upserting(saved)
            return signature.map { updated.dismissing($0) } ?? updated
        }) {
            editing = nil
            editingSignature = nil
            if let signature { suggestions.removeAll { $0.signature == signature } }
        }
    }

    /// Añade una nota ya redactada (la pide Claude y el usuario la acepta). Devuelve el motivo
    /// si no se pudo guardar.
    func addNote(kind: MemoryEntry.Kind, text: String) async -> String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        guard clean.count <= MemoryEntry.maxTextLength else { return ProjectMemoryError.tooLong.errorDescription }
        do {
            let report = try await ConnectionPriority.background { try await self.service.loadProjectsReport() }
            memory = report.memory[project.id] ?? .empty
        } catch {
            return error.userMessage
        }
        guard memory.isWritable else { return ProjectMemoryError.unreadable.errorDescription }
        guard memory.canAddEntry else { return ProjectMemoryError.tooMany.errorDescription }
        errorMessage = nil
        let entry = MemoryEntry(kind: kind, text: clean)
        guard await persist({ $0.upserting(entry) }) else { return errorMessage }
        return nil
    }

    func delete(_ entry: MemoryEntry) async {
        _ = await persist { $0.removing(id: entry.id) }
    }

    /// «No me interesa»: no se vuelve a proponer.
    func dismiss(_ stumble: MemoryStumble) async {
        if await persist({ $0.dismissing(stumble.signature) }) {
            suggestions.removeAll { $0.signature == stumble.signature }
        }
    }

    // MARK: - Guardado

    private func persist(_ change: @escaping @Sendable (ProjectMemory) -> ProjectMemory) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        defer { isWorking = false }
        let id = project.id
        do {
            let report = try await service.updateProjectsDocument { try $0.updatingMemory(projectID: id, change) }
            let updated = report.memory[id] ?? .empty
            memory = updated
            errorMessage = nil
            do {
                try await service.writeProjectMemoryFile(projectPath: project.path, text: updated.serverFile)
            } catch {
                // projects.json ya está guardado; solo falta la copia para Claude.
                Log.ssh.error("Memoria: no se pudo escribir la copia para Claude: \(error.userMessage, privacy: .public)")
                errorMessage = String(localized: "La nota se guardó, pero no se pudo actualizar lo que lee Claude al arrancar: \(error.userMessage)")
            }
            return true
        } catch {
            Log.ssh.error("Memoria: \(error.userMessage, privacy: .public)")
            errorMessage = error.userMessage
            return false
        }
    }
}
