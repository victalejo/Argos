//
//  GoldenCatalog+Work.swift
//  ArgosTests
//
//  Goldens del log de trabajo de Argos 3.0 (nodo y central), de la oficina, de Motores y de las
//  concesiones de la bóveda (fase 6d). Android no lo porta: son funciones nuevas de Mac e
//  iPhone/iPad (`GoldenParityTests.pendingAndroidPort`).
//

import Foundation
@testable import Argos

extension GoldenCatalog {

    static func work() -> [String: String] {
        [
            "work-script": WorkScript.source,
            "work-hub-script": WorkHubScript.source,
            "work-poll": WorkScript.pollCommand,
            "work-list": WorkScript.listCommand(cursor: 42),
            "office-fetch-script": OfficeFetchScript.source,
            "office-round-script": OfficeRoundScript.source,
            "office-reception-prompt": OfficeReception.prompt,
            "office-reception-schema": OfficeReception.schema,
            "office-sources-read": OfficeSourcesClient.readCommand,
            "office-sources-write": OfficeSourcesClient.writeCommand(expected: "1234 56"),
            "office-coord-script": OfficeCoordScript.source,
            "office-coord-dedupe-prompt": OfficeCoordination.dedupePrompt,
            "office-coord-dedupe-schema": OfficeCoordination.dedupeSchema,
            "office-coord-daily-prompt": OfficeCoordination.dailyPrompt,
            "office-coord-followups-prompt": OfficeCoordination.followupsPrompt,
            "office-coord-followups-schema": OfficeCoordination.followupsSchema,
            "office-mail-script": OfficeMailScript.source,
            "office-mail-prompt": OfficeMail.prompt,
            "office-mail-schema": OfficeMail.schema,
            "office-mail-accounts-prompt": OfficeMail.accountsPrompt,
            "office-mail-accounts-schema": OfficeMail.accountsSchema,
            "office-mail-send-prompt": OfficeMail.sendPrompt,
            "office-meet-script": OfficeMeetScript.source,
            "office-meet-list-prompt": OfficeMeet.listPrompt,
            "office-meet-list-schema": OfficeMeet.listSchema,
            "office-meet-read-prompt": OfficeMeet.readPrompt,
            "office-meet-read-schema": OfficeMeet.readSchema,
            "office-meet-accounts-prompt": OfficeMeet.accountsPrompt,
            "office-reply-script": OfficeReplyScript.source,
            "office-reply-prompt": OfficeCommunication.prompt,
            "office-reply-schema": OfficeCommunication.schema,
            "engine-claude-probe": ClaudeEngineProbe.command,
            "engine-claude-test": ClaudeEngineProbe.testCommand,
            "engine-codex-agent": CodexAgentScript.runner,
            "engine-inventory": EngineInventory.command,
            "engine-codex-test": EngineInventory.codexTestCommand,
            "engine-opencode-agent": OpenCodeAgentScript.runner,
            "engine-muse-agent": MuseAgentScript.runner,
            "engine-opencode-test": EngineInventory.openCodeTestCommand,
            "engine-muse-test": EngineInventory.museTestCommand,
            "vault-grants-list": VaultGrants.listCommand,
            "vault-grants-revoke": VaultGrants.revokeCommand(name: "DB_URL") ?? "",
        ]
    }
}
