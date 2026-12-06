//
//  ProjectMemoryFile.swift
//  ArgosCore
//
//  La memoria de un proyecto tal como llega a Claude: un archivo de texto plano en el
//  servidor (`~/.config/argos/memory/<clave>.txt`, 0600) que el hook `SessionStart` de
//  Argos (`SessionContextScript`) añade al contexto al arrancar. `projects.json` es la
//  fuente de verdad; este archivo es solo su copia legible desde `sh`. Es texto para Claude:
//  va en español y no pasa por el catálogo de traducciones.
//

import Foundation

extension MemoryEntry.Kind {
    /// Etiqueta que lee Claude.
    var fileLabel: String {
        switch self {
        case .build: return "Comando"
        case .convention: return "Convención"
        case .trap: return "Trampa conocida"
        }
    }
}

extension ProjectMemory {
    static let maxFileCharacters = 2000
    static let maxFileLineLength = 300

    static func relativePath(projectPath: String) -> String {
        ".config/argos/memory/\(ClaudeUsageProjects.key(forPath: projectPath)).txt"
    }

    /// Una nota por línea (`[Comando] swift build`), agrupadas por tipo y con tope. Vacío
    /// = sin archivo.
    var serverFile: String {
        var lines: [String] = []
        var total = 0
        for kind in [MemoryEntry.Kind.build, .convention, .trap] {
            for entry in entries where entry.kind == kind {
                let text = String(PromptText.singleLine(entry.text).trimmingCharacters(in: .whitespaces).prefix(Self.maxFileLineLength))
                guard !text.isEmpty else { continue }
                let line = "[\(kind.fileLabel)] \(text)"
                guard total + line.count + 1 <= Self.maxFileCharacters else { return lines.joined(separator: "\n") + "\n" }
                lines.append(line)
                total += line.count + 1
            }
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }
}
