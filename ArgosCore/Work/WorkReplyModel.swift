//
//  WorkReplyModel.swift
//  ArgosCore
//
//  Revisar y enviar la respuesta de una tarea (Argos 3.0, fase 4): el texto editable del
//  borrador vigente y su envío por el central (`OfficeReplyClient`). Si llega un borrador
//  nuevo (se pidió otro), sustituye al texto; uno editado a mano no se pisa con el mismo.
//

import Foundation

@MainActor
@Observable
final class WorkReplyModel {

    let taskID: ULID
    var text = ""
    private(set) var sending = false
    private(set) var error: String?
    private var draftID: ULID?
    private var draftText = ""

    init(taskID: ULID) {
        self.taskID = taskID
    }

    /// Carga el borrador vigente si es otro que el que se está editando.
    func load(_ draft: WorkReply.Draft?) {
        guard draft?.id != draftID else { return }
        draftID = draft?.id
        draftText = draft?.text ?? ""
        text = draftText
        error = nil
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isEdited: Bool { draftID != nil && trimmed != draftText.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isTooLong: Bool { trimmed.count > WorkReplyFold.textLimit }

    var canSend: Bool {
        !sending && draftID != nil && WorkFold.isText(trimmed, limit: WorkReplyFold.textLimit)
    }

    /// Envía el texto (tal cual o editado). `true` si salió.
    func send(store: WorkLogStore, transport: any WorkTransport) async -> Bool {
        guard canSend, let draftID else { return false }
        sending = true
        error = nil
        defer { sending = false }
        do {
            let event = try await OfficeReplyClient(transport: transport)
                .send(task: taskID, draft: draftID, text: trimmed, device: store.actor.id)
            // Ya está en el central; guardarlo aquí lo muestra al momento (entregarlo otra vez
            // no duplica nada).
            store.record([event])
            return true
        } catch {
            self.error = error.userMessage
            return false
        }
    }
}
