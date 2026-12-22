//
//  WorkSummaryCard.swift
//  ArgosUI
//
//  Resumen del día de la oficina, que Hoy abre en una hoja (Mac e iPhone/iPad). El Markdown se
//  pinta solo con lo básico (títulos, viñetas, negritas): sin enlaces ni imágenes, porque
//  resume mensajes de terceros.
//

import SwiftUI

struct WorkSummaryCard: View {
    let summary: WorkSummary
    @State private var expanded: Bool

    init(summary: WorkSummary, startsExpanded: Bool = false) {
        self.summary = summary
        _expanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            Text(WorkSummaryText.attributed(summary.text))
                .font(.callout)
                .lineLimit(expanded ? nil : 8)
                .textSelection(.enabled)
            Button(expanded ? "Ver menos" : "Ver todo") { expanded.toggle() }
                .buttonStyle(.borderless)
                .font(.callout)
        }
        .padding(.vertical, 4)
    }

    private var header: some View {
        HStack {
            Label(summary.ok ? "Resumen del día" : "Resumen del día sin hacer",
                  systemImage: summary.ok ? "text.alignleft" : "exclamationmark.triangle")
                .font(.headline)
                .foregroundStyle(summary.ok ? Color.primary : Color.orange)
            Spacer()
            Text(when).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var when: String {
        let time = summary.createdAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: WorkCalendar.zone))
        let today = WorkCalendar.day(of: Date(), in: WorkCalendar.zone)
        return summary.day == today
            ? String(localized: "Hoy, \(time)")
            : String(localized: "Ayer, \(time)")
    }
}

/// Markdown de Coordinación a texto con formato, sin enlaces ni imágenes.
enum WorkSummaryText {

    static func attributed(_ markdown: String) -> AttributedString {
        var result = AttributedString()
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, raw) in lines.enumerated() {
            var line = String(raw)
            var heading = false
            if let range = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                line.removeSubrange(range)
                heading = true
            } else if let range = line.range(of: #"^\s*[-*+]\s+"#, options: .regularExpression) {
                line.replaceSubrange(range, with: "• ")
            }
            var part = (try? AttributedString(
                markdown: line, options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            )) ?? AttributedString(line)
            let unsafe = part.runs.filter { $0.link != nil || $0.imageURL != nil }.map(\.range)
            for range in unsafe {
                part[range].link = nil
                part[range].imageURL = nil
            }
            if heading { part.font = .headline }
            if index > 0 { result.append(AttributedString("\n")) }
            result.append(part)
        }
        return result
    }

    /// Una línea sin formato para una vista previa: la primera que dice algo, sin las marcas de
    /// Markdown (títulos, viñetas, negritas, código ni enlaces). `nil` si no hay texto.
    static func plain(_ markdown: String) -> String? {
        for raw in markdown.split(separator: "\n") {
            var line = raw.trimmingCharacters(in: .whitespaces)
            line = line.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"^[-*+]\s+"#, with: "", options: .regularExpression)
            let parsed = try? AttributedString(
                markdown: line, options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            )
            let text = (parsed.map { String($0.characters) } ?? line).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { return text }
        }
        return nil
    }
}
