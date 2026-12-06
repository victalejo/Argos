//
//  ArgosWidgetsBundle.swift
//  ArgosWidgets
//
//  Extensión de widgets de Argos para iPhone/iPad: el estado de los agentes y lo que «te
//  necesita» en la pantalla de inicio y de bloqueo, y la Live Activity de los agentes en
//  curso. Solo lee el `WidgetSnapshot` que deja la app en el grupo de apps.
//

import SwiftUI
import WidgetKit

@main
struct ArgosWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ArgosStatusWidget()
        AgentLiveActivityWidget()
    }
}
