//
//  WebShotTests.swift
//  ArgosTests
//
//  Capturas de la web tras cada encargo (lógica pura): configuración y rutas, elección del
//  puerto, índice de capturas, listado de encargos, lectura de la pantalla y el visor con
//  un `MockSSHService`.
//

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Argos

@MainActor
struct WebShotTests {

    @Test func lasRutasSoloAceptanRutasDelPropioServidor() {
        for route in ["/login", "/dashboard/ventas", "/buscar?q=hola&p=2", "/a-b_c.d~e", "/%C3%B1"] {
            #expect(WebShotSettings.isValidRoute(route), "\(route)")
        }
        for route in ["login", "//evil.com", "http://evil.com", "/a b", "/../etc", "/x#frag", "/@evil", "/a\\b",
                      "/a:b", "", "/ñ", "/" + String(repeating: "a", count: 200)] {
            #expect(!WebShotSettings.isValidRoute(route), "\(route)")
        }
    }

    @Test func elFormularioSeparaRutasValidasEInvalidasYSinRepetir() {
        let parsed = WebShotSettings.parseRoutes("/login\n/login, /dashboard https://x.com /\n")
        #expect(parsed.valid == ["/login", "/dashboard"])
        #expect(parsed.invalid == ["https://x.com"])
        let many = WebShotSettings.parseRoutes((1...8).map { "/r\($0)" }.joined(separator: "\n"))
        #expect(many.valid.count == WebShotSettings.maxRoutes)
    }

    @Test func laConfiguracionSeEscribeYSeLeeSinFiarseDelServidor() {
        let settings = WebShotSettings(enabled: true, port: 3000, routes: ["/login", "/dashboard"])
        #expect(settings.configText == "v=1\nenabled=1\nport=3000\nroute=/login\nroute=/dashboard\n")
        #expect(WebShotSettings(configText: settings.configText) == settings)

        let hostile = WebShotSettings(configText: "v=1\nenabled=1\nport=99999\nroute=//evil\nroute=/ok\n")
        #expect(hostile.enabled && hostile.port == nil && hostile.routes == ["/ok"])
        #expect(!WebShotSettings(configText: "").enabled, "apagado por defecto")
        #expect(WebShotSettings(configText: "v=2\nenabled=1\n").isNewerFormat)
    }

    @Test func elPuertoEsElMasBajoDelProyectoOElFijadoSiEscucha() {
        let candidates = ["8080 /home/v/otro", "5173 /home/v/app/web", "3000 /home/v/app", "4000", "3001 /home/v/app2"]
            .compactMap(WebShotPortCandidate.init(line:))
        #expect(candidates.count == 5)
        #expect(WebShotPortPicker.pick(candidates, projectPath: "/home/v/app/", fixed: nil) == 3000)
        #expect(WebShotPortPicker.projectCandidates(candidates, projectPath: "/home/v/app").map(\.port) == [3000, 5173])
        #expect(WebShotPortPicker.pick(candidates, projectPath: "/home/v/app", fixed: 8080) == 8080)
        #expect(WebShotPortPicker.pick(candidates, projectPath: "/home/v/app", fixed: 9999) == nil)
        #expect(WebShotPortPicker.pick(candidates, projectPath: "/home/v/nada", fixed: nil) == nil)
        #expect(WebShotPortCandidate(line: "70000 /x") == nil)
        #expect(WebShotPortCandidate(line: "3000 relativo")?.directory == nil)
    }

    @Test func elIndiceDeCapturasSeLeeYDescartaLoRaro() {
        let set = WebShotSet(lines: [
            "v=1", "port antes 3000", "shot antes escritorio 0 1200 full /", "shot antes movil 0 900 cut /",
            "shot despues escritorio 0 1300 full /", "shot despues escritorio 1 1300 viewport /login",
            "note despues timeout",
            "shot antes escritorio 0 50 full /", // repetida
            "shot antes escritorio 9 50 full /x", // página fuera de rango
            "shot antes escritorio 1 50 full //evil", // ruta inválida
            "shot antes escritorio 1 999999999 full /a", // demasiado grande
            "shot raro escritorio 0 50 full /", "note antes inventado",
        ])
        #expect(set.shots.count == 4)
        #expect(set.ports[.before] == 3000)
        #expect(set.notes == [.after: .timeout])
        #expect(set.pages.map(\.route) == ["/", "/login"])
        #expect(set.shot(.before, .mobile, page: 0)?.extent == .cut)
        #expect(set.shot(.after, .desktop, page: 1)?.fileName == "despues-escritorio-1.png")
        #expect(set.shot(.before, .desktop, page: 0)?.bytes == 1200)
    }

    @Test func elListadoDeEncargosTraeSusCapturasYElMotivoNuevo() {
        let output = """
            @@task proyecto/000001-abc
            state pending
            reason shots
            meta title=Arreglar la portada
            prompt Arregla la portada
            shots port antes 3000
            shots shot antes escritorio 0 1200 full /
            shots note despues no-browser
            @@task proyecto/000002-def
            state done
            """
        let tasks = ClaudeTask.parse(listOutput: output)
        #expect(tasks.count == 2)
        #expect(tasks[0].reason == .shots)
        #expect(tasks[0].webShots.shots.count == 1)
        #expect(tasks[0].webShots.notes[.after] == .noBrowser)
        #expect(tasks[1].webShots.isEmpty)
    }

    @Test func laLecturaDeLaPantallaJuntaDespachadorConfigPuertosYNavegador() {
        let reading = WebShotReading(output: """
            @@dispatcher
            old
            @@config
            v=1
            enabled=1
            route=/login
            @@dir
            /srv/app
            @@browser
            /usr/bin/google-chrome
            @@python
            yes
            @@memory
            1000000
            @@ports
            3000 /srv/app
            8080
            @@end
            """)
        #expect(reading.dispatcher == .outdated)
        #expect(reading.settings.enabled && reading.settings.routes == ["/login"])
        #expect(reading.realProjectPath == "/srv/app")
        #expect(reading.browser == "/usr/bin/google-chrome")
        #expect(reading.hasPython)
        #expect(reading.isLowOnMemory)
        #expect(reading.ports.map(\.port) == [3000, 8080])
        let empty = WebShotReading(output: "@@browser\n\n@@ports\n@@end\n")
        #expect(empty.browser == nil && empty.dispatcher == .unknown && !empty.isLowOnMemory)
    }

    @Test func elModeloDelApartadoGuardaLoDelFormularioYAvisa() async {
        let mock = MockSSHService()
        mock.webShotReading = WebShotReading(output: "@@dispatcher\nshots\n@@config\n@@dir\n/srv/app\n@@browser\n\n@@ports\n5173 /srv/app\n@@end\n")
        let model = WebShotSettingsModel(service: mock, projectKey: "-srv-app", projectPath: "/srv/app")
        await model.load()
        #expect(!model.enabled && !model.hasChanges)
        model.enabled = true
        #expect(model.lacksBrowser)
        #expect(model.detectedPort == 5173)
        model.routesText = "/login\nhttp://evil"
        #expect(!model.canSave, "con una ruta inválida no se guarda")
        model.routesText = "/login"
        #expect(model.canSave)
        await model.save()
        #expect(mock.savedWebShots.map(\.1) == ["-srv-app"])
        #expect(mock.savedWebShots.first?.0 == WebShotSettings(enabled: true, routes: ["/login"]))
    }

    @Test func elVisorBajaConTopeYSoloAceptaPNG() async throws {
        let mock = MockSSHService()
        let set = WebShotSet(lines: ["shot antes escritorio 0 100 full /", "shot despues escritorio 0 100 full /"])
        var task = ClaudeTask.parse(listOutput: "@@task proyecto/000001-abc\nstate done\n")[0]
        task.webShots = set
        let dir = "/home/v/.config/argos/tasks/proyecto/000001-abc/shots"
        mock.remoteFiles["\(dir)/antes-escritorio.png"] = try Self.png(width: 8, height: 20)
        mock.remoteFiles["\(dir)/despues-escritorio.png"] = Data("<html>no soy un png</html>".utf8)
        let model = WebShotGalleryModel(service: mock, task: task)
        let before = try #require(model.shot(.before))
        let after = try #require(model.shot(.after))
        await model.load(before)
        await model.load(after)
        #expect(model.state(before) == .loaded)
        #expect(model.image(before)?.pixelHeight == 20)
        #expect(model.state(after) == .failed(String(localized: "La captura no es una imagen PNG válida.")))
        let local = try #require(model.temporaryFile(before))
        #expect(FileManager.default.contents(atPath: local.path) == mock.remoteFiles["\(dir)/antes-escritorio.png"])
        try? FileManager.default.removeItem(at: local)

        mock.remoteFiles["\(dir)/antes-escritorio.png"] = Data(count: WebShot.maxBytes + 1)
        let fresh = WebShotGalleryModel(service: mock, task: task)
        await fresh.load(before)
        #expect(fresh.state(before) == .failed(String(localized: "La captura pesa demasiado para verla en la app.")))
    }

    /// PNG de prueba (gris) con ImageIO.
    nonisolated static func png(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
