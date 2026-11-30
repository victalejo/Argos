//
//  GoldenCatalog+Vault.swift
//  ArgosTests
//
//  Goldens de la bóveda: el script `argos-secret`, los comandos de la app, los formatos de
//  meta y de valor (cifrado con clave y sal fijas: Kotlin debe producir los MISMOS bytes) y
//  lo que viaja por stdin. Android los comprueba en `VaultTest.kt` con estas MISMAS entradas.
//

import Foundation
@testable import Argos

extension GoldenCatalog {

    static func vault() throws -> [String: String] {
        let keys = VaultKeys(master: VaultTestData.master)
        let meta = VaultSecretMeta(scope: .projects(["~/proyectos/tienda", "/srv/a b"]), requiresApproval: true,
                                   createdBy: "user", createdAt: 1_800_000_000, updatedAt: 1_800_000_060,
                                   description: "BD de producción")
        let value = try VaultCrypto.sealValue(Data("p@ss 'ñ'\n$(id)".utf8), keys: keys,
                                              salt: Data([1, 2, 3, 4, 5, 6, 7, 8]))
        return [
            "vault-script": VaultScript.source,
            "vault-keys": "enc=\(keys.encryptionPassword)\nmac=\(keys.macKey.hexString)\nkeyid=\(keys.keyID)\n",
            "vault-value": value,
            "vault-meta": meta.serialized(),
            "vault-meta-global": VaultSecretMeta(scope: .global, createdAt: 5).serialized(),
            "vault-unlock-payload": String(decoding: VaultCrypto.unlockPayload(keys: keys, expiresAt: 1_800_028_800), as: UTF8.self),
            "vault-store-input": String(decoding: VaultCommands.storeInput(meta: meta, valueFile: value), as: UTF8.self),
            "vault-status": VaultCommands.status(),
            "vault-unlock": VaultCommands.unlock(),
            "vault-lock": VaultCommands.lock(),
            "vault-dump": VaultCommands.dump(),
            "vault-audit": VaultCommands.audit(limit: 200),
            "vault-store-new": VaultCommands.store(name: "DB_PASS", isNew: true),
            "vault-store": VaultCommands.store(name: "DB_PASS", isNew: false),
            "vault-delete": VaultCommands.delete(name: "DB_PASS"),
            "vault-grant": VaultCommands.grant(name: "DB_PASS", expiresAt: 1_800_000_600, uses: .once,
                                               signature: VaultCrypto.grantSignature(keys: keys, name: "DB_PASS",
                                                                                      expiresAt: 1_800_000_600, uses: .once),
                                               requestID: "DB_PASS.123456"),
            "vault-grant-time": VaultCommands.grant(name: "DB_PASS", expiresAt: 1_800_003_600, uses: .time,
                                                    signature: VaultCrypto.grantSignature(keys: keys, name: "DB_PASS",
                                                                                           expiresAt: 1_800_003_600, uses: .time),
                                                    requestID: nil),
            "vault-deny": VaultCommands.deny(requestID: "DB_PASS.123456"),
            "vault-poll": VaultCommands.pollCommand,
            "vault-hook-pretooluse": VaultHookInstaller.command("hook"),
            "vault-hook-sessionstart": VaultHookInstaller.command("context"),
            "hooks-with-vault": try ClaudeHookInstaller.serialize(VaultHookInstaller.installing(into: ClaudeHookInstaller.installing(into: [:]))),
        ]
    }
}
