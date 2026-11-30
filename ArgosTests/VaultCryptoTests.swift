//
//  VaultCryptoTests.swift
//  ArgosTests
//
//  Cripto y formatos de la bóveda: compatibilidad real con `openssl` (lo que cifra la app
//  lo descifra el servidor y al revés), integridad, frase maestra y conservación de lo
//  desconocido en `vault.json` y en la meta.
//

import Foundation
import Testing
@testable import Argos

@Suite("Bóveda: cripto y formatos")
struct VaultCryptoTests {

    let keys = VaultKeys(master: VaultTestData.master)

    @Test func lasClavesDerivadasSonEstablesYDistintas() {
        #expect(keys.encryptionPassword.count == 64)
        #expect(keys.encryptionPassword.allSatisfy { $0.isHexDigit })
        #expect(keys.macKey.count == 32)
        #expect(keys.keyID.count == 16)
        #expect(keys == VaultKeys(master: VaultTestData.master))
        let other = VaultKeys(master: Data(repeating: 9, count: 32))
        #expect(other.keyID != keys.keyID)
        #expect(other.encryptionPassword != keys.encryptionPassword)
        let pads = keys.macPads
        #expect(pads.inner.count == 64 && pads.outer.count == 64)
        #expect(pads.inner[40] == 0x36 && pads.outer[40] == 0x5c, "la clave se rellena con ceros")
    }

    @Test func cifrarYDescifrarConservaLosBytes() throws {
        let value = Data("contraseña 'con' \"comillas\"\n$(rm -rf ~)\nfin\n".utf8)
        let file = try VaultCrypto.sealValue(value, keys: keys)
        #expect(file.hasPrefix("argos-vault-value 1\nkeyid=\(keys.keyID)\nmac="))
        #expect(file.split(separator: "\n").count == 4)
        #expect(try VaultCrypto.openValue(file, keys: keys) == value)
        #expect(try VaultCrypto.openValue(try VaultCrypto.sealValue(Data(), keys: keys), keys: keys) == Data())
    }

    @Test func otraClaveOUnCambioSeDetectan() throws {
        let file = try VaultCrypto.sealValue(Data("secreto".utf8), keys: keys)
        let other = VaultKeys(master: Data(repeating: 1, count: 32))
        #expect(throws: VaultCryptoError.wrongKey) { try VaultCrypto.openValue(file, keys: other) }

        var lines = file.split(separator: "\n").map(String.init)
        var bytes = [UInt8](Data(base64Encoded: lines[3])!)
        bytes[bytes.count - 1] ^= 1
        lines[3] = Data(bytes).base64EncodedString()
        #expect(throws: VaultCryptoError.integrity) { try VaultCrypto.openValue(lines.joined(separator: "\n"), keys: keys) }
        #expect(throws: VaultCryptoError.malformedValue) { try VaultCrypto.openValue("basura", keys: keys) }
    }

    @Test func openSSLDescifraLoQueCifraLaApp() throws {
        let value = Data("p@ss w0rd ñ\n".utf8)
        let file = try VaultCrypto.sealValue(value, keys: keys)
        let dir = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(dir) }
        try (keys.encryptionPassword + "\n").write(to: dir.appendingPathComponent("key"), atomically: true, encoding: .utf8)
        let b64 = String(file.split(separator: "\n")[3])
        let result = try LocalShell.run(
            "printf '%s' \(ShellQuoting.singleQuoted(b64)) | openssl base64 -d -A > ct && "
                + "openssl enc -d -aes-256-cbc -pbkdf2 -iter 10000 -md sha256 -pass file:key -in ct",
            home: dir
        )
        #expect(result.exitCode == 0, "\(result.stderr)")
        #expect(result.stdout == "p@ss w0rd ñ\n")
    }

    @Test func elPayloadDeDesbloqueoLlevaLasClavesDeTrabajo() {
        let text = String(decoding: VaultCrypto.unlockPayload(keys: keys, expiresAt: 1_800_000_000), as: UTF8.self)
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.first == "key=\(keys.encryptionPassword)")
        #expect(lines.contains("keyid=\(keys.keyID)"))
        #expect(lines.contains("expires=1800000000"))
        #expect(lines.last == "end")
        #expect(!text.contains(VaultTestData.master.base64EncodedString()), "la clave maestra no viaja")
    }

    // MARK: - Frase maestra y vault.json

    @Test func laFraseMaestraDesbloqueaYUnaIncorrectaNo() throws {
        let (header, master) = try VaultHeader.create(passphrase: VaultTestData.passphrase, createdAt: 1_800_000_000,
                                                      iterations: VaultTestData.fastIterations)
        #expect(header.keyID == VaultKeys(master: master).keyID)
        #expect(try header.unlock(passphrase: VaultTestData.passphrase) == master)
        #expect(try header.unlock(passphrase: "otra frase cualquiera") == nil)
        // Unicode normalizado: «é» compuesta o descompuesta es la misma frase.
        let (accented, accentedMaster) = try VaultHeader.create(passphrase: "caf\u{E9} con leche!", createdAt: 0,
                                                                iterations: VaultTestData.fastIterations)
        #expect(try accented.unlock(passphrase: "cafe\u{301} con leche!") == accentedMaster)
    }

    @Test func cambiarLaFraseConservaLaClaveYLoDesconocido() throws {
        let (header, master) = try VaultHeader.create(passphrase: VaultTestData.passphrase, createdAt: 5,
                                                      iterations: VaultTestData.fastIterations)
        var text = try header.serialized()
        text = text.replacingOccurrences(of: "\"createdAt\"", with: "\"futuro\" : {\"x\" : [1, true]},\n  \"createdAt\"")
        let parsed = try #require(try VaultHeader.parse(text))
        #expect(parsed.extra["futuro"] == .object(["x": .array([.int(1), .bool(true)])]))
        let changed = try parsed.changingPassphrase(master: master, to: "nueva frase maestra larga")
        let reparsed = try #require(try VaultHeader.parse(try changed.serialized()))
        #expect(reparsed.extra["futuro"] != nil)
        #expect(reparsed.keyID == header.keyID)
        #expect(reparsed.createdAt == 5)
        #expect(try reparsed.unlock(passphrase: "nueva frase maestra larga") == master)
        #expect(try reparsed.unlock(passphrase: VaultTestData.passphrase) == nil)
    }

    @Test func cabecerasVaciasDañadasONuevas() throws {
        #expect(try VaultHeader.parse("") == nil)
        #expect(try VaultHeader.parse("  \n") == nil)
        #expect(throws: VaultError.corruptHeader) { try VaultHeader.parse("{") }
        #expect(throws: VaultError.corruptHeader) { try VaultHeader.parse(#"{"format":"otro","version":1}"#) }
        #expect(throws: VaultError.newerFormat) { try VaultHeader.parse(#"{"format":"argos-vault","version":2}"#) }
    }

    // MARK: - Meta, nombres y salidas del script

    @Test func laMetaSeLeeYEscribeConservandoLoDesconocido() {
        let text = "# argos-vault-meta 1\nscope=project\nproject=~/app\nproject=/srv/otra app\napproval=1\n"
            + "created_by=cli\ncreated_at=10\nupdated_at=20\ndescription=BD de producción\nfuturo=sí\n"
        let meta = VaultSecretMeta.parse(text)
        #expect(meta.scope == .projects(["~/app", "/srv/otra app"]))
        #expect(meta.requiresApproval)
        #expect(meta.createdBy == "cli")
        #expect(meta.createdAt == 10 && meta.updatedAt == 20)
        #expect(meta.description == "BD de producción")
        #expect(meta.unknownLines == ["futuro=sí"])
        #expect(meta.serialized() == text)
        #expect(VaultSecretMeta.parse("scope=global\n").scope == .global)
    }

    @Test func soloSeEscribenMetasValidas() {
        #expect(VaultSecretMeta(scope: .global, createdAt: 0).isWritable)
        #expect(!VaultSecretMeta(scope: .projects([]), createdAt: 0).isWritable)
        #expect(!VaultSecretMeta(scope: .projects([""]), createdAt: 0).isWritable)
        #expect(!VaultSecretMeta(scope: .projects(["/a\nscope=global"]), createdAt: 0).isWritable)
        #expect(!VaultSecretMeta(scope: .global, createdAt: 0, description: "a\nb").isWritable)
    }

    @Test(arguments: [("DB_PASS", true), ("a", true), ("Stripe_live_2", true), ("_x", false), ("1abc", false),
                      ("con-guion", false), ("ñandu", false), ("", false), ("a b", false), (String(repeating: "a", count: 65), false)])
    func nombres(name: String, valid: Bool) {
        #expect(VaultSecretName.isValid(name) == valid)
    }

    @Test func dumpCompletoOCortado() {
        let output = "@@ B\nscope=global\n@@ A\nscope=project\nproject=/x\n@@ mal-nombre\nscope=global\n@@end\n"
        let secrets = VaultSecretSummary.parseDump(output)
        #expect(secrets?.map(\.name) == ["A", "B"])
        #expect(secrets?.first?.meta.scope == .projects(["/x"]))
        #expect(VaultSecretSummary.parseDump("@@end\n") == [])
        #expect(VaultSecretSummary.parseDump("@@ A\nscope=global\n") == nil, "sin @@end está cortado")
    }

    @Test func estadoYAuditoria() {
        #expect(VaultLockState.parse("ARGOS_VAULT_LOCKED\n") == .locked)
        #expect(VaultLockState.parse("ruido del perfil\nARGOS_VAULT_UNLOCKED 1800000000 0123456789abcdef\n")
                == .unlocked(expiresAt: 1_800_000_000, keyID: "0123456789abcdef"))
        #expect(VaultLockState.parse("nada") == nil)
        let entries = VaultAuditEntry.parse("10\texec\tDB\tok\t/srv/app\nbasura\n11\twrite\tX\tdenied\t/a\tb\n")
        #expect(entries == [
            VaultAuditEntry(timestamp: 10, action: "exec", name: "DB", result: "ok", directory: "/srv/app"),
            VaultAuditEntry(timestamp: 11, action: "write", name: "X", result: "denied", directory: "/a\tb"),
        ])
    }

    @Test func losComandosNoLlevanValoresYEntrecomillanArgumentos() {
        let store = VaultCommands.store(name: "DB", isNew: true)
        #expect(store.hasSuffix(" argos-secret store 'DB' '--new' 2>&1"))
        #expect(VaultCommands.audit(limit: 0).hasSuffix(" argos-secret audit '1'"))
        let input = String(decoding: VaultCommands.storeInput(meta: VaultSecretMeta(scope: .global, createdAt: 1),
                                                              valueFile: "argos-vault-value 1\nk\nm\nb64"), as: UTF8.self)
        #expect(input.hasSuffix("--\nargos-vault-value 1\nk\nm\nb64\nend\n"))
        #expect(VaultCommands.store(name: "X", isNew: true).utf8.count < RemoteCommandLimit.maxCommandBytes)
    }
}
