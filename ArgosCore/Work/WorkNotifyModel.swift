//
//  WorkNotifyModel.swift
//  ArgosCore
//
//  Oficina → Avisos (Mac e iPhone/iPad): a qué número de WhatsApp manda la oficina sus avisos.
//  Guardar confirma con el dueño, registra la clave de este dispositivo en el usuario del central
//  que lee WhatsApp (por la conexión de este dispositivo, nunca por el central) y anota la
//  política `trust.notify` firmada, quitando la anterior. «Enviar prueba» pide al central un
//  mensaje a ese chat.
//

import Foundation
import Observation

@MainActor
@Observable
final class WorkNotifyModel {

    /// El número tal como lo escribe el dueño.
    var phone: String
    /// También el resumen de las 8:00 y las 19:00.
    var summary: Bool
    private(set) var saving = false
    private(set) var testing = false
    private(set) var error: String?
    /// La prueba llegó a WhatsApp.
    private(set) var testSent = false
    @ObservationIgnored private let store: WorkLogStore
    @ObservationIgnored private let office: (any WorkTransport)?
    @ObservationIgnored private let signer: @MainActor () throws -> any WorkSigner
    @ObservationIgnored private let confirmOwner: @MainActor (String) async -> Bool
    @ObservationIgnored private let deliveryWait: Duration

    init(store: WorkLogStore, office: (any WorkTransport)?,
         signer: @escaping @MainActor () throws -> any WorkSigner = { try WorkDeviceKey.signer() },
         confirmOwner: @escaping @MainActor (String) async -> Bool = { await WorkOwnerCheck.confirm(reason: $0) },
         deliveryWait: Duration = .seconds(20)) {
        self.store = store
        self.office = office
        self.signer = signer
        self.confirmOwner = confirmOwner
        self.deliveryWait = deliveryWait
        let current = store.notifyTrust
        phone = current?.phone ?? ""
        summary = current?.summary ?? true
    }

    /// La política vigente (lo que ya está firmado).
    var current: WorkNotifyTrust? { store.notifyTrust }

    var hasOffice: Bool { office != nil }

    /// El chat al que irían los avisos con lo escrito (`nil` si el número no vale).
    var chat: String? { WorkNotifyTrust.chat(forPhone: phone) }

    /// Lo escrito difiere de lo firmado.
    var hasChanges: Bool { chat != current?.chat || summary != (current?.summary ?? true) }

    var canSave: Bool { !saving && office != nil && chat != nil && hasChanges }

    var canTest: Bool { !testing && !saving && office != nil && current != nil && !hasChanges }

    /// `true` si la política quedó anotada.
    func save(now: Date = Date()) async -> Bool {
        guard !saving else { return false }
        saving = true
        error = nil
        testSent = false
        defer { saving = false }
        do {
            guard let office else { throw WorkNotifyError.noOffice }
            let signer = try signer()
            let policy = try WorkNotifyTrust.make(phone: phone, summary: summary, device: store.actor.id,
                                                  keyID: signer.keyID, now: now)
            let reason = String(localized: "Enviar los avisos de la oficina a \(policy.phone)")
            guard await confirmOwner(reason) else { throw WorkTaskTrustError.unconfirmed }
            let script = WorkReplyTrustKey.registerScript(signer: signer, device: store.actor.id,
                                                          deviceName: WorkDeviceKey.displayName, now: now,
                                                          capability: "cmd_notify")
            let line = try await office.runWorkCommand("sh -s", input: Data(script.utf8))
            switch line.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "ARGOS_WORK_KEY_READY \(signer.keyID) 1": break
            case "ARGOS_WORK_KEY_READY \(signer.keyID) 0": throw WorkNotifyError.officeOutdated
            default: throw WorkNotifyError.keyNotRegistered
            }
            var events: [WorkEvent] = []
            if let previous = store.notifyTrust {
                events.append(WorkTrustSigning.removal(previous, by: store.actor, now: now))
            }
            events.append(try WorkTrustSigning.event(policy, signer: signer, by: store.actor, now: now))
            store.record(events)
            return true
        } catch {
            self.error = error.userMessage
            Log.store.error("No se pudo guardar el destino de los avisos: \(error.userMessage, privacy: .public)")
            return false
        }
    }

    /// Deja de enviar avisos por WhatsApp (sin firma).
    func turnOff(now: Date = Date()) {
        guard let current else { return }
        store.record([WorkTrustSigning.removal(current, by: store.actor, now: now)])
        phone = ""
        testSent = false
    }

    /// Un mensaje de prueba al chat firmado. Espera a que el destino haya salido de este dispositivo.
    func sendTest() async {
        guard !testing else { return }
        testing = true
        error = nil
        testSent = false
        defer { testing = false }
        do {
            guard let office else { throw WorkNotifyError.noOffice }
            let deadline = ContinuousClock.now + deliveryWait
            while store.unsentCount > 0 {
                guard ContinuousClock.now < deadline else { throw WorkNotifyError.notDelivered }
                try await Task.sleep(for: .milliseconds(500))
            }
            let output = try await office.runWorkCommand(OfficeNotifyCommand.test)
            try OfficeNotifyCommand.checkTest(output.stdout)
            testSent = true
        } catch {
            self.error = error.userMessage
            Log.store.error("No se pudo enviar la prueba de los avisos: \(error.userMessage, privacy: .public)")
        }
    }
}
