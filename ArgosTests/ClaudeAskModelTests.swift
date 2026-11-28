//
//  ClaudeAskModelTests.swift
//  ArgosTests
//
//  Preguntas y avisos de Claude (lógica pura): lectura validada de lo que viene del
//  servidor, parser de las secciones del sondeo, notificaciones (con y sin bloqueo), tope
//  de la app y elementos de la bandeja.
//

import Foundation
import Testing
@testable import Argos

@Suite("argos ask/notify: modelo")
struct ClaudeAskModelTests {

    private let serverID = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let agentID = UUID().uuidString

    private func meta(_ extra: String = "") -> String {
        """
        v=1
        question=¿Borro la tabla?
        option=Migrar
        option=Borrar
        default=Esperar
        context=1,2 M filas
        created=1000
        expires=2800
        timeout=1800
        dir=/srv/web/api
        pane=%3
        session=web
        window=2
        \(extra)
        """
    }

    private func ask(_ extra: String = "", id: String = "1700000000-0a1b2c3d") -> ClaudeAsk? {
        ClaudeAsk(id: id, meta: meta(extra), serverNow: 1000, receivedAt: now)
    }

    // MARK: - ClaudeAsk

    @Test("Lee una pregunta válida y añade la opción por defecto si falta")
    func parsesAsk() throws {
        let ask = try #require(self.ask())
        #expect(ask.question == "¿Borro la tabla?")
        #expect(ask.options == ["Migrar", "Borrar", "Esperar"])
        #expect(ask.defaultOption == "Esperar")
        #expect(ask.expiresAt == now.addingTimeInterval(1800))
        #expect(ask.session == "web" && ask.window == 2 && ask.origin.pane == "%3")
        #expect(ask.remainingSeconds(now: now.addingTimeInterval(1700)) == 100)
    }

    @Test("Ids raros, sin pregunta o sin defecto: se descarta", arguments: [
        "../etc", "1700000000-0A1B2C3D", "1700000000-0a1b2c3", "x-0a1b2c3d", "1700000000-0a1b2c3d-1",
    ])
    func rejectsIDs(id: String) {
        #expect(self.ask(id: id) == nil)
    }

    @Test("Valida lo que viene del servidor")
    func validatesFields() throws {
        #expect(ClaudeAsk(id: "1-0a1b2c3d", meta: "question=q\nexpires=5", serverNow: 0, receivedAt: now) == nil)
        #expect(ClaudeAsk(id: "1-0a1b2c3d", meta: "default=d\nexpires=5", serverNow: 0, receivedAt: now) == nil)
        #expect(ClaudeAsk(id: "1-0a1b2c3d", meta: "question=q\ndefault=d", serverNow: 0, receivedAt: now) == nil)
        let odd = try #require(self.ask("agent=../../x\nwindow=99999\npane=3"))
        #expect(odd.agentID == nil && odd.window == 2 && odd.origin.pane == "%3")   // gana la primera línea
        let weird = try #require(ClaudeAsk(
            id: "1-0a1b2c3d",
            meta: "question=a\u{1B}[31mb\ndefault=d\nexpires=999999999\ndir=relativa\nagent=\(agentID)",
            serverNow: 0, receivedAt: now
        ))
        #expect(weird.question == "a [31mb")
        #expect(weird.directory == nil)
        #expect(weird.agentID == agentID)
        // El vencimiento nunca pasa de 8 h por mucho que diga el servidor.
        #expect(weird.expiresAt == now.addingTimeInterval(TimeInterval(ClaudeAskCLI.maxTimeout)))
        let many = (1...12).map { "option=o\($0)" }.joined(separator: "\n")
        let capped = try #require(ClaudeAsk(id: "1-0a1b2c3d", meta: "question=q\ndefault=o1\nexpires=9\n\(many)", serverNow: 0, receivedAt: now))
        #expect(capped.options.count == ClaudeAskCLI.maxOptions)
    }

    // MARK: - Sondeo

    @Test("Sección asks: base64, sin hora no vale y sin repetidas")
    func parsesPollSection() {
        let b64 = Data(meta().utf8).base64EncodedString()
        let lines = ["now 1000", "ask 1700000000-0a1b2c3d \(b64)", "ask 1700000000-0a1b2c3d \(b64)", "ask ../x \(b64)", "ask 1-00000000 !!"]
        let asks = ClaudeAskCommands.parse(lines, receivedAt: now)
        #expect(asks?.map(\.id) == ["1700000000-0a1b2c3d"])
        #expect(ClaudeAskCommands.parse(["ask 1-0a1b2c3d \(b64)"]) == nil)
    }

    @Test("Sección notices: avisos, archivos validados y grupos")
    func parsesNotices() throws {
        let show = "v=1\nkind=show\nlevel=urgent\ntext=Captura\ncompare=1\nfile=1.png\t10\tantes.png\nfile=2.png\t12\tdespués.png\nfile=../x.png\t1\tx\ncreated=900\nproject=0a1b2c3d\nname=web\n"
        let group = "v=1\nkind=more\ncount=4\ntext=último\ncreated=950\nproject=0a1b2c3d\nname=web\n"
        let bad = "v=1\nkind=show\ntext=x\nfile=1.exe\t1\tx\ncreated=1\n"
        let lines = ["now 1000"] + [("1-0a1b2c3d", show), ("2-0a1b2c3d", group), ("3-0a1b2c3d", bad)].map {
            "notice \($0.0) \(Data($0.1.utf8).base64EncodedString())"
        }
        let notes = try #require(ClaudeNoteCommands.parse(lines, receivedAt: now))
        #expect(notes.map(\.id) == ["2-0a1b2c3d", "1-0a1b2c3d"])   // más recientes primero
        let shown = try #require(notes.last)
        #expect(shown.isShow && shown.isCompare)
        #expect(shown.attachments.map(\.name) == ["1.png", "2.png"])
        #expect(shown.attachments[1].originalName == "después.png")
        #expect(shown.level == .urgent)
        #expect(shown.projectKey == "0a1b2c3d")
        #expect(shown.createdAt == now.addingTimeInterval(-100))
        let more = try #require(notes.first)
        #expect(more.isGroup && more.count == 4 && more.level == .normal)
        #expect(more.summary.contains("4 avisos más de web"))
    }

    @Test("Rutas de los archivos: solo dentro de la carpeta del aviso")
    func attachmentPaths() {
        #expect(ClaudeNoteAttachment.remotePaths(noteID: "1-0a1b2c3d", name: "1.png")?.path == ".config/argos/notify/1-0a1b2c3d.d/1.png")
        #expect(ClaudeNoteAttachment.remotePaths(noteID: "1-0a1b2c3d", name: "../1.png") == nil)
        #expect(ClaudeNoteAttachment.remotePaths(noteID: "..", name: "1.png") == nil)
        #expect(!ClaudeNoteAttachment.isValidName("1.png/x"))
        #expect(!ClaudeNoteAttachment.isValidName("123.png"))
        #expect(ClaudeNoteAttachment.parse(["1.png\t99999999999\tx"]).isEmpty)   // demasiado grande
    }

    @Test("Responder: comando seguro y salida")
    func answerCommand() throws {
        #expect(ClaudeAskCommands.answerCommand(id: "../x", text: "a", deviceID: "D", deviceName: "d") == nil)
        #expect(ClaudeAskCommands.answerCommand(id: "1-0a1b2c3d", text: " \n ", deviceID: "D", deviceName: "d") == nil)
        let command = try #require(ClaudeAskCommands.answerCommand(id: "1-0a1b2c3d", text: "'; rm -rf ~", deviceID: "D", deviceName: "d"))
        #expect(!command.contains("rm -rf"))
        #expect(ClaudeAskAnswerOutcome.parse("ruido\nARGOS_ASK_EXPIRED\n") == .expired)
        #expect(ClaudeAskAnswerOutcome.parse("nada") == nil)
        #expect(ClaudeAskAnswerOutcome.delivered.message == nil)
        #expect(ClaudeAskAnswerOutcome.alreadyAnswered.message != nil)
    }

    // MARK: - Notificaciones

    @Test("Con bloqueo no se ve la pregunta ni hay acciones")
    func lockedNotification() throws {
        let ask = try #require(self.ask())
        let locked = ClaudeAskNotice.content(ask, serverID: serverID, serverName: "dev", place: "web", locked: true, now: now)
        #expect(!locked.title.contains("Borro") && !locked.body.contains("Borro"))
        #expect(locked.title.contains("dev"))
        #expect(locked.categoryID == nil && locked.actionOptions.isEmpty && !locked.allowsText)
        let open = ClaudeAskNotice.content(ask, serverID: serverID, serverName: "dev", place: "web", locked: false, now: now)
        #expect(open.body.contains("¿Borro la tabla?"))
        #expect(open.body.contains("«Esperar»"))
        #expect(open.actionOptions == ["Migrar", "Borrar", "Esperar"])
        #expect(open.allowsText)
        let note = try #require(ClaudeNote(id: "1-0a1b2c3d", contents: "kind=notice\nlevel=urgent\ntext=Prod caída\ncreated=1", serverNow: 1, receivedAt: now))
        let hidden = ClaudeAskNotice.noteContent(note, serverID: serverID, serverName: "dev", place: "web", locked: true)
        #expect(!hidden.body.contains("Prod") && !hidden.title.contains("Prod"))
    }

    @Test("Más de 4 opciones: la cuarta acción es la de por defecto")
    func actionOptions() throws {
        let extra = (3...6).map { "option=o\($0)" }.joined(separator: "\n")
        let ask = try #require(self.ask(extra))
        #expect(ClaudeAskNotice.actionOptions(ask) == ["Migrar", "Borrar", "o3", "Esperar"])
    }

    @Test("Respuesta desde la notificación")
    func notificationResponse() {
        let options = ["Migrar", "Esperar"]
        let id = "1-0a1b2c3d"
        #expect(ClaudeAskNotice.response(serverID: serverID, askID: id, noteID: nil, actionIdentifier: ClaudeAskNotice.optionActionID(1), typedText: nil, actionOptions: options)
            == .answer(serverID: serverID, askID: id, text: "Esperar"))
        #expect(ClaudeAskNotice.response(serverID: serverID, askID: id, noteID: nil, actionIdentifier: ClaudeAskNotice.optionActionID(9), typedText: nil, actionOptions: options)
            == .openAsk(serverID: serverID, askID: id))
        #expect(ClaudeAskNotice.response(serverID: serverID, askID: id, noteID: nil, actionIdentifier: ClaudeAskNotice.textActionID, typedText: "hazlo\ncon cuidado", actionOptions: options)
            == .answer(serverID: serverID, askID: id, text: "hazlo con cuidado"))
        #expect(ClaudeAskNotice.response(serverID: serverID, askID: nil, noteID: id, actionIdentifier: "x", typedText: nil, actionOptions: [])
            == .openNote(serverID: serverID, noteID: id))
        #expect(ClaudeAskNotice.response(serverID: nil, askID: id, noteID: nil, actionIdentifier: "x", typedText: nil, actionOptions: []) == nil)
        #expect(ClaudeAskNotice.response(serverID: serverID, askID: "../x", noteID: nil, actionIdentifier: "x", typedText: nil, actionOptions: []) == nil)
    }

    @Test("Tiempo restante legible")
    func remainingText() {
        #expect(ClaudeAskNotice.remainingText(0) == "ya")
        #expect(ClaudeAskNotice.remainingText(30) == "menos de 1 min")
        #expect(ClaudeAskNotice.remainingText(300) == "5 min")
        #expect(ClaudeAskNotice.remainingText(3600) == "1 h")
        #expect(ClaudeAskNotice.remainingText(3900) == "1 h 5 min")
    }

    // MARK: - Tope de la app

    private func note(_ index: Int, urgent: Bool, project: String = "0a1b2c3d") -> ClaudeNote {
        ClaudeNote(
            id: "\(index)-0a1b2c3d",
            contents: "kind=notice\nlevel=\(urgent ? "urgent" : "normal")\ntext=t\(index)\ncreated=\(index)\nproject=\(project)",
            serverNow: 100, receivedAt: now
        )!
    }

    @Test("La app también limita: 3 con sonido por hora y 20 al día por proyecto")
    func limiter() {
        var limiter = ClaudeNoteLimiter()
        let urgent = (1...4).map { limiter.admit(note($0, urgent: true), serverID: serverID, now: now) }
        #expect(urgent == [.urgent, .urgent, .urgent, .quiet])
        // Pasada una hora vuelve a sonar.
        #expect(limiter.admit(note(5, urgent: true), serverID: serverID, now: now.addingTimeInterval(3601)) == .urgent)
        for index in 6...20 { _ = limiter.admit(note(index, urgent: false), serverID: serverID, now: now.addingTimeInterval(3602)) }
        #expect(limiter.admit(note(21, urgent: true), serverID: serverID, now: now.addingTimeInterval(3603)) == .none)
        // Otro proyecto, su propio tope.
        #expect(limiter.admit(note(22, urgent: true, project: "ffffffff"), serverID: serverID, now: now.addingTimeInterval(3603)) == .urgent)
        let many = (1...30).map { note($0, urgent: false) }
        #expect(ClaudeNoteLimiter.capped(many).count == ClaudeNoteLimiter.perDay)
    }

    // MARK: - Bandeja

    @Test("Preguntas y avisos en la bandeja, con su contexto y urgencia")
    func attentionItems() throws {
        let project = Project(name: "API", path: "/srv/web")
        let server = AttentionList.ServerInput(serverID: serverID, claude: .empty, projects: [project])
        let ask = try #require(self.ask())
        let agentAsk = try #require(self.ask("agent=\(agentID)", id: "1700000001-0a1b2c3d"))
        let items = AttentionList.build(
            inbox: AttentionInbox(), servers: [server],
            questions: [.init(serverID: serverID, ask: ask), .init(serverID: serverID, ask: agentAsk)],
            notes: [.init(serverID: serverID, note: note(1, urgent: true)), .init(serverID: serverID, note: note(2, urgent: false))]
        )
        #expect(items.map(\.kind) == [.claudeQuestion, .claudeQuestion, .claudeUrgentNotice, .claudeNotice])
        let first = try #require(items.first { $0.question?.id == ask.id })
        #expect(first.destination == .terminal(SessionHandle(serverID: serverID, sessionID: "web"), window: 2))
        #expect(first.needsResponse)
        let agent = try #require(items.first { $0.question?.id == agentAsk.id })
        #expect(agent.destination == .persistentAgent(serverID: serverID, agentID: agentID))
        #expect(agent.title == "API")
        #expect(!items[2].needsResponse)
        #expect(AttentionList.responseCount(items) == 2)
    }

    @Test("Contexto: proyecto por carpeta (el más concreto) o el servidor")
    func place() {
        let projects = [Project(name: "Raíz", path: "/srv"), Project(name: "Web", path: "/srv/web/")]
        let inside = ClaudeOrigin(directory: "/srv/web/src")
        let place = ClaudeAskPlace.resolve(inside, serverID: serverID, projects: projects)
        #expect(place.title == "Web")
        #expect(place.route.projectPath == "/srv/web/")
        let nowhere = ClaudeAskPlace.resolve(ClaudeOrigin(directory: "/opt/x"), serverID: serverID, projects: projects)
        #expect(nowhere.destination == .server(serverID))
        #expect(nowhere.title == "x")
        #expect(ClaudeAskPlace.resolve(ClaudeOrigin(directory: "/srvweb"), serverID: serverID, projects: projects).title == "srvweb")
    }

    @Test("Absorber preguntas: avisa una vez y lo respondido no reaparece")
    @MainActor
    func absorbAsks() throws {
        let vm = SessionsViewModel(service: MockSSHService())
        let ask = try #require(self.ask())
        #expect(vm.absorbAsks([ask]).map(\.id) == [ask.id])
        #expect(vm.absorbAsks([ask]).isEmpty)
        vm.forgetAsk(ask.id)
        #expect(vm.pendingAsks.isEmpty)
        _ = vm.absorbAsks([ask])
        #expect(vm.pendingAsks.isEmpty)
        // Cuando el servidor ya no la trae, se olvida del todo.
        _ = vm.absorbAsks([])
        #expect(vm.handledAskIDs.isEmpty)
    }

    @Test("Absorber avisos: un grupo que crece se vuelve a avisar")
    @MainActor
    func absorbNotes() throws {
        let vm = SessionsViewModel(service: MockSSHService())
        func group(_ count: Int) -> ClaudeNote {
            ClaudeNote(id: "1-0a1b2c3d", contents: "kind=more\ncount=\(count)\ntext=t\ncreated=1", serverNow: 1, receivedAt: now)!
        }
        #expect(vm.absorbNotes([group(2)]).count == 1)
        #expect(vm.absorbNotes([group(2)]).isEmpty)
        #expect(vm.absorbNotes([group(3)]).count == 1)
        #expect(vm.unreadNotes.count == 1)
    }
}
