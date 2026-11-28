//
//  SecretRequestResolver.swift
//  ArgosCore
//
//  De una petición del servidor (no confiable) a algo que se puede mostrar y cumplir
//  (lógica pura): el proyecto de Argos que contiene la carpeta donde se pidió y el destino
//  validado y relativo a la raíz de ese proyecto.
//

import Foundation

enum SecretRequestResolver {

    struct Resolved: Equatable, Sendable {
        let project: Project
        /// `nil` en `generate` sin destino (solo a la bóveda).
        let destination: SecretDestination?
    }

    /// El proyecto más profundo cuya carpeta contiene `directory`.
    static func project(containing directory: String, in projects: [Project]) -> Project? {
        projects
            .filter { SecretPath.relative(cwd: directory, root: $0.path) != nil }
            .max { $0.path.count < $1.path.count }
    }

    /// Proyecto y subcarpeta: primero con la carpeta lógica y, si no cuadra, con la física.
    static func locate(_ directories: [String?], in projects: [Project]) -> (project: Project, base: String)? {
        for case let directory? in directories {
            if let project = project(containing: directory, in: projects),
               let base = SecretPath.relative(cwd: directory, root: project.path) {
                return (project, base)
            }
        }
        return nil
    }

    static func resolve(_ request: SecretRequest, projects: [Project]) -> Result<Resolved, SecretDeliveryError> {
        guard let located = locate([request.workingDirectory, request.physicalDirectory], in: projects)
        else { return .failure(.notAProject) }
        let project = located.project, base = located.base
        switch request.operation {
        case .exec:
            return .success(Resolved(project: project, destination: .exec))
        case .generate where request.into.isEmpty:
            return .success(Resolved(project: project, destination: nil))
        case .request, .generate:
            switch SecretDestination.parse(request.into, base: base) {
            case .success(let destination) where destination != .exec:
                return .success(Resolved(project: project, destination: destination))
            default:
                return .failure(.invalidDestination)
            }
        }
    }
}
