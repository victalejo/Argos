//
//  VaultLongUnlock.swift
//  ArgosCore
//
//  «Desbloqueo largo de puesto» (Argos 3.0): la bóveda de la oficina puede quedar
//  desbloqueada 30 días para que los puestos trabajen sin nadie delante. Es el desbloqueo de
//  siempre (misma clave de trabajo, mismo script) con otra caducidad, y solo se permite si
//  TODOS los secretos de esa bóveda están marcados como de oficina: así nunca deja usables
//  durante un mes secretos de proyectos. Se hace desde el iPhone, con Face ID. Lógica pura.
//

import Foundation

enum VaultLongUnlock {

    static let duration: TimeInterval = 30 * 24 * 3600

    enum Eligibility: Equatable, Sendable {
        case allowed
        /// Sin secretos no tiene sentido (y no se sabría qué quedaría abierto).
        case empty
        /// Estos secretos no son de oficina.
        case notOffice([String])
    }

    /// «hasta las 18:30» o, si falta más de un día, «hasta el 15 ene, 18:30».
    static func untilText(_ until: Date, now: Date = Date()) -> String {
        if until.timeIntervalSince(now) < 24 * 3600 {
            return String(localized: "Los agentes pueden usarla hasta las \(until.formatted(date: .omitted, time: .shortened))")
        }
        let day = until.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        return String(localized: "Los agentes pueden usarla hasta el \(day)")
    }

    static func eligibility(_ secrets: [VaultSecretSummary]) -> Eligibility {
        guard !secrets.isEmpty else { return .empty }
        let others = secrets.filter { !$0.meta.isOffice }.map(\.name).sorted()
        return others.isEmpty ? .allowed : .notOffice(others)
    }
}
