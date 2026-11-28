//
//  CommandWatchNotice.swift
//  ArgosCore
//
//  Texto del aviso de un comando vigilado (lógica pura, Mac e iPhone/iPad): notificación
//  local y fila de la bandeja «Te necesita». Con el bloqueo de Face ID activo, ni la orden
//  ni la sesión salen en la notificación.
//

import Foundation

struct CommandWatchNotice: Equatable, Sendable {
    let title: String
    let body: String

    /// `serverName`: se añade al cuerpo si hay más de un servidor. `hideNames`: bloqueo activo.
    static func make(_ done: CommandWatchDone, serverName: String?, hideNames: Bool) -> CommandWatchNotice {
        if hideNames {
            return CommandWatchNotice(title: lockedTitle(done), body: String(localized: "Abre Argos para ver cuál."))
        }
        var parts = [location(done)]
        if let duration = done.duration { parts.append(formatDuration(duration)) }
        if let serverName, !serverName.isEmpty { parts.append(serverName) }
        return CommandWatchNotice(title: title(done), body: parts.joined(separator: " · "))
    }

    /// «✅ npm run build terminó (0)», «❌ pytest falló (1)», «✅ make terminó».
    static func title(_ done: CommandWatchDone) -> String {
        let name = done.title.isEmpty ? String(localized: "El comando") : done.title
        switch done.reason {
        case .closed:
            return String(localized: "Se cerró la ventana de \(name)")
        case .timeout:
            return String(localized: "Se dejó de vigilar \(name): pasó el plazo")
        case .done:
            guard let code = done.exitCode else { return String(localized: "✅ \(name) terminó") }
            return code == 0 ? String(localized: "✅ \(name) terminó (0)") : String(localized: "❌ \(name) falló (\(code))")
        }
    }

    private static func lockedTitle(_ done: CommandWatchDone) -> String {
        switch done.reason {
        case .closed, .timeout:
            return String(localized: "Un comando vigilado dejó de vigilarse")
        case .done:
            guard let code = done.exitCode else { return String(localized: "✅ Un comando terminó") }
            return code == 0 ? String(localized: "✅ Un comando terminó (0)") : String(localized: "❌ Un comando falló (\(code))")
        }
    }

    /// «web · ventana 2».
    static func location(_ done: CommandWatchDone) -> String {
        guard let window = done.window else { return done.session }
        return String(localized: "\(done.session) · ventana \(window)")
    }

    /// «45 s», «3 min 12 s», «2 h 5 min».
    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        if hours > 0 { return String(localized: "\(hours) h \(minutes) min") }
        if minutes > 0 { return String(localized: "\(minutes) min \(rest) s") }
        return String(localized: "\(rest) s")
    }

    /// Texto de la bandeja: el detalle (sin el emoji del título).
    static func attentionDetail(_ done: CommandWatchDone) -> String {
        var parts: [String] = []
        switch done.reason {
        case .closed: parts.append(String(localized: "se cerró la ventana"))
        case .timeout: parts.append(String(localized: "pasó el plazo sin terminar"))
        case .done:
            if let code = done.exitCode {
                parts.append(code == 0 ? String(localized: "terminó (0)") : String(localized: "falló (\(code))"))
            } else {
                parts.append(String(localized: "terminó"))
            }
        }
        if let window = done.window { parts.append(String(localized: "ventana \(window)")) }
        if let duration = done.duration { parts.append(formatDuration(duration)) }
        let name = done.title.isEmpty ? String(localized: "El comando") : done.title
        return name + " · " + parts.joined(separator: " · ")
    }
}
