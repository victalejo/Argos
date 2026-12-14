//
//  TerminalScrollTests.swift
//  ArgosiOSUITests
//
//  Desplazar con el dedo por el historial de tmux en el terminal del iPhone, contra un
//  servidor REAL (el sshd de pruebas del Mac: el simulador comparte su 127.0.0.1). La
//  comprobación de que tmux entró en su historial se hace desde fuera
//  (`tmux display -p '#{pane_in_mode} #{scroll_position}'`); aquí quedan capturas.
//
//  Solo corre con el enlace de alta y la sesión en el entorno del runner:
//    TEST_RUNNER_ARGOS_SCROLL_LINK='argos://add-server?d=…' \
//    TEST_RUNNER_ARGOS_SCROLL_SERVER=local-scroll TEST_RUNNER_ARGOS_SCROLL_SESSION=scroll \
//    xcodebuild test -scheme ArgosiOS -destination 'platform=iOS Simulator,name=…' \
//      -only-testing:ArgosiOSUITests/TerminalScrollTests
//

import XCTest

final class TerminalScrollTests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testDesplazarElHistorialConElDedo() throws {
        let env = ProcessInfo.processInfo.environment
        guard let link = env["ARGOS_SCROLL_LINK"], let server = env["ARGOS_SCROLL_SERVER"],
              let session = env["ARGOS_SCROLL_SESSION"] else {
            throw XCTSkip("Sin ARGOS_SCROLL_LINK / _SERVER / _SESSION: prueba contra servidor real omitida.")
        }
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(es)", "-AppleLocale", "es_ES"]
        app.launchArguments += ["-ArgosResetNavigation", "-ArgosOpenURL", link]
        app.launch()

        // Servidor nuevo: «Añadir servidor»; ya conocido (p. ej. llegó por iCloud): «Usar
        // esta clave». `ARGOS_SCROLL_SERVER` puede ser el nombre o «usuario@host:puerto».
        let add = app.cells.buttons["Añadir servidor"]
        let useKey = app.buttons["Usar esta clave"]
        if add.waitForExistence(timeout: 15) { add.tap() } else if useKey.exists { useKey.tap() }
        let serverRow = app.staticTexts[server].firstMatch
        XCTAssertTrue(serverRow.waitForExistence(timeout: 15), "No aparece el servidor:\n\(app.debugDescription)")
        serverRow.tap()

        let sessionRow = app.staticTexts[session].firstMatch
        XCTAssertTrue(sessionRow.waitForExistence(timeout: 40), "No aparece la sesión:\n\(app.debugDescription)")
        snapshot("scroll-1-sesiones", app)
        sessionRow.tap()
        XCTAssertTrue(app.navigationBars[session].waitForExistence(timeout: 20))
        sleep(5)
        snapshot("scroll-2-terminal", app)

        // El dedo baja: ver lo anterior. Toque corto (la pulsación larga selecciona).
        for index in 1...3 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.05)
            sleep(2)
            snapshot("scroll-3-tras-arrastre-\(index)", app)
        }
        // Margen para que la comprobación de fuera lea el estado de tmux.
        sleep(6)
    }

    private func snapshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
