//
//  GoldenCatalog+Vault.swift
//  ArgosTests
//
//  Goldens de la bóveda: el script `argos-secret`, los comandos de la app, los formatos de
//  meta y de valor (cifrado con clave y sal fijas: Kotlin debe producir los MISMOS bytes) y
//  lo que viaja por stdin. Android aún no los porta (`GoldenParityTests.pendingAndroidPort`).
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
        ]
    }
}
