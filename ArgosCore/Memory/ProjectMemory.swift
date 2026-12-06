//
//  ProjectMemory.swift
//  ArgosCore
//
//  Memoria de proyecto (lógica pura): notas cortas por proyecto (comandos de build,
//  convenciones, trampas conocidas) en la clave `memory` de su entrada de `projects.json`:
//      "memory": { "entries": [{id, kind, text}], "dismissed": ["<firma>"] }
//  Cambio ADITIVO sin subir `version`: las versiones publicadas conservan las claves que no
//  conocen (ver `ProjectsDocument`). Cada entrada y el objeto conservan sus claves
//  desconocidas y lo ilegible se guarda tal cual. El servidor no es de fiar: el texto se
//  limpia al mostrarlo y al entregarlo a Claude.
//

import Foundation

struct MemoryEntry: Identifiable, Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case build, convention, trap
    }

    let id: String
    var kind: Kind
    var text: String
    var extra: [String: JSONValue] = [:]

    static let maxTextLength = 500
    static let maxIDLength = 100
    static let knownKeys: Set<String> = ["id", "kind", "text"]

    init(id: String = UUID().uuidString.lowercased(), kind: Kind, text: String, extra: [String: JSONValue] = [:]) {
        self.id = id
        self.kind = kind
        self.text = text
        self.extra = extra
    }

    init?(json value: JSONValue) {
        guard let object = value.objectValue,
              let id = object["id"]?.stringValue, !id.isEmpty, id.count <= Self.maxIDLength,
              let text = object["text"]?.stringValue, text.count <= Self.maxTextLength * 2
        else { return nil }
        self.id = id
        self.text = text
        let raw = object["kind"]?.stringValue
        self.kind = raw.flatMap(Kind.init(rawValue:)) ?? .convention
        var extra = object.filter { !Self.knownKeys.contains($0.key) }
        // Un tipo que esta versión no conoce se conserva tal cual.
        if let raw, Kind(rawValue: raw) == nil { extra["kind"] = .string(raw) }
        self.extra = extra
    }

    var json: JSONValue {
        var object = extra
        object["id"] = .string(id)
        object["text"] = .string(text)
        if extra["kind"] == nil { object["kind"] = .string(kind.rawValue) }
        return .object(object)
    }

    /// Texto visible: una línea, sin caracteres de control y con tope.
    var displayText: String { String(PromptText.singleLine(text).prefix(Self.maxTextLength)) }
}

struct ProjectMemory: Equatable, Sendable {
    var entries: [MemoryEntry]
    var invalid: [JSONValue]
    /// Firmas de sugerencias ya aceptadas o descartadas (no se vuelven a proponer).
    var dismissed: [String]
    var extra: [String: JSONValue]
    /// La clave existe pero no tiene la forma que entiende esta versión: se lee vacía y no se reescribe.
    var isWritable: Bool

    static let empty = ProjectMemory(entries: [], invalid: [], dismissed: [], extra: [:], isWritable: true)
    static let maxEntries = 60
    static let maxDismissed = 200

    static func parse(_ value: JSONValue?) -> ProjectMemory {
        guard let value else { return .empty }
        guard let object = value.objectValue else {
            return ProjectMemory(entries: [], invalid: [], dismissed: [], extra: [:], isWritable: false)
        }
        var entries: [MemoryEntry] = []
        var invalid: [JSONValue] = []
        var seen: Set<String> = []
        for item in object["entries"]?.arrayValue ?? [] {
            if let entry = MemoryEntry(json: item), !seen.contains(entry.id) {
                seen.insert(entry.id)
                entries.append(entry)
            } else {
                invalid.append(item)
            }
        }
        let dismissed = (object["dismissed"]?.arrayValue ?? []).compactMap(\.stringValue)
        var extra = object
        extra["entries"] = nil
        extra["dismissed"] = nil
        return ProjectMemory(entries: entries, invalid: invalid, dismissed: dismissed, extra: extra, isWritable: true)
    }

    var isEmpty: Bool { entries.isEmpty && invalid.isEmpty && dismissed.isEmpty && extra.isEmpty }

    /// `nil` = nada que guardar (la clave se quita y el archivo queda como antes).
    var json: JSONValue? {
        guard !isEmpty else { return nil }
        var object = extra
        if !(entries.isEmpty && invalid.isEmpty) { object["entries"] = .array(entries.map(\.json) + invalid) }
        if !dismissed.isEmpty { object["dismissed"] = .array(dismissed.suffix(Self.maxDismissed).map(JSONValue.string)) }
        return .object(object)
    }

    var canAddEntry: Bool { entries.count < Self.maxEntries }

    // MARK: - Cambios (se aplican sobre lo último leído, en cada reintento)

    func upserting(_ entry: MemoryEntry) -> ProjectMemory {
        var copy = self
        if let index = copy.entries.firstIndex(where: { $0.id == entry.id }) {
            var merged = entry
            merged.extra = copy.entries[index].extra.merging(entry.extra) { _, new in new }
            copy.entries[index] = merged
        } else if copy.canAddEntry {
            copy.entries.append(entry)
        }
        return copy
    }

    func removing(id: String) -> ProjectMemory {
        var copy = self
        copy.entries.removeAll { $0.id == id }
        return copy
    }

    func dismissing(_ signature: String) -> ProjectMemory {
        guard !dismissed.contains(signature) else { return self }
        var copy = self
        copy.dismissed.append(signature)
        return copy
    }
}

enum ProjectMemoryError: LocalizedError, Equatable {
    case unreadable
    case projectNotFound
    case tooLong
    case tooMany

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return String(localized: "La memoria del proyecto tiene en el servidor un formato que esta versión de Argos no entiende; no se ha cambiado. Actualiza Argos.")
        case .projectNotFound:
            return String(localized: "El proyecto ya no está en el servidor.")
        case .tooLong:
            return String(localized: "La nota es demasiado larga (máximo \(String(MemoryEntry.maxTextLength)) caracteres).")
        case .tooMany:
            return String(localized: "Ya hay \(String(ProjectMemory.maxEntries)) notas: borra alguna antes de añadir otra.")
        }
    }
}

extension ProjectsDocument {
    static let memoryKey = "memory"

    /// Memoria de cada proyecto que tiene (o que no se puede leer).
    var allProjectMemory: [UUID: ProjectMemory] {
        var result: [UUID: ProjectMemory] = [:]
        for case .valid(let project, let raw) in entries where result[project.id] == nil {
            let memory = ProjectMemory.parse(raw[Self.memoryKey])
            if !memory.isEmpty || !memory.isWritable { result[project.id] = memory }
        }
        return result
    }

    func updatingMemory(projectID: UUID, _ change: (ProjectMemory) -> ProjectMemory) throws -> ProjectsDocument {
        guard !isNewerThanSupported else { throw ProjectError.newerFormat(version) }
        guard let index = entries.firstIndex(where: { if case .valid(let project, _) = $0 { return project.id == projectID } else { return false } }),
              case .valid(let project, var raw) = entries[index]
        else { throw ProjectMemoryError.projectNotFound }
        let current = ProjectMemory.parse(raw[Self.memoryKey])
        guard current.isWritable else { throw ProjectMemoryError.unreadable }
        raw[Self.memoryKey] = change(current).json
        var copy = self
        copy.entries[index] = .valid(project, raw: raw)
        return copy
    }
}
