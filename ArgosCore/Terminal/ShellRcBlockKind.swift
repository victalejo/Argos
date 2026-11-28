//
//  ShellRcBlockKind.swift
//  ArgosCore
//
//  Los bloques marcados que Argos puede añadir a ~/.zshrc o ~/.bashrc del servidor (lógica
//  pura): las marcas de prompt OSC 133 (`ShellIntegrationBlock`) y el hook del código de
//  salida de «Avísame cuando termine» (`CommandWatchHook`). Cada uno va entre sus dos
//  líneas de marca: instalar sustituye el bloque anterior (idempotente, nunca lo duplica),
//  quitarlo deja el archivo como estaba sin él y nada de fuera del bloque se toca. Los dos
//  conviven en el mismo archivo sin pisarse.
//

import Foundation

enum ShellRcBlockKind: Sendable, CaseIterable {
    case osc133
    case commandWatch

    var beginMarker: String {
        switch self {
        case .osc133: return ShellIntegrationBlock.beginMarker
        case .commandWatch: return CommandWatchHook.beginMarker
        }
    }

    var endMarker: String {
        switch self {
        case .osc133: return ShellIntegrationBlock.endMarker
        case .commandWatch: return CommandWatchHook.endMarker
        }
    }

    func block(for shell: ShellIntegrationBlock.Shell) -> String {
        switch self {
        case .osc133: return ShellIntegrationBlock.block(for: shell)
        case .commandWatch: return CommandWatchHook.block(for: shell)
        }
    }

    /// ¿Tiene el archivo el bloque (en cualquier versión)?
    func isInstalled(in content: String) -> Bool {
        range(in: content) != nil
    }

    /// ¿Tiene el bloque en su versión actual?
    func isCurrent(in content: String, shell: ShellIntegrationBlock.Shell) -> Bool {
        guard let range = range(in: content) else { return false }
        return content[range] == block(for: shell)
    }

    /// El archivo con el bloque actual al final (sustituye uno anterior en su sitio).
    func installing(into content: String, shell: ShellIntegrationBlock.Shell) -> String {
        let block = block(for: shell)
        if let range = range(in: content) {
            var updated = content
            updated.replaceSubrange(range, with: block)
            return updated
        }
        var updated = content
        if !updated.isEmpty && !updated.hasSuffix("\n") { updated += "\n" }
        if !updated.isEmpty { updated += "\n" }
        return updated + block + "\n"
    }

    /// El archivo sin el bloque (y sin la línea en blanco que se añadió antes de él).
    func removing(from content: String) -> String {
        guard let range = range(in: content) else { return content }
        var before = String(content[..<range.lowerBound])
        var after = String(content[range.upperBound...])
        if after.hasPrefix("\n") { after.removeFirst() }
        if before.hasSuffix("\n\n") { before.removeLast() }
        return before + after
    }

    /// Del principio de la línea de inicio al final de la de cierre.
    func range(in content: String) -> Range<String.Index>? {
        guard let begin = content.range(of: beginMarker),
              let end = content.range(of: endMarker, range: begin.upperBound..<content.endIndex) else { return nil }
        // La marca de inicio debe empezar una línea.
        guard begin.lowerBound == content.startIndex || content[content.index(before: begin.lowerBound)] == "\n" else {
            return nil
        }
        return begin.lowerBound..<end.upperBound
    }
}
