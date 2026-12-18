//
//  ArgosLinkTests.swift
//  ArgosTests
//
//  Enlaces de los avisos (fase 6e): la forma web (la que WhatsApp deja tocar) y la de la app
//  llevan a la misma pantalla, y lo que llega de un chat no se da por bueno.
//

import Foundation
import Testing
@testable import Argos

@Suite("Enlaces de los avisos")
struct ArgosLinkTests {

    private static let task = ULID("01JF8QZ5K3M2N4P6R8S0T2V4W6")!

    @Test("Cada ruta va y vuelve igual por la web y por el esquema de la app")
    func roundTrip() {
        let links: [ArgosLink] = [.today, .inbox(nil), .inbox(Self.task), .reply(Self.task), .task(Self.task), .office,
                                  .secret(node: "dev-pro", request: "DB_URL.123456789"),
                                  .secret(node: "Dev Pro (prod)", request: "DB_URL.1"), .secret(node: nil, request: "TOKEN.7")]
        for link in links {
            #expect(ArgosLink(url: link.webURL) == link, "\(link.webURL)")
            #expect(ArgosLink(url: link.appURL) == link, "\(link.appURL)")
            #expect(link.webURL.absoluteString.hasPrefix("https://argos.victalejo.dev/a/"))
        }
        #expect(ArgosLink.reply(Self.task).webURL.absoluteString == "https://argos.victalejo.dev/a/respuesta/01JF8QZ5K3M2N4P6R8S0T2V4W6")
        #expect(ArgosLink.secret(node: "vic", request: "TOKEN.42").appURL.absoluteString == "argos://secreto/vic/TOKEN.42")
        #expect(ArgosLink.secret(node: "Dev Pro", request: "A.1").webURL.absoluteString
            == "https://argos.victalejo.dev/a/secreto/Dev%20Pro/A.1")
    }

    @Test("Variantes que también valen: barra final, mayúsculas en la ruta y en el dominio")
    func lenient() {
        #expect(ArgosLink(url: URL(string: "https://ARGOS.victalejo.dev/a/bandeja/")!) == .inbox(nil))
        #expect(ArgosLink(url: URL(string: "argos://Hoy")!) == .today)
        #expect(ArgosLink(url: URL(string: "https://argos.victalejo.dev/a/oficina?x=1")!) == .office)
    }

    @Test("Cada enlace abre su vista y su detalle")
    func destinations() {
        #expect(ArgosLink.today.view == .today && ArgosLink.today.boardOpen == nil)
        #expect(ArgosLink.inbox(nil).view == .inbox && ArgosLink.inbox(nil).boardOpen == nil)
        #expect(ArgosLink.inbox(Self.task).boardOpen == .proposal(Self.task))
        #expect(ArgosLink.reply(Self.task).view == .inbox && ArgosLink.reply(Self.task).boardOpen == .reply(Self.task))
        #expect(ArgosLink.task(Self.task).view == .today && ArgosLink.task(Self.task).boardOpen == .task(Self.task))
        #expect(ArgosLink.office.view == .office)
        #expect(ArgosLink.secret(node: "vic", request: "A.1").view == nil)
        #expect(WorkBoardOpen.reply(Self.task).inboxEntryIDs == ["reply-" + Self.task.string, "drafting-" + Self.task.string])
    }

    @Test("El nodo de un secreto es el nombre del servidor, como al lanzar una tarea")
    func serverForNode() {
        let servers = [Server(name: "Dev Pro", host: "a.example.com", username: "u"),
                       Server(name: "dev", host: "b.example.com", username: "u")]
        #expect(ArgosLink.serverID(forNode: "Dev Pro", in: servers) == servers[0].id)
        #expect(ArgosLink.serverID(forNode: "dev", in: servers) == servers[1].id)
        #expect(ArgosLink.serverID(forNode: "Dev-Pro", in: servers) == nil)
        #expect(ArgosLink.serverID(forNode: nil, in: servers) == nil)
    }

    @Test("Lo que no es de los avisos o no tiene el formato exacto no abre nada",
          arguments: [
              "http://argos.victalejo.dev/a/hoy",            // sin TLS
              "https://otro.example.com/a/hoy",              // otro dominio
              "https://argos.victalejo.dev.example.com/a/hoy",
              "https://argos.victalejo.dev:8443/a/hoy",      // otro puerto
              "https://argos.victalejo.dev/hoy",             // sin el prefijo /a/
              "https://argos.victalejo.dev/a/",              // sin ruta
              "argos://add-server?d=abc",                    // el alta de servidores va aparte
              "argos://tarea/no-es-un-ulid",
              "argos://tarea/81JF8QZ5K3M2N4P6R8S0T2V4W6",    // desborda los 48 bits
              "argos://respuesta",
              "argos://hoy/extra",
              "argos://secreto/-rm/DB.1",                    // nodo que empieza por guion
              "argos://secreto/a%2Fb/DB.1",                  // barra dentro del nodo
              "argos://secreto/a%0Ab/DB.1",                  // salto de línea dentro del nodo
              "argos://secreto/\(String(repeating: "n", count: 65))/DB.1",  // nodo demasiado largo
              "argos://secreto/a/b/DB.1",
              "argos://secreto/dev/../etc",
              "argos://secreto/dev/DB",                      // sin la suma de la carpeta
              "argos://secreto/DB",
              "argos://secreto/dev/DB.12ab",
              "argos://secreto/dev/1DB.12",                  // nombre de secreto no válido
              "mailto:alguien@example.com",
          ])
    func rejects(_ raw: String) throws {
        let url = try #require(URL(string: raw))
        #expect(ArgosLink(url: url) == nil)
    }
}
