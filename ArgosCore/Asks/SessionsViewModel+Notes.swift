//
//  SessionsViewModel+Notes.swift
//  ArgosCore
//
//  Avisos de Claude (`argos notify`) de un servidor: los trae el sondeo (sección
//  `notices`) y se marcan como leídos en el servidor (así Mac e iPhone/iPad quedan en
//  sintonía).
//

import Foundation

extension SessionsViewModel {

    /// Aplica los avisos sin leer de un sondeo y devuelve los que no se habían notificado
    /// (un grupo «N avisos más» que creció cuenta como nuevo).
    @discardableResult
    func absorbNotes(_ fresh: [ClaudeNote]) -> [ClaudeNote] {
        let live = Set(fresh.map(\.id))
        readNoteIDs.formIntersection(live)
        // Tope también en la app: como mucho 20 por proyecto (el servidor no es de fiar).
        let visible = ClaudeNoteLimiter.capped(fresh.filter { !readNoteIDs.contains($0.id) })
        let new = visible.filter { !notifiedNoteKeys.contains($0.noticeKey) }
        notifiedNoteKeys.formUnion(new.map(\.noticeKey))
        notifiedNoteKeys = notifiedNoteKeys.filter { live.contains(String($0.prefix { $0 != "#" })) }
        if visible != unreadNotes { unreadNotes = visible }
        return new
    }

    /// Marca como leídos (desaparecen ya aquí; en el servidor, en cuanto responda).
    func markNotesRead(_ ids: [String]) async {
        let ids = ids.filter { !readNoteIDs.contains($0) }
        guard let command = ClaudeNoteCommands.markReadCommand(ids: ids) else { return }
        readNoteIDs.formUnion(ids)
        unreadNotes.removeAll { ids.contains($0.id) }
        do {
            _ = try await service.runAgentScript(command)
        } catch {
            // Siguen sin leer en el servidor: que vuelvan a verse en el próximo sondeo.
            readNoteIDs.subtract(ids)
            Log.ssh.error("Marcar avisos de Claude como leídos: \(error.userMessage, privacy: .public)")
        }
    }
}
