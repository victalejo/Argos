//
//  ClaudeAskNotice.swift
//  ArgosCore
//
//  Contenido de la notificación de una pregunta de Claude y lectura de su respuesta
//  (lógica pura, compartida por Mac e iPhone/iPad; el relé de push de una fase posterior
//  puede reutilizarla). Con el bloqueo con Face ID activo (`AppLockPolicy`) no se enseña
//  la pregunta ni las opciones y no se puede responder desde la notificación: hay que
//  abrir Argos y desbloquearla.
//

import Foundation

enum ClaudeAskNotice {

    static let identifierPrefix = "ask-"
    static let categoryPrefix = "argos.ask."
    static let optionActionPrefix = "argos.ask.option."
    static let textActionID = "argos.ask.text"
    /// Las notificaciones enseñan bien hasta 4 acciones.
    static let maxActionOptions = 4

    static let askIDKey = "argos.askID"
    static let optionsKey = "argos.askOptions"

    struct Content: Equatable, Sendable {
        let identifier: String
        let title: String
        let subtitle: String
        let body: String
        /// Categoría con las acciones (`nil`: sin acciones, solo abrir la app).
        let categoryID: String?
        /// Opciones que van como acciones (en este orden).
        let actionOptions: [String]
        /// Acción de «Otra respuesta…» con texto libre.
        let allowsText: Bool
        let userInfo: [String: String]
        let options: [String]
    }

    static func identifier(serverID: Server.ID, askID: String) -> String {
        "\(identifierPrefix)\(serverID.uuidString)-\(askID)"
    }

    static func content(
        _ ask: ClaudeAsk,
        serverID: Server.ID,
        serverName: String,
        place: String,
        locked: Bool,
        now: Date = Date()
    ) -> Content {
        let identifier = identifier(serverID: serverID, askID: ask.id)
        let info = [askIDKey: ask.id]
        if locked {
            return Content(
                identifier: identifier,
                title: String(localized: "Claude tiene una pregunta en \(serverName)"),
                subtitle: "", body: String(localized: "Abre Argos para verla."),
                categoryID: nil, actionOptions: [], allowsText: false, userInfo: info, options: []
            )
        }
        let deadline = String(localized: "Si no respondes en \(remainingText(ask.remainingSeconds(now: now))): «\(ask.defaultOption)».")
        return Content(
            identifier: identifier,
            // Título fijo: lo que escribe Claude va solo en el cuerpo, entre comillas y como suyo.
            title: String(localized: "Claude pregunta"),
            subtitle: serverName,
            body: String(localized: "En \(place), Claude: «\(ask.shortQuestion)»") + "\n" + deadline,
            categoryID: categoryPrefix + ask.id,
            actionOptions: actionOptions(ask),
            allowsText: true,
            userInfo: info,
            options: ask.options
        )
    }

    /// Hasta 4 opciones; si hay más, la cuarta es la de por defecto (la segura).
    static func actionOptions(_ ask: ClaudeAsk) -> [String] {
        guard ask.options.count > maxActionOptions else { return ask.options }
        var first = Array(ask.options.prefix(maxActionOptions))
        if !first.contains(ask.defaultOption) { first[maxActionOptions - 1] = ask.defaultOption }
        return first
    }

    static func optionActionID(_ index: Int) -> String {
        "\(optionActionPrefix)\(index)"
    }

    /// La respuesta que eligió el usuario en la notificación (`nil`: solo la abrió o algo
    /// no cuadra). `actionOptions` son las de la notificación, en el mismo orden.
    static func answer(actionIdentifier: String, typedText: String?, actionOptions: [String]) -> String? {
        if actionIdentifier == textActionID {
            let text = ClaudeAskCommands.sanitizedAnswer(typedText ?? "")
            return text.isEmpty ? nil : text
        }
        guard actionIdentifier.hasPrefix(optionActionPrefix),
              let index = Int(actionIdentifier.dropFirst(optionActionPrefix.count)),
              actionOptions.indices.contains(index) else { return nil }
        return actionOptions[index]
    }

    /// Clave de `userInfo` con las opciones que van como acciones (en su orden).
    static let actionOptionsKey = "argos.askActions"

    /// Lo que pide el usuario al tocar una notificación de pregunta o de aviso.
    enum Response: Equatable, Sendable {
        /// Respondió desde la notificación (botón o texto).
        case answer(serverID: UUID, askID: String, text: String)
        /// Tocó la pregunta: abrir la bandeja para contestarla.
        case openAsk(serverID: UUID, askID: String)
        /// Tocó el aviso: abrir su contexto y darlo por leído.
        case openNote(serverID: UUID, noteID: String)
    }

    /// Interpreta la respuesta (`nil`: no es de una pregunta ni de un aviso, o no cuadra).
    static func response(
        serverID: UUID?, askID: String?, noteID: String?,
        actionIdentifier: String, typedText: String?, actionOptions: [String]
    ) -> Response? {
        guard let serverID else { return nil }
        if let askID, ClaudeAsk.isValidID(askID) {
            if let text = answer(actionIdentifier: actionIdentifier, typedText: typedText, actionOptions: actionOptions) {
                return .answer(serverID: serverID, askID: askID, text: text)
            }
            return .openAsk(serverID: serverID, askID: askID)
        }
        if let noteID, ClaudeAsk.isValidID(noteID) { return .openNote(serverID: serverID, noteID: noteID) }
        return nil
    }

    // MARK: - Avisos (`argos notify`)

    static let noteIdentifierPrefix = "note-"
    static let noteIDKey = "argos.noteID"

    /// Notificación de un aviso. Urgente: con sonido y «sensible al tiempo»; normal:
    /// pasiva y sin sonido (llega sobre todo a la bandeja). Bloqueada: sin el texto.
    struct NoteContent: Equatable, Sendable {
        let identifier: String
        let title: String
        let subtitle: String
        let body: String
        let isUrgent: Bool
        let userInfo: [String: String]
    }

    static func noteIdentifier(serverID: Server.ID, noteID: String) -> String {
        "\(noteIdentifierPrefix)\(serverID.uuidString)-\(noteID)"
    }

    static func noteContent(
        _ note: ClaudeNote, serverID: Server.ID, serverName: String, place: String, locked: Bool
    ) -> NoteContent {
        let identifier = noteIdentifier(serverID: serverID, noteID: note.id)
        let isUrgent = note.level == .urgent
        let info = [noteIDKey: note.id]
        if locked {
            return NoteContent(
                identifier: identifier,
                title: String(localized: "Aviso de Claude en \(serverName)"),
                subtitle: "", body: String(localized: "Abre Argos para verlo."),
                isUrgent: isUrgent, userInfo: info
            )
        }
        // Título fijo: lo que escribe Claude (título incluido) va solo en el cuerpo, como suyo.
        let title = isUrgent ? String(localized: "Claude · aviso urgente") : String(localized: "Claude · aviso")
        let said = note.isGroup ? note.summary : (note.title.isEmpty ? note.text : "\(note.title): \(note.text)")
        let body = String(localized: "En \(place), Claude: «\(said)»")
        return NoteContent(
            identifier: identifier, title: title, subtitle: serverName, body: body,
            isUrgent: isUrgent, userInfo: info
        )
    }

    /// «4 min», «1 h 5 min», «menos de 1 min».
    static func remainingText(_ seconds: Int) -> String {
        let minutes = (seconds + 59) / 60
        if seconds <= 0 { return String(localized: "ya") }
        if minutes <= 1 { return String(localized: "menos de 1 min") }
        if minutes < 60 { return String(localized: "\(minutes) min") }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? String(localized: "\(hours) h") : String(localized: "\(hours) h \(rest) min")
    }
}
