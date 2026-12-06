//
//  AgentActivityAttributes.swift
//  ArgosCore/Widgets/Shared
//
//  Atributos de la Live Activity de los agentes (solo iOS). Compartido con la extensión.
//

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

struct AgentActivityAttributes: ActivityAttributes {
    typealias ContentState = AgentActivityState
}
#endif
