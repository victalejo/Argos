//
//  ClaudeBudgetOverviewTests.swift
//  ArgosTests
//
//  Resumen de presupuestos de la hoja «Consumo de Claude»: el comando real con un HOME
//  temporal (solo claves válidas, con su bloqueo), el parseo y las filas del modelo.
//

import Foundation
import Testing
@testable import Argos

@Suite("Presupuestos: resumen del servidor")
struct ClaudeBudgetOverviewTests {

    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("El parseo separa lo común de cada proyecto y descarta claves raras y sin tope")
    func parsesSections() {
        let output = """
            @@dispatcher
            budget
            @@clock
            now 1800000000
            daystart 1799971200
            @@limits
            now 1800000000
            1799999990
            {"rate_limits":{"five_hour":{"used_percentage":40,"resets_at":1800007200}}}

            @@ledger
            \(BudgetLedger.line(now.addingTimeInterval(-3600), project: "app", usd: 3))
            \(BudgetLedger.line(now.addingTimeInterval(-3600), project: "web", usd: 1))
            @@budget app
            v=1
            window_pct=20

            blocked app v=1 kind=window used=30.00 cap=20 until=1800007200 since=1800000000
            @@budget web
            v=1
            daily_usd=5.00

            @@budget vacio
            v=1

            @@budget ../malo
            v=1
            daily_usd=1
            @@budget app
            v=1
            daily_usd=9
            @@end
            """
        let overview = ClaudeBudgetOverview(output: output, localNow: now)
        #expect(overview.shared.dispatcher == .budget)
        #expect(overview.shared.records.count == 2)
        #expect(overview.entries.map(\.projectKey) == ["app", "web"], "sin tope, clave rara o repetida: fuera")
        let app = overview.entries[0]
        #expect(app.budget.windowPercent == 20 && app.block?.kind == .window)
        #expect(overview.evaluation(of: app, now: now).block == .window)
        let web = overview.entries[1]
        #expect(web.block == nil)
        #expect(abs((overview.evaluation(of: web, now: now).daily?.used ?? 0) - 1) < 0.001)
    }

    @Test("El comando real lista solo los presupuestos, con su bloqueo, y no lee copias ni ocultos")
    func realCommand() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let budgets = home.appendingPathComponent(ClaudeBudgetScript.directoryRelativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: budgets, withIntermediateDirectories: true)
        func write(_ text: String, _ name: String) throws {
            try text.write(to: budgets.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write(ClaudeProjectBudget(windowPercent: 20).configText, "-Users-v-app")
        try write("v=1 kind=daily used=6.0000 cap=5.00 until=4102444800 since=1\n", "-Users-v-app.blocked")
        try write(ClaudeProjectBudget(dailyUSD: 3).configText, "web_2")
        try write(ClaudeProjectBudget(dailyUSD: 1).configText, "web_2.argos-backup")
        try write(ClaudeProjectBudget(dailyUSD: 1).configText, ".oculto")

        let output = try LocalShell.run(ClaudeBudgetScript.overviewCommand, home: home).stdout
        let overview = ClaudeBudgetOverview(output: output)
        #expect(overview.entries.map(\.projectKey).sorted() == ["-Users-v-app", "web_2"])
        let app = try #require(overview.entries.first { $0.projectKey == "-Users-v-app" })
        #expect(app.budget.windowPercent == 20 && app.block?.kind == .daily)
        #expect(overview.entries.first { $0.projectKey == "web_2" }?.budget.dailyUSD == 3)
        #expect(overview.shared.dispatcher == .missing)
    }

    @Test("Sin carpeta de presupuestos el comando no falla y no hay filas")
    func emptyServer() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let result = try LocalShell.run(ClaudeBudgetScript.overviewCommand, home: home)
        #expect(ClaudeBudgetOverview(output: result.stdout).entries.isEmpty)
    }

    @Test("Las filas usan el nombre del proyecto y dejan al final los que ya no están")
    @MainActor
    func modelRows() async {
        let mock = MockSSHService()
        mock.budgetOverview = ClaudeBudgetOverview(output: """
            @@budget -srv-zeta
            v=1
            daily_usd=2
            @@budget -srv-borrado
            v=1
            daily_usd=2
            @@budget -srv-alfa
            v=1
            daily_usd=2
            @@end
            """)
        let projects = [Project(name: "Zeta", path: "/srv/zeta"), Project(name: "Alfa", path: "/srv/alfa")]
        let model = ClaudeBudgetOverviewModel(service: mock, projects: projects)
        await model.load(now: now)
        #expect(model.phase == .ready)
        #expect(model.rows.map(\.name) == ["Alfa", "Zeta", ClaudeUsageProjects.fallbackName("-srv-borrado")])
        #expect(model.rows.last?.project == nil)
    }
}
