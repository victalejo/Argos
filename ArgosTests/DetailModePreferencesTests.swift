//
//  DetailModePreferencesTests.swift
//  ArgosTests
//
//  Con qué pestaña se abre un proyecto: la del proyecto, la de Ajustes, la última usada y
//  la vuelta al terminal cuando el servidor no tiene Claude listo.
//

import Testing
import Foundation
@testable import Argos

@Suite("Pestaña al abrir un proyecto")
struct DetailModePreferencesTests {

    private let defaults: UserDefaults
    private let serverID = UUID()

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "argos-tests-\(UUID())"))
    }

    private let projectID = UUID()

    private func initial(
        _ session: String = "api", server: UUID? = nil, project: UUID? = nil, unavailable: Bool = false
    ) -> DetailMode {
        DetailModePreferences.initialMode(
            serverID: server ?? serverID, sessionName: session, projectID: project,
            claudeUnavailable: unavailable, defaults: defaults
        )
    }

    private func choose(_ choice: DetailModeOnOpen?, server: UUID? = nil) {
        DetailModePreferences.setProjectChoice(choice, serverID: server ?? serverID, projectID: projectID, defaults: defaults)
    }

    private func record(_ mode: DetailMode, _ session: String = "api", server: UUID? = nil) {
        DetailModePreferences.recordLastUsed(mode, serverID: server ?? serverID, sessionName: session, defaults: defaults)
    }

    @Test func sinNadaGuardadoAbreElTerminal() {
        #expect(DetailModePreferences.onOpen(defaults: defaults) == .lastUsed)
        #expect(initial() == .terminal)
    }

    @Test func recuerdaLaUltimaPestanaDeCadaProyecto() {
        record(.agent)
        record(.files, "web")
        #expect(initial() == .agent)
        #expect(initial("web") == .files)
        #expect(initial("otro") == .terminal)
        #expect(initial(server: UUID()) == .terminal)
    }

    @Test func todosLosModosSobrevivenAlGuardado() {
        for mode in [DetailMode.terminal, .files, .changes, .agent] {
            record(mode)
            #expect(initial() == mode)
        }
    }

    @Test func elAjusteFijoMandaSobreLaUltimaUsada() {
        record(.files)
        defaults.set(DetailModeOnOpen.agent.rawValue, forKey: DetailModePreferences.onOpenKey)
        #expect(initial() == .agent)
        defaults.set(DetailModeOnOpen.terminal.rawValue, forKey: DetailModePreferences.onOpenKey)
        #expect(initial() == .terminal)
    }

    @Test func sinClaudeListoElAgenteCedeAlTerminal() {
        record(.agent)
        #expect(initial(unavailable: true) == .terminal)
        defaults.set(DetailModeOnOpen.agent.rawValue, forKey: DetailModePreferences.onOpenKey)
        #expect(initial(unavailable: true) == .terminal)
        record(.files)
        defaults.set(DetailModeOnOpen.lastUsed.rawValue, forKey: DetailModePreferences.onOpenKey)
        #expect(initial(unavailable: true) == .files)
    }

    @Test func valoresDesconocidosNoRompenNada() {
        defaults.set("pestañaFutura", forKey: DetailModePreferences.onOpenKey)
        #expect(DetailModePreferences.onOpen(defaults: defaults) == .lastUsed)
        let key = DetailModePreferences.projectKey(serverID: serverID, sessionName: "api")
        defaults.set([key: "pestañaFutura"], forKey: DetailModePreferences.lastUsedKey)
        #expect(initial() == .terminal)
    }

    @Test func nombresDeSesionConPuntosYDosPuntos() {
        record(.changes, "mi.app:v2")
        #expect(initial("mi.app:v2") == .changes)
        #expect(initial("mi.app") == .terminal)
    }

    @Test func olvidarUnServidorSoloBorraSusProyectos() {
        let other = UUID()
        record(.agent)
        record(.files, server: other)
        DetailModePreferences.forget(serverID: serverID, defaults: defaults)
        #expect(initial() == .terminal)
        #expect(initial(server: other) == .files)
    }

    // MARK: - Elección del proyecto

    @Test func laEleccionDelProyectoMandaSobreAjustes() {
        record(.agent)
        defaults.set(DetailModeOnOpen.terminal.rawValue, forKey: DetailModePreferences.onOpenKey)
        choose(.changes)
        #expect(initial(project: projectID) == .changes)
        #expect(initial() == .terminal)                    // sesión suelta: sigue Ajustes
        #expect(initial(project: UUID()) == .terminal)     // otro proyecto: sigue Ajustes
    }

    @Test func elProyectoPuedePedirLaUltimaUsada() {
        defaults.set(DetailModeOnOpen.terminal.rawValue, forKey: DetailModePreferences.onOpenKey)
        choose(.lastUsed)
        #expect(initial(project: projectID) == .terminal)
        record(.files)
        #expect(initial(project: projectID) == .files)
    }

    @Test func cadaOpcionDelProyectoAbreSuPestana() {
        let expected: [DetailModeOnOpen: DetailMode] = [
            .terminal: .terminal, .files: .files, .changes: .changes, .agent: .agent,
        ]
        for (choice, mode) in expected {
            choose(choice)
            #expect(DetailModePreferences.projectChoice(serverID: serverID, projectID: projectID, defaults: defaults) == choice)
            #expect(initial(project: projectID) == mode)
        }
    }

    @Test func quitarLaEleccionVuelveAAjustes() {
        choose(.agent)
        choose(nil)
        #expect(DetailModePreferences.projectChoice(serverID: serverID, projectID: projectID, defaults: defaults) == nil)
        #expect(initial(project: projectID) == .terminal)
    }

    @Test func elAgenteDelProyectoCedeSinClaudeListo() {
        choose(.agent)
        #expect(initial(project: projectID, unavailable: true) == .terminal)
    }

    @Test func unaEleccionDesconocidaSigueAjustes() {
        defaults.set(DetailModeOnOpen.files.rawValue, forKey: DetailModePreferences.onOpenKey)
        let key = DetailModePreferences.projectChoiceKey(serverID: serverID, projectID: projectID)
        defaults.set([key: "pestañaFutura"], forKey: DetailModePreferences.projectChoicesKey)
        #expect(initial(project: projectID) == .files)
    }

    @Test func olvidarElServidorBorraTambienLasEleccionesDeSusProyectos() {
        let other = UUID()
        choose(.agent)
        choose(.files, server: other)
        DetailModePreferences.forget(serverID: serverID, defaults: defaults)
        #expect(DetailModePreferences.projectChoice(serverID: serverID, projectID: projectID, defaults: defaults) == nil)
        #expect(DetailModePreferences.projectChoice(serverID: other, projectID: projectID, defaults: defaults) == .files)
    }
}
