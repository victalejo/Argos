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
    let kind: ClaudeShowValidator.Kind

    var isImage: Bool { kind == .image }

    /// Texto (txt, md, log, csv, json): se enseña como texto, no con Vista Rápida.
    var text: String? { kind == .text ? String(decoding: data, as: UTF8.self) : nil }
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
            // El servidor no es de fiar: el contenido tiene que ser de su tipo.
            if let problem = ClaudeShowValidator.problem(content.data, fileExtension: attachment.fileExtension) {
                throw ClaudeShowError(detail: problem)
            }
            guard let kind = ClaudeShowValidator.kind(ofExtension: attachment.fileExtension) else {
                throw ClaudeShowError(detail: String(localized: "tipo no admitido."))
            }
            files.append(ClaudeShowFile(
                id: attachment.name, data: content.data, displayName: Self.displayName(attachment), kind: kind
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
