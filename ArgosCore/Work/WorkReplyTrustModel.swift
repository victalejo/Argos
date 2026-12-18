//
//  WorkReplyTrustModel.swift
//  ArgosCore
//
//  «Responder solo en este chat» (Mac e iPhone/iPad): confirma con el dueño, registra la clave
//  de este dispositivo en el usuario del central que lee WhatsApp (por la conexión de este
//  dispositivo, nunca por el central) y anota la política `trust.reply` firmada, quitando la
//  que cubría el chat hasta ahora.
//

import Foundation
import Observation

@MainActor
@Observable
final class WorkReplyTrustModel {

    let task: WorkTask
    /// Envía solas las respuestas que redacte Comunicación.
    var auto: Bool
    /// Acuse de recibo al aceptar una tarea de este chat (vacío: ninguno).
    var ack: String
    private(set) var saving = false
    private(set) var error: String?
    @ObservationIgnored private let store: WorkLogStore
    @ObservationIgnored private let office: (any WorkTransport)?
    @ObservationIgnored private let signer: @MainActor () throws -> any WorkSigner
    @ObservationIgnored private let confirmOwner: @MainActor (String) async -> Bool

    init(task: WorkTask, store: WorkLogStore, office: (any WorkTransport)?,
         signer: @escaping @MainActor () throws -> any WorkSigner = { try WorkDeviceKey.signer() },
         confirmOwner: @escaping @MainActor (String) async -> Bool = { await WorkOwnerCheck.confirm(reason: $0) }) {
        self.task = task
        self.store = store
        self.office = office
        self.signer = signer
        self.confirmOwner = confirmOwner
        let current = store.replyTrust(for: task.source, project: task.project?.id)
        auto = current?.auto ?? true
        ack = current?.ack ?? ""
    }

    /// Nombre del chat para mostrarlo.
    var chat: String { task.source?.chat ?? task.source?.chatID ?? "" }

    /// Hay conexión con el servidor que lee WhatsApp.
    var hasOffice: Bool { office != nil }

    var trimmedAck: String { ack.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isAckTooLong: Bool { trimmedAck.count > WorkReplyTrust.ackLimit }

    var canSave: Bool {
        !saving && office != nil && !isAckTooLong && (auto || !trimmedAck.isEmpty)
    }

    /// `true` si la política quedó anotada.
    func save(now: Date = Date()) async -> Bool {
        guard !saving else { return false }
        saving = true
        error = nil
        defer { saving = false }
        do {
            guard let office else { throw WorkReplyTrustError.noOffice }
            let signer = try signer()
            let policy = try WorkReplyTrust.make(source: task.source, project: task.project?.id, auto: auto, ack: ack,
                                                 device: store.actor.id, keyID: signer.keyID, now: now)
            let reason = String(localized: "Responder sin preguntar en «\(chat)»")
            guard await confirmOwner(reason) else { throw WorkTaskTrustError.unconfirmed }
            let script = WorkReplyTrustKey.registerScript(signer: signer, device: store.actor.id,
                                                          deviceName: WorkDeviceKey.displayName, now: now)
            let line = try await office.runWorkCommand("sh -s", input: Data(script.utf8))
            try WorkReplyTrustKey.check(line, keyID: signer.keyID)
            var events: [WorkEvent] = []
            if let previous = store.replyTrust(for: task.source, project: task.project?.id) {
                events.append(WorkTrustSigning.removal(previous, by: store.actor, now: now))
            }
            events.append(try WorkTrustSigning.event(policy, signer: signer, by: store.actor, now: now))
            store.record(events)
            return true
        } catch {
            self.error = error.userMessage
            Log.store.error("No se pudo guardar la respuesta automática: \(error.userMessage, privacy: .public)")
            return false
        }
    }
}
