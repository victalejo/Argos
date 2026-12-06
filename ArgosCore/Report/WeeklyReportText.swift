//
//  WeeklyReportText.swift
//  ArgosCore
//
//  El resumen corto del informe semanal: una frase por tema, con reglas fijas.
//

import Foundation

extension WeeklyReport {

    static func money(_ value: Double) -> String { String(format: "$%.2f", value) }

    /// Una frase por tema (avances, coste, atascos, bloqueos).
    var summaryLines: [String] {
        [progressLine, costLine, stuckLine, blockedLine]
    }

    /// Texto para copiar o compartir.
    var plainText: String {
        ([String(localized: "Informe semanal de Argos")] + summaryLines).joined(separator: "\n")
    }

    private func names(_ values: [String], total: Int) -> String {
        let shown = values.prefix(Self.listed).joined(separator: ", ")
        let rest = total - min(total, Self.listed)
        return rest > 0 ? String(localized: "\(shown) y \(String(rest)) más") : shown
    }

    var progressLine: String {
        guard !progressed.isEmpty else { return String(localized: "Esta semana no hubo avances registrados (ni commits ni encargos terminados).") }
        let list = names(progressed.map { item -> String in
            String(localized: "\(item.name) (\(String(item.commits)) commits, \(String(item.doneTasks)) encargos)")
        }, total: progressed.count)
        return progressed.count == 1
            ? String(localized: "Avanzó 1 proyecto: \(list).")
            : String(localized: "Avanzaron \(String(progressed.count)) proyectos: \(list).")
    }

    var costLine: String {
        guard hasUsage, let top = costs.first else {
            return String(localized: "Sin datos de uso de tokens esta semana.")
        }
        let percent = String(Int((top.share * 100).rounded()))
        return String(localized: "Lo que más costó fue \(top.name): \(Self.money(top.cost)) de \(Self.money(totalCost)) (\(percent) %), en precios de API.")
    }

    private func problems(_ items: [Problem]) -> String {
        names(items.map { "«\($0.title)» (\($0.project))" }, total: items.count)
    }

    var stuckLine: String {
        guard !stuckAgents.isEmpty else { return String(localized: "Ningún agente se atascó.") }
        return stuckAgents.count == 1
            ? String(localized: "Se atascó 1 agente: \(problems(stuckAgents)).")
            : String(localized: "Se atascaron \(String(stuckAgents.count)) agentes: \(problems(stuckAgents)).")
    }

    var blockedLine: String {
        guard !blockedTasks.isEmpty else { return String(localized: "No hay encargos bloqueados.") }
        return blockedTasks.count == 1
            ? String(localized: "Quedó bloqueado 1 encargo: \(problems(blockedTasks)).")
            : String(localized: "Quedaron bloqueados \(String(blockedTasks.count)) encargos: \(problems(blockedTasks)).")
    }
}
