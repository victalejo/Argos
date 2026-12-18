//
//  WorkNotifyTests.swift
//  ArgosTests
//
//  Destino de los avisos (`trust.notify`, fase 6e): qué número vale, lo que se firma, cuál manda
//  y la pantalla que lo guarda y lo prueba. Los números son de mentira.
//

import Foundation
import Testing
@testable import Argos

@Suite("Avisos: el destino firmado")
@MainActor
struct WorkNotifyTests {

    private let mac = WorkEvent.Actor(kind: "device", id: "mac-test")
    private func at(_ minutes: Double) -> Date { Date(timeIntervalSince1970: 1_766_000_000 + minutes * 60) }

    @Test("Un número internacional escrito a mano da un chat personal; lo demás no vale")
    func phones() {
        #expect(WorkNotifyTrust.chat(forPhone: "+57 300 000 0001") == "573000000001@c.us")
        #expect(WorkNotifyTrust.chat(forPhone: " (57) 300-000.0001 ") == "573000000001@c.us")
        #expect(WorkNotifyTrust.chat(forPhone: "573000000001") == "573000000001@c.us")
        for bad in ["", "300 12", "+57 300 abc 0001", "57+3000000001", "++573000000001", "0573000000001",
                    "1234567890123456", "120363000000000001@g.us"] {
            #expect(WorkNotifyTrust.chat(forPhone: bad) == nil, "\(bad)")
        }
        #expect(WorkNotifyTrust.isOwnerChat("573000000001@c.us"))
        #expect(!WorkNotifyTrust.isOwnerChat("120363000000000001@g.us"))
        #expect(!WorkNotifyTrust.isOwnerChat("57300000000a@c.us"))
    }

    @Test("Lo firmado se relee igual y manda la política más nueva sin quitar")
    func payloadAndFold() throws {
        let signer = WorkSoftwareSigner.generate()
        let first = try WorkNotifyTrust.make(phone: "+57 300 000 0001", summary: true, device: "mac-test",
                                             keyID: signer.keyID, now: at(0))
        #expect(first.phone == "+573000000001")
        let reread = try #require(WorkNotifyTrust(payload: try first.payload()))
        #expect(reread == first)
        let text = String(decoding: try first.payload(), as: UTF8.self)
        #expect(text.contains("\"type\":\"trust.notify\"") && text.contains("\"chat\":\"573000000001@c.us\""))
        #expect(throws: WorkNotifyError.badPhone) {
            try WorkNotifyTrust.make(phone: "abc", summary: true, device: "mac-test", keyID: signer.keyID)
        }

        let second = try WorkNotifyTrust.make(phone: "+57 300 000 0002", summary: false, device: "mac-test",
                                              keyID: signer.keyID, now: at(10))
        let unsigned = WorkEvent(ts: at(20), task: second.id, kind: .policySet, by: mac,
                                 data: ["policy": .string(second.id.string), "type": .string(WorkNotifyTrust.type),
                                        "body": .string(try second.payload().base64EncodedString())])
        var events = [try WorkTrustSigning.event(first, signer: signer, by: mac, now: at(0)),
                      try WorkTrustSigning.event(second, signer: signer, by: mac, now: at(10)), unsigned]
        var policies = WorkTrustFold.notifyPolicies(from: events)
        #expect(policies.map(\.id) == [first.id, second.id])
        #expect(WorkTrustFold.activeNotify(policies)?.id == second.id)

        events.append(WorkTrustSigning.removal(second, by: mac, now: at(30)))
        policies = WorkTrustFold.notifyPolicies(from: events)
        #expect(WorkTrustFold.activeNotify(policies)?.id == first.id)
        events.append(WorkTrustSigning.removal(first, by: mac, now: at(31)))
        #expect(WorkTrustFold.activeNotify(WorkTrustFold.notifyPolicies(from: events)) == nil)
    }

    @Test("La prueba se lee de la última línea del central")
    func testLine() throws {
        try OfficeNotifyCommand.checkTest("algo\nARGOS_OFFICE_NOTIFY_TEST ok\n")
        #expect(throws: WorkNotifyError.noPolicy) { try OfficeNotifyCommand.checkTest("ARGOS_OFFICE_NOTIFY_TEST none") }
        #expect(throws: WorkNotifyError.sendFailed) { try OfficeNotifyCommand.checkTest("ARGOS_OFFICE_NOTIFY_TEST failed") }
        #expect(throws: WorkNotifyError.officeOutdated) { try OfficeNotifyCommand.checkTest("uso: argos-office-fetch …") }
    }

    @Test("Guardar confirma con el dueño, registra la clave para los avisos y cambia la política; la prueba espera a entregar")
    func model() async throws {
        let signer = WorkSoftwareSigner.generate()
        let store = WorkLogStore(actor: mac, fileURL: nil)
        let office = FakeNotifyOffice(keyLine: "ARGOS_WORK_KEY_READY \(signer.keyID) 1",
                                      testOutput: "ARGOS_OFFICE_NOTIFY_TEST ok\n")
        var asked: [String] = []
        let refused = WorkNotifyModel(store: store, office: office, signer: { signer },
                                      confirmOwner: { (reason: String) async -> Bool in asked.append(reason); return false })
        #expect(refused.phone.isEmpty && refused.summary && !refused.canSave && !refused.canTest)
        refused.phone = "+57 300 000 0001"
        #expect(refused.chat == "573000000001@c.us" && refused.canSave)
        #expect(await refused.save() == false)
        #expect(refused.error == WorkTaskTrustError.unconfirmed.errorDescription)
        #expect(asked == ["Enviar los avisos de la oficina a +573000000001"])
        #expect(await office.inputs.isEmpty)

        let model = WorkNotifyModel(store: store, office: office, signer: { signer }, confirmOwner: { _ in true },
                                    deliveryWait: .milliseconds(200))
        model.phone = "57 300"
        #expect(!model.canSave)
        model.phone = "+57 300 000 0001"
        #expect(await model.save(now: at(1)))
        let script = String(decoding: try #require(await office.inputs.first), as: UTF8.self)
        #expect(script.contains("\(signer.keyID).pem") && script.contains("'^def cmd_notify'"))
        let first = try #require(store.notifyTrust)
        #expect(first.chat == "573000000001@c.us" && first.summary)
        #expect(!model.hasChanges)

        // Sin servidor que confirme lo anotado, la prueba no sale.
        await model.sendTest()
        #expect(model.error == WorkNotifyError.notDelivered.errorDescription && !model.testSent)

        model.summary = false
        #expect(model.hasChanges && !model.canTest)
        #expect(await model.save(now: at(2)))
        let second = try #require(store.notifyTrust)
        #expect(second.id != first.id && !second.summary)
        #expect(store.notifyPolicies.first { $0.id == first.id }?.removed == true)

        let outdated = WorkNotifyModel(store: store, office: FakeNotifyOffice(keyLine: "ARGOS_WORK_KEY_READY \(signer.keyID) 0",
                                                                              testOutput: ""),
                                       signer: { signer }, confirmOwner: { _ in true })
        outdated.phone = "+57 300 000 0009"
        #expect(await outdated.save(now: at(3)) == false)
        #expect(outdated.error == WorkNotifyError.officeOutdated.errorDescription)
        #expect(store.notifyTrust?.id == second.id)

        let offline = WorkNotifyModel(store: store, office: nil, signer: { signer }, confirmOwner: { _ in true })
        #expect(!offline.hasOffice && !offline.canSave && !offline.canTest)

        model.turnOff(now: at(4))
        #expect(store.notifyTrust == nil && model.phone.isEmpty)
    }

    @Test("Con todo entregado, la prueba pide al central el mensaje y dice si llegó")
    func modelTest() async throws {
        let signer = WorkSoftwareSigner.generate()
        let policy = try WorkNotifyTrust.make(phone: "+57 300 000 0001", summary: true, device: "mac-test",
                                              keyID: signer.keyID, now: at(0))
        let store = WorkLogStore(actor: mac, fileURL: nil)
        store.record([try WorkTrustSigning.event(policy, signer: signer, by: mac, now: at(0))])
        // Un servidor de verdad (argos-work en un HOME temporal) confirma lo anotado.
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        #expect(try LocalShell.run(WorkScript.installCommand, home: home).exitCode == 0)
        await store.absorb(status: nil, serverID: UUID(), client: WorkLogClient(transport: LocalWorkTransport(home: home)))
        #expect(store.unsentCount == 0)
        let office = FakeNotifyOffice(keyLine: "", testOutput: "ARGOS_OFFICE_NOTIFY_TEST ok\n")
        let model = WorkNotifyModel(store: store, office: office, signer: { signer }, confirmOwner: { _ in true })
        #expect(model.phone == "+573000000001" && model.canTest)
        await model.sendTest()
        #expect(model.testSent && model.error == nil)
        #expect(await office.commands == [OfficeNotifyCommand.test])

        let failing = WorkNotifyModel(store: store, office: FakeNotifyOffice(keyLine: "", testOutput: "ARGOS_OFFICE_NOTIFY_TEST failed\n"),
                                      signer: { signer }, confirmOwner: { _ in true })
        await failing.sendTest()
        #expect(!failing.testSent && failing.error == WorkNotifyError.sendFailed.errorDescription)
    }
}

/// El servidor que lee WhatsApp, simulado: contesta al registro de la clave y a la prueba.
private actor FakeNotifyOffice: WorkTransport {
    let keyLine: String
    let testOutput: String
    private(set) var inputs: [Data] = []
    private(set) var commands: [String] = []

    init(keyLine: String, testOutput: String) {
        self.keyLine = keyLine
        self.testOutput = testOutput
    }

    func runWorkCommand(_ command: String) async throws -> WorkCommandOutput {
        commands.append(command)
        return WorkCommandOutput(stdout: testOutput, stderr: "", exitCode: 0)
    }

    func runWorkCommand(_ command: String, input: Data) async throws -> String {
        commands.append(command)
        inputs.append(input)
        return keyLine
    }
}
