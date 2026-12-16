//
//  WorkRecurrence.swift
//  ArgosCore
//
//  Repetición de una tarea: cada día, ciertos días de la semana o un día del mes, a una hora
//  en una zona horaria. Al cerrar una recurrente se crea la siguiente con `next(after:)`.
//  En el log va como `{"rule":"weekly:mon,thu","time":"09:00","tz":"America/Bogota"}`.
//

import Foundation

struct WorkRecurrence: Hashable, Sendable {

    enum Rule: Hashable, Sendable {
        case daily
        /// Días de la semana con la numeración de `Calendar` (1 = domingo … 7 = sábado).
        case weekly(Set<Int>)
        /// Día del mes (1…31); en meses más cortos, el último día.
        case monthly(Int)
    }

    static let weekdayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    let rule: Rule
    let hour: Int
    let minute: Int
    let zone: TimeZone

    init?(rule: Rule, hour: Int, minute: Int, zone: TimeZone) {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        switch rule {
        case .daily: break
        case .weekly(let days): guard !days.isEmpty, days.allSatisfy({ (1...7).contains($0) }) else { return nil }
        case .monthly(let day): guard (1...31).contains(day) else { return nil }
        }
        self.rule = rule
        self.hour = hour
        self.minute = minute
        self.zone = zone
    }

    /// Lee los textos del log: `daily`, `weekly:mon,thu`, `monthly:15`; hora `HH:MM`; zona IANA.
    init?(rule text: String, time: String, zone identifier: String) {
        guard let zone = TimeZone(identifier: identifier) else { return nil }
        let clock = time.split(separator: ":")
        guard clock.count == 2, clock.allSatisfy({ $0.count == 2 }),
              let hour = Int(clock[0]), let minute = Int(clock[1]) else { return nil }
        let rule: Rule
        if text == "daily" {
            rule = .daily
        } else if text.hasPrefix("weekly:") {
            let names = text.dropFirst("weekly:".count).split(separator: ",").map(String.init)
            let days = names.compactMap { name in Self.weekdayNames.firstIndex(of: name).map { $0 + 1 } }
            guard !names.isEmpty, days.count == names.count else { return nil }
            rule = .weekly(Set(days))
        } else if text.hasPrefix("monthly:"), let day = Int(text.dropFirst("monthly:".count)) {
            rule = .monthly(day)
        } else {
            return nil
        }
        self.init(rule: rule, hour: hour, minute: minute, zone: zone)
    }

    var ruleText: String {
        switch rule {
        case .daily: return "daily"
        case .weekly(let days): return "weekly:" + days.sorted().map { Self.weekdayNames[$0 - 1] }.joined(separator: ",")
        case .monthly(let day): return "monthly:\(day)"
        }
    }

    var timeText: String { String(format: "%02d:%02d", hour, minute) }

    /// Siguiente vez estrictamente posterior a `date`.
    func next(after date: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let startOfDay = calendar.startOfDay(for: date)
        // Un año y un mes bastan para cualquier regla (incluido el 31 de cada mes).
        for offset in 0...400 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfDay),
                  matches(day, calendar: calendar),
                  let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
            else { continue }
            if candidate > date { return candidate }
        }
        return nil
    }

    private func matches(_ day: Date, calendar: Calendar) -> Bool {
        switch rule {
        case .daily:
            return true
        case .weekly(let days):
            return days.contains(calendar.component(.weekday, from: day))
        case .monthly(let wanted):
            let dayOfMonth = calendar.component(.day, from: day)
            let length = calendar.range(of: .day, in: .month, for: day)?.count ?? 31
            return dayOfMonth == min(wanted, length)
        }
    }
}
