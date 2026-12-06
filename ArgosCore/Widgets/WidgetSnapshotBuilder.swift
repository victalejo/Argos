//
//  WidgetSnapshotBuilder.swift
//  ArgosCore
//
//  Construye el `WidgetSnapshot` con lo que la app ya sondea (estado de Claude en tmux de
//  cada servidor) y los CI vigilados. No añade sondeos. Lógica pura.
//

import Foundation

enum WidgetSnapshotBuilder {

    struct ServerInput: Sendable {
        let name: String
        let projects: [Project]
        let claude: ClaudeActivitySnapshot
    }

    /// Sesiones de tmux con Claude trabajando o esperando, por proyecto (una entrada por
    /// proyecto y estado aunque tenga varias ventanas).
    static func make(
        servers: [ServerInput], previousCI: [WidgetSnapshot.Entry], newCI: [WidgetSnapshot.Entry] = [],
        hidesNames: Bool, now: Date = Date()
    ) -> WidgetSnapshot {
        var entries: [WidgetSnapshot.Entry] = []
        var seen: Set<String> = []
        for server in servers {
            for pane in server.claude.panes {
                let kind: WidgetSnapshot.Entry.Kind
                switch pane.activity {
                case .waiting: kind = .needsYou
                case .working: kind = .running
                case .done: continue
                }
                let project = server.projects.first { $0.sessionName == pane.session }?.name ?? pane.session
                let entry = WidgetSnapshot.Entry(
                    kind: kind, project: hidesNames ? "" : clean(project), server: hidesNames ? "" : clean(server.name)
                )
                // Con nombres ocultos todo se parece: se cuentan los paneles, no los proyectos.
                let key = hidesNames ? "\(entry.id)|\(pane.paneID)" : entry.id
                if seen.insert(key).inserted { entries.append(entry) }
            }
        }
        // Los que te necesitan, primero.
        entries.sort { ($0.kind == .needsYou ? 0 : 1) < ($1.kind == .needsYou ? 0 : 1) }
        let ci = (newCI + previousCI).reduce(into: [WidgetSnapshot.Entry]()) { list, entry in
            // El resultado más reciente de cada proyecto manda.
            if !list.contains(where: { $0.project == entry.project && $0.server == entry.server }) { list.append(entry) }
        }
        let visibleCI = ci.prefix(WidgetSnapshot.maxCIEntries).map { entry in
            hidesNames ? WidgetSnapshot.Entry(kind: entry.kind, project: "", server: "") : entry
        }
        return WidgetSnapshot(updatedAt: now, hidesNames: hidesNames, entries: entries + visibleCI)
    }

    static func ciEntry(_ result: CIResult, serverName: String) -> WidgetSnapshot.Entry {
        WidgetSnapshot.Entry(
            kind: result.state == .success ? .ciPassed : .ciFailed, project: clean(result.watch.name), server: clean(serverName)
        )
    }

    /// Una línea y con tope (los nombres vienen del servidor).
    static func clean(_ text: String) -> String {
        String(PromptText.singleLine(text).trimmingCharacters(in: .whitespaces).prefix(60))
    }
}
