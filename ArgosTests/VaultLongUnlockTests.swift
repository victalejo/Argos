//
//  VaultLongUnlockTests.swift
//  ArgosTests
//
//  Desbloqueo largo de puesto: la marca «de oficina» de cada secreto (aditiva) y los 30 días,
//  que solo se permiten si todos los secretos de la bóveda son de oficina. Contra el script
//  real de la bóveda.
//

import Foundation
import Testing
@testable import Argos

@Suite("Bóveda: desbloqueo largo de puesto", .serialized)
struct VaultLongUnlockTests {

    typealias Fixture = VaultScriptTests.Fixture

    @Test("La marca de oficina es aditiva: sin ella el formato no cambia")
    func officeMeta() {
        var meta = VaultSecretMeta(scope: .global, createdAt: 5)
        let plain = meta.serialized()
        #expect(!plain.contains("office"))
        #expect(!VaultSecretMeta.parse(plain).isOffice)

        meta.isOffice = true
        let marked = meta.serialized()
        #expect(marked.contains("\noffice=1\n"))
        #expect(VaultSecretMeta.parse(marked) == meta)
        // Una versión que no la entiende la conserva como línea desconocida; ésta la lee.
        #expect(VaultSecretMeta.parse(marked).unknownLines.isEmpty)
        #expect(VaultSecretMeta.parse("scope=global\noffice=0\n").isOffice == false)
    }

    @Test("Solo se permite si todos los secretos son de oficina")
    func eligibility() {
        func secret(_ name: String, office: Bool) -> VaultSecretSummary {
            var meta = VaultSecretMeta(scope: .global, createdAt: 1)
            meta.isOffice = office
            return VaultSecretSummary(name: name, meta: meta)
        }
        #expect(VaultLongUnlock.eligibility([]) == .empty)
        #expect(VaultLongUnlock.eligibility([secret("WAHA", office: true), secret("LLM", office: true)]) == .allowed)
        #expect(VaultLongUnlock.eligibility([secret("WAHA", office: true), secret("DB", office: false), secret("AWS", office: false)])
                == .notOffice(["AWS", "DB"]))
    }

    @Test("La caducidad lejana se muestra con fecha")
    func untilText() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(VaultLongUnlock.untilText(now.addingTimeInterval(3600), now: now).contains("hasta las"))
        #expect(VaultLongUnlock.untilText(now.addingTimeInterval(VaultLongUnlock.duration), now: now).contains("hasta el"))
    }

    @MainActor
    @Test("Con secretos de proyecto se niega; marcados de oficina deja 30 días y los agentes los usan", arguments: ["/bin/sh"])
    func longUnlock(shell: String) async throws {
        let f = try await Fixture(shell: shell)
        let server = UUID()
        let keys = MemoryVaultKeyStore()
        try keys.setMaster(f.master, for: server)
        var presence = true
        let model = VaultSheetModel(serverID: server, transport: f.transport, keyStore: keys, confirmPresence: { _ in presence })
        await model.load()
        await model.openWithDeviceKey()
        await model.lockServer()

        #expect(model.longUnlock == .notOffice(["DB", "TOKEN"]))
        await #expect(throws: VaultError.longUnlockNotAllowed(["DB", "TOKEN"])) { try await f.client.unlockLong(master: f.master) }
        await model.unlockServerLong()
        #expect(!model.isServerUnlocked, "no se abre un mes con secretos de proyecto")
        #expect(model.errorMessage != nil)

        for secret in model.secrets {
            var draft = VaultSecretDraft.editing(secret)
            draft.isOffice = true
            #expect(await model.save(draft))
        }
        #expect(model.secrets.allSatisfy { $0.meta.isOffice })
        #expect(model.longUnlock == .allowed)
        await model.lockServer()

        presence = false
        await model.unlockServerLong()
        #expect(!model.isServerUnlocked, "sin Face ID no hay desbloqueo largo")

        presence = true
        model.errorMessage = nil
        await model.unlockServerLong()
        let until = try #require(model.serverUnlockedUntil, "\(model.errorMessage ?? "")")
        #expect(abs(until.timeIntervalSinceNow - VaultLongUnlock.duration) < 120)
        let used = try f.transport.cli(["exec", "--env", "P=DB", "--", "true"], cwd: f.project)
        #expect(used.exitCode == 0, "\(used.stderr)")
        VaultScriptTests.expectHidden(used)

        // Un secreto nuevo que no es de oficina vuelve a impedir el desbloqueo largo.
        var extra = VaultSecretDraft.new()
        extra.name = "PROYECTO"
        extra.value = "valor-de-proyecto-123"
        #expect(await model.save(extra))
        #expect(model.longUnlock == .notOffice(["PROYECTO"]))
    }
}
