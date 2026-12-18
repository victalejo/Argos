//
//  WorkTask.swift
//  ArgosCore
//
//  Una tarea de Argos 3.0: trabajo pendiente de un proyecto, con su estado y su origen. Es
//  el resultado de plegar los eventos del log (`WorkFold`), nunca algo que se edite en sitio.
//  Las ejecuciones con agentes (`runs`) salen de los eventos `run.*` del mismo log y la
//  respuesta a quien la pidió (`reply`), de los `reply.*`.
//

import Foundation

struct WorkTask: Identifiable, Hashable, Sendable {

    enum State: String, CaseIterable, Sendable {
        /// `review`: un agente terminó con dudas (o sin comprobarlo) y espera que la revises.
        case pending, running, blocked, review, done, dropped

        /// Cuenta como trabajo abierto (Hoy, Pendientes).
        var isOpen: Bool { self != .done && self != .dropped }
    }

    enum Priority: String, CaseIterable, Sendable {
        case low, normal, high
    }

    enum Assignee: String, Sendable {
        case me, agent
    }

    /// Proyecto de la tarea: el `id` del proyecto en `projects.json` de su servidor (el mismo
    /// para todos los dispositivos), el nodo que lo aloja y su nombre para mostrar.
    struct ProjectRef: Hashable, Sendable {
        var id: UUID
        var node: String
        var name: String
    }

    /// Fecha límite: día y, si se dio, hora, en la zona de quien la puso.
    struct Due: Hashable, Sendable {
        /// `AAAA-MM-DD`.
        var day: String
        /// `HH:MM` o `nil` (todo el día).
        var time: String?
        var zone: String
    }

    /// De dónde salió: a mano o de una fuente (WhatsApp, Gmail, un agente).
    struct Source: Hashable, Sendable {
        var kind: String
        /// Id del mensaje o hilo de origen.
        var ref: String?
        /// Quién lo pidió.
        var from: String?
        /// Cita literal y corta del mensaje.
        var quote: String?
        /// Chat, grupo o cuenta donde llegó.
        var chat: String? = nil
        /// Id estable del chat (WhatsApp): lo que nombra una política `trust.source`, porque el
        /// nombre lo puede cambiar cualquiera del grupo.
        var chatID: String? = nil
        /// Buzón donde llegó (correo): desde él sale la respuesta.
        var account: String? = nil
    }

    struct Comment: Hashable, Sendable {
        var id: ULID
        var at: Date
        var by: WorkEvent.Actor
        var text: String
    }

    let id: ULID
    var title: String
    var notes: String
    var project: ProjectRef?
    var state: State
    var blockedReason: String?
    var priority: Priority?
    var due: Due?
    var recurrence: WorkRecurrence?
    var assignee: Assignee
    var source: Source?
    var createdAt: Date
    var createdBy: WorkEvent.Actor
    var updatedAt: Date
    var comments: [Comment]
    /// Ejecuciones con agentes, de la más antigua a la más reciente.
    var runs: [WorkRun] = []
    /// Respuesta a quien la pidió (`reply.*`), si Comunicación o el usuario la empezaron.
    var reply: WorkReply? = nil
    /// Acuse de recibo que se envió al chat de origen al aceptarla (`reply.acked`).
    var ack: WorkAck? = nil
}
