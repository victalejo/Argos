//
//  OfficeServerReach.swift
//  ArgosCore
//
//  Qué puede hacer «Conectar servidores» mientras ningún servidor tiene la oficina. El botón
//  solo conecta los servidores que aún no se conectaron: con todos conectados no haría nada,
//  así que la vista explica entonces por qué no aparece (p. ej. el servidor se añadió con
//  otro usuario que el de la oficina).
//

import Foundation

enum OfficeServerReach: Equatable {
    /// Queda algún servidor sin conectar: el botón los conecta.
    case connect
    /// Alguno se está conectando: su primer sondeo dirá si la tiene.
    case connecting
    /// Ya se conectaron (o se intentó) todos y ninguno la tiene.
    case exhausted

    /// `states`: el estado de carga de cada servidor que la app puede conectar.
    static func of(_ states: [SessionsLoadState]) -> OfficeServerReach {
        if states.contains(where: { if case .idle = $0 { return true } else { return false } }) {
            return .connect
        }
        if states.contains(where: \.isBusy) { return .connecting }
        return .exhausted
    }
}
