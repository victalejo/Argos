//
//  OfficeSourcesOverviewTests.swift
//  ArgosTests
//
//  Fuentes de toda la oficina (fase 6d): escuchar un chat para uno o varios proyectos, dejar de
//  escucharlo y las reglas de Gmail, sin tocar lo demás de cada proyecto; y el modelo de la tabla contra el
//  `sources.json` real en un `$HOME` temporal, también cuando otro dispositivo escribió antes.
//

import Foundation
import Testing
@testable import Argos

@Suite("Oficina: Fuentes de toda la oficina", .serialized)
struct OfficeSourcesOverviewTests {

    private let tienda = WorkTask.ProjectRef(id: UUID(), node: "dev", name: "Tienda online")
    private let pedidos = WorkTask.ProjectRef(id: UUID(), node: "dev", name: "App de pedidos")
    private let grupo = WhatsAppChat(id: "111@g.us", name: "Equipo tienda", isGroup: true)
    private let contacto = WhatsAppChat(id: "57300@c.us", name: "Laura", isGroup: false)

    private func base() -> OfficeSources {
        var sources = OfficeSources()
        sources.set(project: tienda, about: "La tienda", chats: [grupo], mail: OfficeSources.Mail(senders: ["@tienda.example.com"]))
        sources.set(project: pedidos, about: "", chats: [contacto])
        return sources
    }

    @Test("Un chat escucha para varios proyectos; quitarlo de uno deja el proyecto solo si no le queda nada")
    func listen() {
        var sources = base()
        sources.listen(chatID: contacto.id, name: contacto.name, for: tienda)
        #expect(sources.projects(listening: contacto.id) == [pedidos.id, tienda.id], "se suma: el primero sigue siendo el principal")
        sources.listen(chatID: contacto.id, name: contacto.name, for: tienda)
        #expect(sources.projects(listening: contacto.id) == [pedidos.id, tienda.id], "sin repetir")
        #expect(sources.projects[tienda.id]?.about == "La tienda", "lo demás del proyecto no cambia")
        #expect(sources.projects[tienda.id]?.mail.senders == ["@tienda.example.com"])

        sources.stopListening(chatID: contacto.id, for: pedidos.id)
        #expect(sources.projects(listening: contacto.id) == [tienda.id], "el siguiente pasa a principal")
        #expect(sources.projects[pedidos.id] == nil, "sin chats, correo ni descripción deja de aparecer")

        sources.stopListening(chatID: grupo.id)
        sources.stopListening(chatID: contacto.id)
        #expect(sources.chats.isEmpty)
        #expect(sources.projects[tienda.id] != nil, "conserva su descripción y su correo")

        sources.listen(chatID: "999@g.us", name: "Nuevo", for: pedidos)
        #expect(sources.projects[pedidos.id]?.name == "App de pedidos")
        #expect(sources.projects[pedidos.id]?.node == "dev")
        sources.stopListening(chatID: "no-existe")
        #expect(sources.chats.map(\.id) == ["999@g.us"])
    }

    @Test("El correo de un proyecto se fija sin tocar sus chats ni su descripción")
    func setMail() throws {
        var sources = base()
        sources.setMail(OfficeSources.Mail(labels: ["pedidos"]), for: pedidos)
        #expect(sources.projects[pedidos.id]?.mail.labels == ["pedidos"])
        #expect(sources.projects(listening: contacto.id) == [pedidos.id])
        sources.setMail(OfficeSources.Mail(), for: tienda)
        #expect(sources.projects[tienda.id]?.about == "La tienda")
        sources.stopListening(chatID: contacto.id)
        sources.setMail(OfficeSources.Mail(), for: pedidos)
        #expect(sources.projects[pedidos.id] == nil)

        let reread = OfficeSources(json: try sources.encoded())
        #expect(reread == OfficeSources(json: try reread.encoded()))
    }

    @MainActor
    @Test("La tabla: chats por proyecto, varios proyectos por chat, reglas de Gmail y un cambio de otro dispositivo")
    func model() async throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let transport = LocalWorkTransport(home: home)
        let client = OfficeSourcesClient(transport: transport)
        _ = try await client.write(base(), expected: nil)

        let model = OfficeSourcesOverviewModel(projects: [tienda, pedidos], transport: transport)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.projects.map(\.name) == ["App de pedidos", "Tienda online"])
        #expect(model.chatRows(matching: "").map(\.name) == ["Laura", "Equipo tienda"], "por proyecto y nombre")
        #expect(model.chatRows(matching: "equipo").map(\.id) == [grupo.id])

        let laura = try #require(model.chatRows(matching: "Laura").first)
        #expect(laura.projects == [pedidos.id])
        await model.set(laura, project: tienda.id, listening: true)
        #expect(model.saveError == nil)
        #expect(try await client.read().sources.projects(listening: contacto.id) == [pedidos.id, tienda.id])
        #expect(model.chatRows(matching: "Laura").first?.projects == [pedidos.id, tienda.id])
        let both = try #require(model.chatRows(matching: "Laura").first)
        await model.set(both, project: pedidos.id, listening: false)
        #expect(try await client.read().sources.projects(listening: contacto.id) == [tienda.id])
        await model.set(both, project: UUID(), listening: true)
        #expect(try await client.read().sources.projects(listening: contacto.id) == [tienda.id], "un proyecto que no está en la app no se añade")

        #expect(await model.addMailRule(project: pedidos.id, kind: .sender, text: "ventas@pedidos.example.com, sin-arroba") == ["sin-arroba"])
        #expect(model.mailRules.allSatisfy { $0.project != pedidos.id }, "si algo no vale, no se guarda nada")
        #expect(await model.addMailRule(project: pedidos.id, kind: .label, text: "pedidos, urgente") == [])
        #expect(model.mailRules.map(\.value) == ["pedidos", "urgente", "@tienda.example.com"])
        let rule = try #require(model.mailRules.first { $0.value == "urgente" })
        await model.removeMailRule(rule)
        #expect(try await client.read().sources.projects[pedidos.id]?.mail.labels == ["pedidos"])

        var other = try await client.read()
        other.sources.listen(chatID: "222@g.us", name: "Proveedores", for: pedidos)
        _ = try await client.write(other.sources, expected: other.fingerprint)
        let row = try #require(model.chatRows(matching: "Laura").first)
        await model.stopListening(row)
        #expect(model.saveError != nil, "otro dispositivo escribió antes: no se pisa")
        #expect(model.chatRows(matching: "Proveedores").count == 1, "se vuelven a leer")
        #expect(try await client.read().sources.projects(listening: contacto.id) == [tienda.id])
    }
}

@Suite("Confianza: dispositivos que firman")
struct WorkSigningDevicesTests {

    @Test("La lista de claves de un servidor funciona también si su shell de login es zsh y aún no hay ninguna",
          .enabled(if: FileManager.default.isExecutableFile(atPath: "/bin/zsh")))
    func listFromZsh() throws {
        let home = try LocalShell.makeTemporaryDirectory()
        defer { LocalShell.remove(home) }
        let fromZsh = "/bin/zsh -c " + ShellQuoting.singleQuoted(WorkTrustedDevices.listCommand)
        #expect(WorkTrustedDevices.parse(try LocalShell.run(fromZsh, home: home).stdout) == [])

        let keys = home.appendingPathComponent(WorkLaunchTemplate.keysRelativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        try "clave".write(to: keys.appendingPathComponent("0123456789abcdef.pem"), atomically: true, encoding: .utf8)
        try "device=ios-1\nname=iPhone\n".write(to: keys.appendingPathComponent("0123456789abcdef.info"), atomically: true, encoding: .utf8)
        let list = try #require(WorkTrustedDevices.parse(try LocalShell.run(fromZsh, home: home).stdout))
        #expect(list.map(\.name) == ["iPhone"])
    }

    @MainActor
    @Test("Un dispositivo por clave con los servidores que la aceptan; este primero y luego por antigüedad")
    func aggregate() {
        let vic = UUID(), dev = UUID()
        func device(_ key: String, _ name: String, _ added: TimeInterval?) -> WorkTrustedDevice {
            WorkTrustedDevice(keyID: key, device: "ios-1", name: name, added: added.map { Date(timeIntervalSince1970: $0) })
        }
        let nodes = [
            WorkTrustedDevicesModel.Node(id: vic, name: "vic", devices: [device("aaaa", "Mac", 300), device("bbbb", "iPhone", 200)]),
            WorkTrustedDevicesModel.Node(id: dev, name: "dev", devices: [device("bbbb", "iPhone", 100), device("cccc", "iPad", nil)]),
            WorkTrustedDevicesModel.Node(id: UUID(), name: "caído", devices: nil, error: "sin conexión"),
        ]
        let list = WorkTrustedDevicesModel.signingDevices(nodes: nodes, currentKeyID: "aaaa")
        #expect(list.map(\.keyID) == ["aaaa", "bbbb", "cccc"])
        #expect(list[0].isCurrent && !list[1].isCurrent)
        #expect(list[1].servers == ["vic", "dev"])
        #expect(list[1].nodeIDs == [vic, dev])
        #expect(list[1].added == Date(timeIntervalSince1970: 100), "la fecha más antigua")
        #expect(list[2].added == nil)
    }
}
