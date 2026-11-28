//
//  SessionsViewModel+Show.swift
//  ArgosCore
//
//  Archivos de `argos show`: se leen solo de `~/.config/argos/notify/<id>.d/` (el script
//  los copió allí), con nombres validados, sin salir de esa carpeta (enlaces incluidos) y
//  con tope de tamaño.
//

import Foundation

/// Un archivo de `argos show` ya descargado.
struct ClaudeShowFile: Identifiable, Sendable {
    let id: String
    let data: Data
    /// Nombre con su extensión (Vista Rápida decide el tipo por ella).
    let displayName: String
    let isImage: Bool
}

struct ClaudeShowError: LocalizedError {
    let detail: String
    var errorDescription: String? { String(localized: "No se pudo abrir el archivo: \(detail)") }
}

extension SessionsViewModel {

    func loadAttachments(of note: ClaudeNote) async throws -> [ClaudeShowFile] {
        var files: [ClaudeShowFile] = []
        for attachment in note.attachments {
            guard let paths = ClaudeNoteAttachment.remotePaths(noteID: note.id, name: attachment.name) else {
                throw ClaudeShowError(detail: String(localized: "nombre no válido."))
            }
            let content = try await service.readRemoteFile(
                paths.path, root: paths.root, maxBytes: UInt64(ClaudeNoteAttachment.maxBytes)
            )
            guard !content.isTruncated else {
                throw ClaudeShowError(detail: String(localized: "es demasiado grande."))
            }
            files.append(ClaudeShowFile(
                id: attachment.name, data: content.data,
                displayName: Self.displayName(attachment), isImage: attachment.isImage
            ))
        }
        return files
    }

    /// El nombre original con la extensión real (y sin barras).
    nonisolated static func displayName(_ attachment: ClaudeNoteAttachment) -> String {
        let suffix = "." + attachment.fileExtension
        let name = attachment.originalName.lowercased().hasSuffix(suffix)
            ? attachment.originalName : attachment.originalName + suffix
        return name.replacingOccurrences(of: "/", with: "-")
    }
}
