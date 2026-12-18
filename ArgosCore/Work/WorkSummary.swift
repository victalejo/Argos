//
//  WorkSummary.swift
//  ArgosCore
//
//  Resumen del día de la oficina (`office.summary`, lo escribe Coordinación a las 19:00, hora
//  de Colombia): qué entró, qué se hizo, qué espera respuesta y cómo fue la oficina. Si
//  Coordinación no pudo escribirlo (por ejemplo, con la bóveda bloqueada), el evento lo dice
//  (`ok` falso) para que se vea en Hoy. Por día manda el último.
//

import Foundation

struct WorkSummary: Hashable, Sendable {
    /// `AAAA-MM-DD`, en hora de Colombia.
    let day: String
    /// Markdown de Coordinación (texto de terceros resumido: se pinta sin imágenes ni enlaces).
    let text: String
    let ok: Bool
    let createdAt: Date
    let createdBy: WorkEvent.Actor
}

enum WorkSummaryFold {

    static let textLimit = 12_000

    /// Un resumen por día, del más reciente al más antiguo.
    static func summaries(from events: [WorkEvent]) -> [WorkSummary] {
        var byDay: [String: WorkSummary] = [:]
        for event in events.sorted(by: WorkEvent.precedes) where event.kind == .officeSummary {
            guard let day = event.data["day"]?.stringValue, WorkFold.isDay(day),
                  let text = event.data["text"]?.stringValue, WorkFold.isText(text, limit: textLimit)
            else { continue }
            let ok: Bool = { if case .bool(let value)? = event.data["ok"] { return value }; return true }()
            byDay[day] = WorkSummary(day: day, text: text, ok: ok, createdAt: event.ts, createdBy: event.by)
        }
        return byDay.values.sorted { $0.day > $1.day }
    }

    /// El que toca ver en Hoy: el de hoy o, si aún no está (antes de las 19:00), el de ayer.
    static func current(_ summaries: [WorkSummary], now: Date = Date()) -> WorkSummary? {
        let calendar = WorkCalendar.calendar
        let today = WorkCalendar.day(of: now, in: WorkCalendar.zone)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now).map { WorkCalendar.day(of: $0, in: WorkCalendar.zone) }
        return summaries.first { $0.day == today } ?? summaries.first { $0.day == yesterday }
    }
}
