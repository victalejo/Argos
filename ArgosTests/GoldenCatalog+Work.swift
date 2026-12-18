//
//  GoldenCatalog+Work.swift
//  ArgosTests
//
//  Goldens del log de trabajo de Argos 3.0 (nodo y central) y de la oficina. Android no lo porta: es una
//  función nueva de Mac e iPhone/iPad (`GoldenParityTests.pendingAndroidPort`).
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
            "office-reply-script": OfficeReplyScript.source,
            "office-reply-prompt": OfficeCommunication.prompt,
            "office-reply-schema": OfficeCommunication.schema,
        ]
    }
}
