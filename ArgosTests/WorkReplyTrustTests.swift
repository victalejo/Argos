//
//  WorkReplyTrustTests.swift
//  ArgosTests
//
//  Responder solo en un chat (Argos 3.0, fase 4b): la política `trust.reply` firmada, su
//  plegado, el acuse y el envío automático al plegar las tareas, el registro de la clave en
//  el servidor que lee WhatsApp y el modelo de la hoja. Lógica pura y un transporte simulado;
//  lo que verifica y envía el central está en `OfficeReplyTests`.
//

import Foundation
import Testing
@testable import Argos

@MainActor
@Suite("Trabajo: responder solo en un chat")
struct WorkReplyTrustTests {

    private let mac = WorkEvent.Actor(kind: "device", id: "mac-test")
    private let sender = WorkEvent.Actor(kind: "script", id: "argos-office-fetch")
    private let project = WorkTask.ProjectRef(id: UUID(), node: "vic", name: "pamela")
    private let start = Date(timeIntervalSince1970: 1_765_900_000)
    private let source = WorkTask.Source(kind: "whatsapp", ref: "false_1@g.us_ABC_2@lid", from: "Lina",
                                         quote: "¿Cambian el logo?", chat: "Equipo", chatID: "1@g.us")

    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    private func policy(auto: Bool = true, ack: String = "Recibido, ya lo reviso.", minute: Double = 0,
                        signer: WorkSoftwareSigner) throws -> WorkReplyTrust {
        try WorkReplyTrust.make(source: source, project: project.id, auto: auto, ack: ack, device: "mac-test",
                                keyID: signer.keyID, now: at(minute))
    }

    @Test("La política se firma con lo que relee el central y exige chat, algo que hacer y un acuse válido")
    func payload() throws {
        let signer = WorkSoftwareSigner.generate()
        let made = try policy(ack: "  Recibido, ya lo reviso.\n", signer: signer)
        #expect(made.ack == "Recibido, ya lo reviso." && made.auto && made.chat == "1@g.us" && made.chatName == "Equipo")
        let payload = try made.payload()
        #expect(WorkReplyTrust(payload: payload) == made)
        let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(Set(object.keys) == ["v", "type", "policy", "project", "source", "chat", "name", "auto", "ack", "created",
                                     "device", "key"])
        #expect(object["project"] as? String == project.id.uuidString.lowercased())
        #expect(String(decoding: payload, as: UTF8.self).contains("\"created\":\"2025-12-16T15:46:40Z\""))

        #expect(throws: WorkReplyTrustError.nothing) {
            try WorkReplyTrust.make(source: source, project: project.id, auto: false, ack: "  ", device: "d", keyID: signer.keyID)
        }
        #expect(throws: WorkReplyTrustError.badAck) {
            try WorkReplyTrust.make(source: source, project: project.id, auto: true,
                                    ack: String(repeating: "a", count: WorkReplyTrust.ackLimit + 1), device: "d", keyID: signer.keyID)
        }
        var mail = source
        mail.kind = "gmail"
        #expect(throws: WorkReplyTrustError.noChat) {
            try WorkReplyTrust.make(source: mail, project: project.id, auto: true, ack: "", device: "d", keyID: signer.keyID)
        }
        #expect(throws: WorkReplyTrustError.noChat) {
            try WorkReplyTrust.make(source: source, project: nil, auto: true, ack: "", device: "d", keyID: signer.keyID)
        }
        for error in [WorkReplyTrustError.noChat, .nothing, .badAck, .noOffice, .officeOutdated, .keyNotRegistered] {
            #expect(error.errorDescription?.isEmpty == false)
        }
    }

    @Test("Solo cuentan las firmadas en su propio hilo; quitar una la marca y vale la más reciente")
    func fold() throws {
        let signer = WorkSoftwareSigner.generate()
        let first = try policy(minute: 0, signer: signer)
        let second = try policy(auto: false, minute: 5, signer: signer)
        let signedFirst = try WorkTrustSigning.event(first, signer: signer, by: mac, now: at(0))
        let signedSecond = try WorkTrustSigning.event(second, signer: signer, by: mac, now: at(5))
        let unsigned = WorkEvent(ts: at(5), task: second.id, kind: .policySet, by: mac, data: signedSecond.data)
        let elsewhere = WorkEvent(ts: at(6), task: ULID(date: at(6)), kind: .policySet, by: mac, data: signedFirst.data,
                                  sig: signedFirst.sig)
        // Una trust.source del mismo chat no es una trust.reply.
        let chatTrust = try WorkSourceTrust.make(source: source, project: project.id, node: "vic", variant: "0123456789ab",
                                                 push: false, device: "d", keyID: signer.keyID, now: at(1))
        let chatTrustEvent = try WorkTrustSigning.event(chatTrust, signer: signer, by: mac, now: at(1))

        var policies = WorkTrustFold.replyPolicies(from: [signedFirst, unsigned, elsewhere, chatTrustEvent])
        #expect(policies.map(\.id) == [first.id])
        policies = WorkTrustFold.replyPolicies(from: [signedFirst, signedSecond])
        #expect(WorkTrustFold.covering(source, project: project.id, policies: policies)?.id == second.id)
        #expect(WorkTrustFold.covering(source, project: UUID(), policies: policies) == nil)

        policies = WorkTrustFold.replyPolicies(from: [signedFirst, signedSecond, WorkTrustSigning.removal(second, by: mac, now: at(7))])
        #expect(policies.first { $0.id == second.id }?.removed == true)
        #expect(WorkTrustFold.covering(source, project: project.id, policies: policies)?.id == first.id)
        // Las otras políticas no la confunden con las suyas.
        #expect(WorkTrustFold.policies(from: [signedFirst]).isEmpty)
        #expect(WorkTrustFold.sourcePolicies(from: [signedFirst]).isEmpty)
    }

    @Test("La tarea guarda el primer acuse y la respuesta sabe si salió sola")
    func ackAndAutomatic() throws {
        let created = try #require(WorkTaskActions.create(WorkTaskDraft(title: "Logo", project: project, source: source),
                                                          by: mac, now: at(0)))
        let id = try #require(created.task)
        let policyID = ULID(date: at(0))
        func acked(_ text: String, _ minute: Double) -> WorkEvent {
            WorkEvent(ts: at(minute), task: id, kind: .replyAcked, by: sender,
                      data: ["channel": .string("whatsapp"), "text": .string(text), "policy": .string(policyID.string)])
        }
        let done = WorkEvent(ts: at(10), task: id, kind: .taskUpdated, by: mac, data: ["state": .string("done")])
        let sent = WorkEvent(ts: at(12), task: id, kind: .replySent, by: sender,
                             data: ["channel": .string("whatsapp"), "text": .string("Listo"), "edited": .bool(false),
                                    "auto": .string(policyID.string)])
        let task = try #require(WorkFold.tasks(from: [created, acked("Recibido", 1), acked("Otro", 2), done, sent]).first)
        #expect(task.ack == WorkAck(text: "Recibido", at: at(1)))
        #expect(task.reply?.automatic == true && task.reply?.status == .sent(at: at(12), text: "Listo"))
        #expect(task.updatedAt == at(10))
        #expect(WorkEvent.Kind(rawValue: "reply.acked") == .replyAcked && WorkEvent.Kind.replyAcked.rawValue == "reply.acked")

        let manual = WorkEvent(ts: at(12), task: id, kind: .replySent, by: sender,
                               data: ["channel": .string("whatsapp"), "text": .string("Listo")])
        #expect(WorkFold.tasks(from: [created, done, manual]).first?.reply?.automatic == false)
        #expect(WorkFold.tasks(from: [created, acked(String(repeating: "a", count: 501), 1)]).first?.ack == nil)
    }

    @Test("El registro deja la clave en el servidor que lee WhatsApp y comprueba que sabe enviar solo")
    func register() throws {
        let signer = WorkSoftwareSigner.generate()
        let script = WorkReplyTrustKey.registerScript(signer: signer, device: "mac-test", deviceName: "Mac\nde 'Vic'", now: start)
        #expect(script.contains("$HOME/.config/argos/work/keys"))
        #expect(script.contains("\(signer.keyID).pem"))
        #expect(script.contains("'^def cmd_auto'"))
        #expect(!script.contains(signer.publicKeyPEM))
        try WorkReplyTrustKey.check("ARGOS_WORK_KEY_READY \(signer.keyID) 1", keyID: signer.keyID)
        #expect(throws: WorkReplyTrustError.officeOutdated) {
            try WorkReplyTrustKey.check("ARGOS_WORK_KEY_READY \(signer.keyID) 0", keyID: signer.keyID)
        }
        #expect(throws: WorkReplyTrustError.keyNotRegistered) {
            try WorkReplyTrustKey.check("ARGOS_WORK_KEY_READY 0000000000000000 1", keyID: signer.keyID)
        }
    }

    @Test("La hoja confirma con el dueño, registra la clave y cambia la política anterior por la nueva")
    func model() async throws {
        let signer = WorkSoftwareSigner.generate()
        let created = try #require(WorkTaskActions.create(WorkTaskDraft(title: "Logo", project: project, source: source),
                                                          by: mac, now: at(0)))
        let store = WorkLogStore(actor: mac, fileURL: nil)
        let previous = try policy(auto: true, ack: "", minute: -60, signer: signer)
        store.record([created, try WorkTrustSigning.event(previous, signer: signer, by: mac, now: at(-60))])
        let taskID = try #require(created.task)
        let task = try #require(store.task(taskID))

        let ready = FakeOfficeKeys(answer: { _ in "ARGOS_WORK_KEY_READY \(signer.keyID) 1" })
        var asked: [String] = []
        let refused = WorkReplyTrustModel(task: task, store: store, office: ready, signer: { signer },
                                          confirmOwner: { (reason: String) async -> Bool in asked.append(reason); return false })
        #expect(refused.auto && refused.ack.isEmpty)
        refused.ack = "Recibido"
        #expect(await refused.save() == false)
        #expect(refused.error == WorkTaskTrustError.unconfirmed.errorDescription)
        #expect(asked.count == 1 && asked[0].contains("Equipo"))
        #expect(await ready.inputs.isEmpty)

        let model = WorkReplyTrustModel(task: task, store: store, office: ready, signer: { signer }, confirmOwner: { _ in true })
        model.auto = false
        #expect(!model.canSave)
        model.ack = String(repeating: "a", count: WorkReplyTrust.ackLimit + 1)
        #expect(model.isAckTooLong && !model.canSave)
        model.ack = "  Recibido, ya lo reviso.  "
        #expect(model.canSave)
        #expect(await model.save(now: at(1)))
        #expect(model.error == nil)
        let script = String(decoding: try #require(await ready.inputs.first), as: UTF8.self)
        #expect(script.contains("\(signer.keyID).pem"))
        #expect(await ready.commands == ["sh -s"])
        let current = try #require(store.replyTrust(for: source, project: project.id))
        #expect(current.id != previous.id && !current.auto && current.ack == "Recibido, ya lo reviso.")
        #expect(store.replyPolicies.first { $0.id == previous.id }?.removed == true)

        let outdated = WorkReplyTrustModel(task: task, store: store, office: FakeOfficeKeys(answer: { _ in "ARGOS_WORK_KEY_READY \(signer.keyID) 0" }),
                                           signer: { signer }, confirmOwner: { _ in true })
        #expect(outdated.auto == false && outdated.ack == "Recibido, ya lo reviso.")
        #expect(await outdated.save(now: at(2)) == false)
        #expect(outdated.error == WorkReplyTrustError.officeOutdated.errorDescription)
        #expect(store.replyTrust(for: source, project: project.id)?.id == current.id)

        let offline = WorkReplyTrustModel(task: task, store: store, office: nil, signer: { signer }, confirmOwner: { _ in true })
        #expect(!offline.hasOffice && !offline.canSave)
        #expect(await offline.save() == false)
        #expect(offline.error == WorkReplyTrustError.noOffice.errorDescription)

        store.removeReplyTrust(current)
        #expect(store.replyTrust(for: source, project: project.id)?.id == nil)
    }
}

/// El servidor que lee WhatsApp, simulado: guarda lo que llega por stdin.
private actor FakeOfficeKeys: WorkTransport {
    let answer: @Sendable (String) -> String
    private(set) var inputs: [Data] = []
    private(set) var commands: [String] = []

    init(answer: @escaping @Sendable (String) -> String) {
        self.answer = answer
    }

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        WorkCommandOutput(stdout: "", stderr: "unexpected", exitCode: 127)
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        inputs.append(input)
        commands.append(command)
        return answer(command)
    }
}
