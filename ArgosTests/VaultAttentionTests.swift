//
//  VaultAttentionTests.swift
//  ArgosTests
//
//  Las solicitudes de aprobación de la bóveda en el sondeo y en la bandeja «Te necesita».
//

import Foundation
import Testing
@testable import Argos

@Suite("Bóveda: sondeo y bandeja")
struct VaultAttentionTests {

    @Test func laSeccionDelSondeoLasTrae() {
        let output = "@@argos-poll:vault\nDB.1\tDB\texec\t5\t/srv/app\n@@argos-poll:end\n"
        let parsed = WorkspacePollCommand.parse(output, requested: [.vault])
        #expect(parsed.vaultRequests?.map(\.name) == ["DB"])
        #expect(WorkspacePollCommand.parse("@@argos-poll:vault\nDB.1\tDB\texec\t5\t/a\n", requested: [.vault]).vaultRequests == nil,
                "cortada a medias no cuenta")
        #expect(WorkspacePollCommand.script(for: [.vault]).contains(".config/argos/vault/requests"))
    }

    @Test func laBandejaLaMuestraConSuProyecto() {
        let server = UUID()
        let request = VaultApprovalRequest(id: "DB.1", name: "DB", action: "exec", createdAt: 1, directory: "/home/u/proyectos/web/src")
        let items = AttentionList.build(inbox: AttentionInbox(), servers: [], vault: [.init(serverID: server, request: request)])
        let item = items.first
        #expect(item?.kind == .secretApproval)
        #expect(item?.needsResponse == true)
        #expect(item?.title == "src", "sin proyectos conocidos, la carpeta")
        #expect(item?.destination == .vaultApproval(serverID: server, request: request))
    }

    @Test func elProyectoMasConcretoDaElTitulo() {
        let server = UUID()
        let request = VaultApprovalRequest(id: "DB.1", name: "DB", action: "pipe", createdAt: 1, directory: "/home/u/proyectos/web/api")
        let projects = [
            Project(name: "Todo", path: "/home/u/proyectos"),
            Project(name: "API", path: "/home/u/proyectos/web/api"),
        ]
        let items = AttentionList.build(
            inbox: AttentionInbox(),
            servers: [.init(serverID: server, claude: ClaudeActivitySnapshot(listPanesOutput: ""), projects: projects)],
            vault: [.init(serverID: server, request: request)]
        )
        #expect(items.first?.title == "API")
        #expect(items.first?.detail.contains("DB") == true)
    }
}
