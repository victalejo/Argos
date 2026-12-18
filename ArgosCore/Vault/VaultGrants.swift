//
//  VaultGrants.swift
//  ArgosCore
//
//  Concesiones de la bóveda (Argos 3.0, fase 6d): cuánto dura una aprobación, cuáles siguen
//  activas en el servidor y retirar una antes de tiempo. Y el filtro de la pestaña Secretos de
//  un proyecto: los secretos que lo alcanzan, sus solicitudes y su registro de uso.
//
//  Las concesiones las escribe `argos-secret grant` (firmadas con la clave del MAC); aquí solo
//  se leen su nombre, caducidad y usos (la firma no sale) y se borra un archivo para retirarla:
//  sin tocar el script, que comparten versiones publicadas de las tres apps.
//

import Foundation

/// Lo que se ofrece al aprobar que un agente use un secreto.
enum VaultGrantChoice: String, CaseIterable, Sendable, Identifiable {
    /// Un solo uso (caduca a los 10 minutos si no se usa).
    case once
    case hour
    /// Todos los usos dentro del alcance del secreto durante 30 días.
    case month

    var id: String { rawValue }

    var uses: VaultGrantUses { self == .once ? .once : .time }

    var duration: TimeInterval {
        switch self {
        case .once: return VaultGrantUses.onceValidity
        case .hour: return 3600
        case .month: return 30 * 24 * 3600
        }
    }

    var title: String {
        switch self {
        case .once: return String(localized: "Permitir una vez")
        case .hour: return String(localized: "Durante 1 hora")
        case .month: return String(localized: "Durante 30 días")
        }
    }

    /// Lo que supone, para la ayuda del botón.
    var help: String {
        switch self {
        case .once: return String(localized: "El agente puede usarlo una vez en los próximos 10 minutos.")
        case .hour: return String(localized: "Los agentes dentro de su alcance pueden usarlo sin preguntarte durante 1 hora.")
        case .month: return String(localized: "Los agentes dentro de su alcance pueden usarlo sin preguntarte durante 30 días. Puedes retirarlo antes desde Secretos.")
        }
    }
}

/// Una concesión vigente en el servidor.
struct VaultGrant: Equatable, Sendable, Identifiable {
    let name: String
    let expires: Date
    let uses: VaultGrantUses
    var id: String { name }

    var label: String {
        switch uses {
        case .once: return String(localized: "1 uso")
        case .time: return String(localized: "hasta \(expires.formatted(date: .abbreviated, time: .shortened))")
        }
    }
}

enum VaultGrants {

    private static var directory: String { "$HOME/\(VaultScript.directory)/grants" }

    /// Una línea `ARGOS_VAULT_GRANT <nombre> <caducidad> <usos>` por concesión y
    /// `ARGOS_VAULT_GRANTS_END` al final. Solo lectura.
    static var listCommand: String {
        ShellQuoting.posixShell("""
        d="\(directory)"
        for f in "$d"/*; do
          [ -f "$f" ] && [ ! -L "$f" ] || continue
          n=${f##*/}
          case $n in *.tmp) continue ;; esac
          printf 'ARGOS_VAULT_GRANT %s %s %s\\n' "$n" "$(sed -n 's/^expires=//p' "$f" | head -n 1)" "$(sed -n 's/^uses=//p' "$f" | head -n 1)"
        done
        echo ARGOS_VAULT_GRANTS_END
        """)
    }

    /// Retira una concesión: el agente volverá a pedir aprobación. `nil` si el nombre no vale.
    static func revokeCommand(name: String) -> String? {
        guard VaultSecretName.isValid(name) else { return nil }
        return "rm -f -- \"\(directory)/\(name)\" && echo ARGOS_VAULT_GRANT_REVOKED"
    }

    /// Las vigentes (`now`), por nombre. `nil` si la salida se cortó.
    static func parse(_ output: String, now: Date = Date()) -> [VaultGrant]? {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.contains("ARGOS_VAULT_GRANTS_END") else { return nil }
        return lines.compactMap { (line: String) -> VaultGrant? in
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count == 4, parts[0] == "ARGOS_VAULT_GRANT", VaultSecretName.isValid(parts[1]),
                  let expires = Int(parts[2]), let uses = VaultGrantUses(rawValue: parts[3]) else { return nil }
            let date = Date(timeIntervalSince1970: TimeInterval(expires))
            guard date > now else { return nil }
            return VaultGrant(name: parts[1], expires: date, uses: uses)
        }
        .sorted { $0.name < $1.name }
    }
}

/// La pestaña Secretos de un proyecto: lo de la bóveda que toca a esa carpeta.
struct VaultProjectFilter: Equatable, Sendable {
    let name: String
    /// Carpeta del proyecto tal como está en `projects.json` (`~/x` o absoluta).
    let path: String

    /// Los secretos globales y los que tienen este proyecto en su alcance.
    func includes(_ secret: VaultSecretSummary) -> Bool {
        switch secret.meta.scope {
        case .global: return true
        case .projects(let paths): return paths.contains { AgentFolderMatch.same($0, path) }
        }
    }

    func includes(_ request: VaultApprovalRequest) -> Bool {
        request.isInside(projectPath: path)
    }

    /// Usos desde dentro de la carpeta del proyecto (o de una subcarpeta).
    func includes(_ entry: VaultAuditEntry) -> Bool {
        Self.isInside(directory: entry.directory, projectPath: path)
    }

    /// ¿Está `directory` (absoluta, la del servidor) dentro de `projectPath`?
    static func isInside(directory: String, projectPath: String) -> Bool {
        let path = AgentFolderMatch.normalized(projectPath)
        if path.hasPrefix("~/") {
            let relative = "/" + path.dropFirst(2)
            return directory.hasSuffix(relative) || directory.contains(relative + "/")
        }
        return directory == path || directory.hasPrefix(path + "/")
    }
}
