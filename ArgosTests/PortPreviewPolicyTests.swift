//
//  PortPreviewPolicyTests.swift
//  ArgosTests
//
//  Vista previa integrada de un puerto: a qué se puede navegar dentro del WebView.
//

import Foundation
import Testing
@testable import Argos

@Suite("Vista previa de puertos: política")
struct PortPreviewPolicyTests {
    let target = PortPreviewTarget(localPort: 3000, remotePort: 8080, serverName: "dev")

    func decide(_ text: String?, main: Bool = true, link: Bool = false) -> PortPreviewPolicy.Decision {
        PortPreviewPolicy.decide(url: text.flatMap(URL.init(string:)), target: target, isMainFrame: main, isUserLink: link)
    }

    @Test("La web del puerto del túnel se permite, en cualquier ruta y con localhost, 127.0.0.1 o ::1")
    func allowsTunnel() {
        #expect(decide("http://localhost:3000") == .allow)
        #expect(decide("http://localhost:3000/a/b?x=1#h") == .allow)
        #expect(decide("http://127.0.0.1:3000/") == .allow)
        #expect(decide("http://[::1]:3000/") == .allow)
        #expect(decide("about:blank") == .allow)
    }

    @Test("Otro puerto de este dispositivo nunca se abre, ni tocando un enlace")
    func blocksOtherLocalPorts() {
        #expect(decide("http://localhost:5432") == .cancel)
        #expect(decide("http://127.0.0.1:22", link: true) == .cancel)
        #expect(decide("http://localhost/", link: true) == .cancel)
        #expect(decide("https://localhost") == .cancel, "https usa el 443")
    }

    @Test("Otras webs: al navegador solo si el usuario toca el enlace; redirecciones solas, no")
    func externalLinks() {
        #expect(decide("https://example.com/docs", link: true) == .openExternally)
        #expect(decide("https://example.com/docs") == .cancel)
        #expect(decide("http://192.168.1.5:3000", link: true) == .openExternally)
    }

    @Test("Esquemas raros y marcos internos")
    func schemesAndFrames() {
        for url in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,x", "ftp://x/y", "about:srcdoc", "argos://x", nil] {
            #expect(decide(url, link: true) == .cancel, Comment(rawValue: url ?? "nil"))
        }
        #expect(decide("https://cdn.example.com/a.js", main: false) == .allow)
    }

    @Test("El destino sale de un túnel o de la dirección que devuelve una solicitud")
    func targets() {
        #expect(PortPreviewTarget(localPort: 3000).url.absoluteString == "http://localhost:3000")
        #expect(PortPreviewTarget(url: URL(string: "http://localhost:4173")!, serverName: "x")?.localPort == 4173)
        #expect(PortPreviewTarget(url: URL(string: "https://example.com:443")!) == nil)
        #expect(PortPreviewTarget(url: URL(string: "http://localhost")!) == nil)
        let forward = ActivePortForward(id: UUID(), remotePort: 8080, targetHost: "localhost", localPort: 51234)
        let fromForward = PortPreviewTarget(forward: forward, serverName: "dev")
        #expect(fromForward.localPort == 51234 && fromForward.remotePort == 8080 && fromForward.address == "localhost:51234")
        #expect(throws: Never.self) { _ = try JSONDecoder().decode(PortPreviewTarget.self, from: JSONEncoder().encode(fromForward)) }
    }
}
