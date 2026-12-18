//
//  WorkBoardFlowTests.swift
//  ArgosiOSUITests
//
//  Tareas (Argos 3.0) en el iPhone contra un servidor REAL: alta por enlace de «Enviar al
//  iPhone», crear una tarea en la pestaña Hoy, verla entregada al servidor, abrirla, cerrarla
//  y encontrarla en Hechas; luego Oficina, Motores (lee el `claude` del servidor), Fuentes y
//  Confianza. Deja capturas como adjuntos.
//
//  Necesita un servidor en el entorno del runner (si falta, se salta). Con el sshd de pruebas
//  (`scripts/sshd-test-start.sh`) y un enlace hecho para él:
//    TEST_RUNNER_ARGOS_WORK_UITEST_LINK='argos://add-server?d=…' \
//    TEST_RUNNER_ARGOS_WORK_UITEST_SERVER=<nombre del enlace> \
//    xcodebuild test -scheme ArgosiOS -destination 'platform=iOS Simulator,name=…' \
//      -only-testing:ArgosiOSUITests/WorkBoardFlowTests
//  El enlace caduca a los 5 minutos: créalo justo antes (compila antes con build-for-testing).
//

import XCTest

final class WorkBoardFlowTests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testCrearEntregarYCerrarUnaTarea() throws {
        let env = ProcessInfo.processInfo.environment
        guard let link = env["ARGOS_WORK_UITEST_LINK"], let server = env["ARGOS_WORK_UITEST_SERVER"] else {
            throw XCTSkip("Sin ARGOS_WORK_UITEST_LINK / ARGOS_WORK_UITEST_SERVER: prueba contra servidor real omitida.")
        }
        let title = "Revisar la factura \(Int(Date().timeIntervalSince1970) % 100_000)"
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(es)", "-AppleLocale", "es_ES"]
        app.launchArguments += ["-ArgosResetNavigation", "-ArgosOpenURL", link]
        app.launch()

        // Alta del servidor desde el enlace.
        XCTAssertTrue(app.navigationBars["Añadir desde el Mac"].waitForExistence(timeout: 15), "No se abrió la importación")
        app.cells.buttons["Añadir servidor"].tap()
        let row = element(containing: server, in: app)
        // Con muchos servidores queda fuera de la pantalla (y la lista no crea esas filas).
        if !row.waitForExistence(timeout: 5) {
            for _ in 0..<10 where !row.exists { app.swipeUp() }
        }
        XCTAssertTrue(row.exists, "El servidor no aparece en la lista")

        // Abrirlo una vez: así empieza a sondearse (el sondeo entrega las tareas).
        row.tap()
        XCTAssertTrue(app.navigationBars[server].waitForExistence(timeout: 30), "No se abrió el servidor")
        sleep(3)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Pestaña Hoy: vacío, nueva tarea.
        let today = app.tabBars.buttons["Hoy"]
        XCTAssertTrue(today.waitForExistence(timeout: 10), "No está la pestaña «Hoy»:\n\(app.debugDescription)")
        today.tap()
        XCTAssertTrue(app.navigationBars["Hoy"].waitForExistence(timeout: 10))
        snapshot("tareas-1-hoy", app)

        app.buttons["Nueva tarea"].firstMatch.tap()
        let titleField = app.textFields["Título"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 10), "No se abrió el editor")
        titleField.tap()
        titleField.typeText(title)
        snapshot("tareas-2-editor", app)
        app.buttons["Crear tarea"].tap()

        // En Pendientes y entregada al servidor. El servidor de pruebas no tiene central, así que
        // el aviso dice «Sin central…» solo cuando no queda nada por entregar y no hay error (con
        // cambios pendientes dice «… a un servidor»; con un error, el error).
        app.buttons["Pendientes"].tap()
        let task = element(containing: title, in: app)
        XCTAssertTrue(task.waitForExistence(timeout: 10), "La tarea no aparece en Pendientes")
        let delivered = element(containing: "Sin central", in: app)
        XCTAssertTrue(delivered.waitForExistence(timeout: 150),
                      "La tarea no llegó al servidor:\n\(app.debugDescription)")
        snapshot("tareas-3-pendientes", app)

        // Detalle: cerrarla.
        task.tap()
        let done = app.buttons["Marcar como hecha"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "No se abrió el detalle")
        snapshot("tareas-4-detalle", app)
        done.tap()
        XCTAssertTrue(element(containing: "Reabrir", in: app).waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.buttons["Hechas"].tap()
        XCTAssertTrue(element(containing: title, in: app).waitForExistence(timeout: 10), "La tarea no está en Hechas")
        snapshot("tareas-5-hechas", app)

        // Bandeja: sus pestañas, aunque no haya nada pendiente.
        app.tabBars.buttons["Bandeja"].tap()
        XCTAssertTrue(app.navigationBars["Bandeja"].waitForExistence(timeout: 10), "No se abrió la Bandeja")
        snapshot("tareas-6-bandeja", app)

        // Oficina: sin oficina en este servidor, lo dice.
        app.tabBars.buttons["Oficina"].tap()
        XCTAssertTrue(app.navigationBars["Oficina"].waitForExistence(timeout: 10), "No se abrió la Oficina")
        snapshot("tareas-7-oficina", app)

        // Motores: el `claude` simulado del servidor de pruebas está instalado y sin sesión.
        open("Motores", in: app)
        XCTAssertTrue(element(containing: "sin sesión", in: app).waitForExistence(timeout: 90),
                      "Motores no leyó el servidor:\n\(app.debugDescription)")
        snapshot("tareas-8-motores", app)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Fuentes y Confianza, sin central.
        open("Fuentes", in: app)
        XCTAssertTrue(element(containing: "Sin oficina", in: app).waitForExistence(timeout: 10))
        snapshot("tareas-9-fuentes", app)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        open("Confianza", in: app)
        XCTAssertTrue(element(containing: "Dispositivos que firman", in: app).waitForExistence(timeout: 10))
        snapshot("tareas-10-confianza", app)
    }

    /// Abre una fila de la Oficina, bajando hasta ella si hace falta.
    private func open(_ title: String, in app: XCUIApplication) {
        let row = app.buttons[title].firstMatch
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 10), "No se abrió «\(title)»")
    }

    private func element(containing text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text))
            .firstMatch
    }

    private func snapshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
