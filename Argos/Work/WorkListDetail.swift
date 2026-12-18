//
//  WorkListDetail.swift
//  Argos
//
//  Hoy, Bandeja y Pendientes en la ventana de Argos: la lista de tareas de siempre con la
//  vista fijada por la barra lateral (y la de un proyecto, en su pestaña Tareas).
//

import SwiftUI

struct WorkListDetail: View {
    @Bindable var model: ArgosAppModel
    let filter: WorkTaskFilter
    /// Pendientes · Hechas comparten vista.
    let choices: [WorkTaskFilter]
    /// Cambia al pasar de una vista a otra: la lista empieza de cero (sin el detalle abierto).
    let identity: String

    init(model: ArgosAppModel, destination: MainDestination) {
        self.model = model
        self.filter = destination.taskFilter ?? .today
        self.identity = destination.storageName ?? "today"
        self.choices = destination == .pending ? [.open, .done] : []
    }

    init(model: ArgosAppModel, projectID: UUID) {
        self.model = model
        self.filter = .project(projectID)
        self.identity = "project-\(projectID.uuidString)"
        self.choices = []
    }

    var body: some View {
        WorkBoardView(
            store: model.workLog,
            projects: model.workProjects,
            filter: filter,
            openRequest: $model.linkOpenRequest,
            showsFilterBar: false,
            choices: choices,
            createRequest: $model.newTaskRequested,
            onOpenInbox: { model.destination = .inbox },
            attention: filter == .today || filter == .inbox ? model.attentionItems : [],
            onOpenAttention: { (item: AttentionItem) in model.openAttention(item) },
            onOpenOffice: { model.destination = .office },
            hubCandidates: { model.workHubCandidates() },
            launcher: { (task: WorkTask) in model.workLaunchTarget(for: task) },
            replier: { () -> (any WorkTransport)? in model.officeReplyTransport() }
        )
        .id(identity)
    }
}
