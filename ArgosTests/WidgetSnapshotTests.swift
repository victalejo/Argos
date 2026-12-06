//
//  WidgetSnapshotTests.swift
//  ArgosTests
//
//  Widgets y Live Activity: qué se deja para la extensión y cómo se resume.
//

import Foundation
import Testing
@testable import Argos

@Suite("Widgets: estado compartido")
struct WidgetSnapshotTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    let web = Project(name: "Web", path: "/srv/web")
    let api = Project(name: "Api", group: "tienda", path: "/srv/api")

    func pane(_ id: String, _ session: String, _ activity: ClaudeActivity) -> ClaudePaneActivity {
        ClaudePaneActivity(paneID: id, session: session, window: 0, activity: activity, isQuiet: false)
    }

    func build(hides: Bool = false, ci: [WidgetSnapshot.Entry] = [], new: [WidgetSnapshot.Entry] = []) -> WidgetSnapshot {
        let claude = ClaudeActivitySnapshot(panes: [
            pane("%1", "Web", .working), pane("%2", "tienda/Api", .waiting), pane("%3", "Web", .working),
            pane("%4", "otra", .done), pane("%5", "suelta", .working),
        ])
        return WidgetSnapshotBuilder.make(
            servers: [.init(name: "dev", projects: [web, api], claude: claude)],
            previousCI: ci, newCI: new, hidesNames: hides, now: Self.now
        )
    }

    @Test("Una entrada por proyecto y estado; lo que te necesita va primero; lo terminado no sale")
    func entries() {
        let snapshot = build()
        #expect(snapshot.entries.map(\.kind) == [.needsYou, .running, .running])
        #expect(snapshot.needsYou.map(\.project) == ["Api"])
        #expect(Set(snapshot.running.map(\.project)) == ["Web", "suelta"])
        #expect(snapshot.entries.allSatisfy { $0.server == "dev" })
    }

    @Test("Con nombres ocultos no sale ningún nombre y se cuentan los paneles")
    func hidden() {
        let snapshot = build(hides: true, new: [.init(kind: .ciFailed, project: "app", server: "dev")])
        #expect(snapshot.hidesNames && snapshot.entries.allSatisfy { $0.project.isEmpty && $0.server.isEmpty })
        #expect(snapshot.running.count == 3 && snapshot.needsYou.count == 1)
        #expect(AgentActivityState(snapshot: snapshot)?.headline == nil)
    }

    @Test("El CI más reciente de cada proyecto manda y se recuerdan pocos")
    func ci() {
        let old = (0..<6).map { WidgetSnapshot.Entry(kind: .ciPassed, project: "p\($0)", server: "dev") }
        let snapshot = build(ci: old, new: [.init(kind: .ciFailed, project: "p0", server: "dev")])
        #expect(snapshot.ci.count == WidgetSnapshot.maxCIEntries)
        #expect(snapshot.ci.first == .init(kind: .ciFailed, project: "p0", server: "dev"))
        #expect(snapshot.ci.filter { $0.project == "p0" }.count == 1)
    }

    @Test("Los nombres del servidor se limpian: una línea y con tope")
    func sanitizes() {
        let evil = Project(name: "a\nb" + String(repeating: "x", count: 200), path: "/srv/e")
        let claude = ClaudeActivitySnapshot(panes: [pane("%1", evil.sessionName, .waiting)])
        let snapshot = WidgetSnapshotBuilder.make(servers: [.init(name: "s", projects: [evil], claude: claude)], previousCI: [], hidesNames: false)
        #expect(!snapshot.entries[0].project.contains("\n") && snapshot.entries[0].project.count <= 60)
    }

    @Test("Se guarda y se lee tal cual; un archivo roto o ausente da el estado vacío")
    func store() throws {
        let dir = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(dir) }
        let store = WidgetSnapshotStore(url: dir.appendingPathComponent("w.json"))
        #expect(store.read() == .empty)
        let snapshot = build()
        #expect(store.write(snapshot) && store.read() == snapshot)
        try Data("{roto".utf8).write(to: store.url)
        #expect(store.read() == .empty)
        #expect(!WidgetSnapshotStore(url: dir.appendingPathComponent("no/existe/w.json")).write(snapshot))
    }

    @Test("Un dato viejo se marca sin actualizar")
    func staleness() {
        let snapshot = build()
        #expect(!snapshot.isStale(now: Self.now.addingTimeInterval(60)))
        #expect(snapshot.isStale(now: Self.now.addingTimeInterval(WidgetSnapshot.staleAfter + 1)))
        #expect(WidgetSnapshot.empty.isStale(now: Self.now))
    }

    @Test("La Live Activity resume lo que hay y termina cuando no hay nada")
    func liveActivityState() {
        let state = AgentActivityState(snapshot: build(new: [.init(kind: .ciFailed, project: "app", server: "dev")]))
        #expect(state == AgentActivityState(running: 2, needsYou: 1, headline: "Api", ciFailed: 1))
        let quiet = WidgetSnapshot(updatedAt: Self.now, hidesNames: false, entries: [.init(kind: .ciPassed, project: "x", server: "s")])
        #expect(AgentActivityState(snapshot: quiet) == nil)
        #expect(AgentActivityState(snapshot: .empty) == nil)
    }
}
