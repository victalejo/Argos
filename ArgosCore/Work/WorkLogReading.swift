//
//  WorkLogReading.swift
//  ArgosCore
//
//  Lee lo que imprime `argos-work` (lógica pura): las páginas de `list` y la línea de
//  estado que va en el sondeo. Todo viene del servidor: cada evento pasa por
//  `WorkEvent.decode` con su ruta, y lo que no cuadra se cuenta y se descarta.
//

import Foundation

/// Una página de `argos-work list`.
struct WorkLogPage: Equatable, Sendable {
    var events: [WorkEvent]
    /// Último seq leído: la siguiente página empieza aquí.
    var cursor: Int
    /// Identidad del log del servidor (cambia si se rehace).
    var epoch: String
    /// Líneas que no eran un evento válido de esta versión.
    var rejected: Int
    /// El cursor pedido no existe en ese servidor (log rehecho): hay que volver a leer desde 0.
    var reset: Bool
}

/// Estado del log de un servidor (sección `work` del sondeo).
struct WorkLogStatus: Equatable, Sendable {
    /// Último seq del servidor: si es mayor que el cursor de la app, hay eventos nuevos.
    var seq: Int
    /// Identidad del log del servidor: si cambia, el cursor de la app ya no vale.
    var epoch: String
    /// Eventos escritos aquí que aún no llegaron al central.
    var pending: Int
    var hubConfigured: Bool
    var lastSync: Date?
    /// Último fallo de sincronización (texto del servidor, ya en una línea).
    var syncError: String?
    /// En este servidor vive la oficina (su lector de WhatsApp y sus fuentes).
    var hasOffice = false
}

enum WorkLogReading {

    static func page(_ output: String) -> WorkLogPage? {
        var events: [WorkEvent] = []
        var rejected = 0
        var cursor: (Int, String)?
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("E ") {
                let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
                guard parts.count == 4, Int(parts[1]) != nil,
                      case .success(let event) = WorkEvent.decode(Data(parts[3].utf8), path: String(parts[2]))
                else { rejected += 1; continue }
                events.append(event)
            } else if line.hasPrefix("ARGOS_WORK_CURSOR ") {
                let fields = line.dropFirst("ARGOS_WORK_CURSOR ".count).split(separator: " ")
                guard fields.count == 2, let value = Int(fields[0]), value >= 0, isEpoch(fields[1]) else { continue }
                cursor = (value, String(fields[1]))
            } else if let total = number(after: "ARGOS_WORK_RESET ", in: line) {
                return WorkLogPage(events: [], cursor: total, epoch: "", rejected: 0, reset: true)
            }
        }
        guard let cursor else { return nil }
        return WorkLogPage(events: events, cursor: cursor.0, epoch: cursor.1, rejected: rejected, reset: false)
    }

    /// `ARGOS_WORK_STATUS <seq> <pendientes> <central 0|1> <último sync> <época>` y, si lo hay,
    /// `ARGOS_WORK_SYNC_ERROR <texto>`. `nil` sin la línea de estado (script sin instalar).
    static func status(_ lines: [String]) -> WorkLogStatus? {
        var status: WorkLogStatus?
        var error: String?
        var office = false
        for line in lines {
            if line.hasPrefix("ARGOS_WORK_STATUS ") {
                let fields = line.dropFirst("ARGOS_WORK_STATUS ".count).split(separator: " ")
                guard fields.count == 5, let seq = Int(fields[0]), let pending = Int(fields[1]),
                      let hub = Int(fields[2]), let synced = Int(fields[3]), seq >= 0, pending >= 0, isEpoch(fields[4])
                else { continue }
                status = WorkLogStatus(seq: seq, epoch: String(fields[4]), pending: pending, hubConfigured: hub == 1,
                                       lastSync: synced > 0 ? Date(timeIntervalSince1970: TimeInterval(synced)) : nil)
            } else if line == "ARGOS_OFFICE_HERE" {
                office = true
            } else if line.hasPrefix("ARGOS_WORK_SYNC_ERROR ") {
                let text = String(line.dropFirst("ARGOS_WORK_SYNC_ERROR ".count).prefix(300))
                error = text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f } ? nil : text
            }
        }
        status?.syncError = error
        status?.hasOffice = office
        return status
    }

    private static func isEpoch(_ text: Substring) -> Bool {
        (1...64).contains(text.count) && text.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    private static func number(after prefix: String, in line: Substring) -> Int? {
        guard line.hasPrefix(prefix), let value = Int(line.dropFirst(prefix.count)), value >= 0 else { return nil }
        return value
    }
}
