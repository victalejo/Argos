//
//  WeeklyReportView.swift
//  ArgosUI
//
//  «Informe semanal» (Mac e iPhone/iPad): el resumen corto de los últimos 7 días y, debajo,
//  el detalle de cada tema.
//

import SwiftUI

struct WeeklyReportView: View {
    @Bindable var model: WeeklyReportModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let report = model.report {
                summary(report)
                detail(report)
                if model.isPartial {
                    Text("Faltó leer algo del servidor: el informe puede estar incompleto.")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else if let error = model.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red)
            } else {
                ProgressView().controlSize(.small)
            }
            Button { Task { await model.load() } } label: { Label("Actualizar informe", systemImage: "arrow.clockwise") }
                .disabled(model.isLoading)
        }
        .task { await model.load() }
    }

    private func summary(_ report: WeeklyReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(report.summaryLines.enumerated()), id: \.offset) { (_: Int, line: String) in
                Text(verbatim: line).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            #if os(macOS)
            ShareLink(item: report.plainText) { Label("Compartir", systemImage: "square.and.arrow.up") }
            #else
            ShareLink(item: report.plainText) { Label("Compartir", systemImage: "square.and.arrow.up") }
            #endif
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    @ViewBuilder
    private func detail(_ report: WeeklyReport) -> some View {
        if !report.progressed.isEmpty {
            block("Avances") {
                ForEach(report.progressed) { (item: WeeklyReport.Progress) in
                    row(item.name, "\(item.commits) commits · \(item.doneTasks) encargos")
                }
            }
        }
        if !report.costs.isEmpty {
            block("Lo que más costó") {
                ForEach(report.costs) { (item: WeeklyReport.Cost) in
                    row(item.name, "\(WeeklyReport.money(item.cost)) · \(Int((item.share * 100).rounded())) %")
                }
            }
        }
        if !report.stuckAgents.isEmpty {
            block("Agentes atascados") { ForEach(report.stuckAgents) { problemRow($0) } }
        }
        if !report.blockedTasks.isEmpty {
            block("Encargos bloqueados") { ForEach(report.blockedTasks) { problemRow($0) } }
        }
    }

    private func block<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(verbatim: title).font(.callout)
            Spacer(minLength: 6)
            Text(verbatim: value).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func problemRow(_ problem: WeeklyReport.Problem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(problem.title) · \(problem.project)").font(.callout)
            if let reason = problem.reason {
                Text(reason.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
