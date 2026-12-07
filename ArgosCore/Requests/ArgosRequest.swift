//
//  ArgosRequest.swift
//  ArgosCore
//
//  Solicitudes de Claude a Argos (`argos …` en el servidor): crear un proyecto, encolar un
//  encargo, añadir una nota a la memoria de un proyecto y abrir un proyecto. Argos las
//  muestra y SOLO actúa si el usuario acepta. Lógica pura: el contenido viene del servidor y
//  se valida aquí antes de mostrarse o de aplicarse.
//

import Foundation

struct ArgosRequest: Identifiable, Hashable, Sendable {

    enum Kind: String, CaseIterable, Sendable {
        case project, task, memory, open
    }

    enum Action: Hashable, Sendable {
        case createProject(name: String, group: String?, path: String, initGit: Bool)
        /// `reference`: nombre o ruta del proyecto tal como la pidió Claude.
        case enqueueTask(reference: String, prompt: String, commit: Bool)
        case addMemory(reference: String, kind: MemoryEntry.Kind, text: String)
        case openProject(reference: String)
    }

    /// Nombre del archivo `.req` (solo `[A-Za-z0-9]`).
    let fileID: String
    let kind: Kind
    let action: Action
    let ageSeconds: Int

    /// Único entre tipos (cada tipo tiene su carpeta).
    var id: String { "\(kind.rawValue)/\(fileID)" }
}

enum ArgosRequestRules {

    /// Una solicitud caduca a los 10 minutos (el script y Argos la ignoran).
    static let maxAge: Int = 600
    static let nameLimit = 60
    static let pathLimit = 1024
    static let promptLimit = 2000
    static let referenceLimit = 1024
    /// Solicitudes que se leen por vuelta (el resto espera).
    static let maxPending = 20

    static func isValidID(_ id: String) -> Bool {
        (1...40).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    static func isSafePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.count > 1, path.count <= pathLimit else { return false }
        guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: true).contains("..")
    }

    private static func isClean(_ text: String) -> Bool {
        !text.unicodeScalars.contains { $0.value < 0x20 && $0 != "\n" && $0 != "\t" || $0.value == 0x7f }
    }

    private static func decode(_ base64: String, limit: Int) -> String? {
        guard let data = Data(base64Encoded: base64), let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= limit, isClean(trimmed) else { return nil }
        return trimmed
    }

    private static func reference(_ field: String) -> String? {
        let text = field.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= referenceLimit, isClean(text), !text.contains("\n") else { return nil }
        return text
    }

    /// Primera línea numérica = hora del servidor; después `tipo<TAB>id<TAB>creada<TAB>campos…`
    /// (los campos de cada tipo, en `ArgosToolFiles`). Ignora lo inválido y lo caducado; las
    /// más antiguas primero y como mucho `maxPending`.
    static func parse(lines: [String]) -> [ArgosRequest] {
        var now: Int?
        var found: [(created: Int, request: ArgosRequest)] = []
        for line in lines {
            if now == nil {
                if let value = Int(line.trimmingCharacters(in: .whitespaces)) { now = value }
                continue
            }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard let now, fields.count >= 4, let kind = ArgosRequest.Kind(rawValue: fields[0]), isValidID(fields[1]),
                  let created = Int(fields[2].trimmingCharacters(in: .whitespaces)), now - created <= maxAge,
                  let action = action(kind, fields: Array(fields.dropFirst(3)))
            else { continue }
            found.append((created, ArgosRequest(fileID: fields[1], kind: kind, action: action, ageSeconds: max(0, now - created))))
        }
        return Array(found.sorted { $0.created < $1.created }.prefix(maxPending).map(\.request))
    }

    private static func action(_ kind: ArgosRequest.Kind, fields: [String]) -> ArgosRequest.Action? {
        switch kind {
        case .project:  // git, grupo, nombre, ruta
            guard fields.count == 4 else { return nil }
            let name = fields[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let path = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= nameLimit, isSafePath(path) else { return nil }
            let group = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
            return .createProject(
                name: name, group: group.isEmpty ? nil : String(group.prefix(nameLimit)), path: path, initGit: fields[0] == "1"
            )
        case .task:  // commit, proyecto, encargo (base64)
            guard fields.count == 3, let ref = reference(fields[1]), let prompt = decode(fields[2], limit: promptLimit) else { return nil }
            return .enqueueTask(reference: ref, prompt: prompt, commit: fields[0] == "1")
        case .memory:  // tipo de nota, proyecto, texto (base64)
            guard fields.count == 3, let noteKind = MemoryEntry.Kind(rawValue: fields[0]), let ref = reference(fields[1]),
                  let text = decode(fields[2], limit: MemoryEntry.maxTextLength), !text.contains("\n")
            else { return nil }
            return .addMemory(reference: ref, kind: noteKind, text: text)
        case .open:  // proyecto
            guard fields.count == 1, let ref = reference(fields[0]) else { return nil }
            return .openProject(reference: ref)
        }
    }

    // MARK: - Proyecto al que se refiere

    /// Por ruta (el proyecto cuya carpeta contiene la dada, el más específico) o por nombre
    /// (sin distinguir mayúsculas ni el grupo). `nil` si no hay uno solo.
    static func resolve(_ reference: String, in projects: [Project]) -> Project? {
        if reference.hasPrefix("/") {
            let target = normalized(reference)
            return projects
                .filter { project in
                    let root = normalized(project.path)
                    return target == root || target.hasPrefix(root + "/")
                }
                .max { $0.path.count < $1.path.count }
        }
        let wanted = reference.lowercased()
        let matches = projects.filter { $0.name.lowercased() == wanted || $0.sessionName.lowercased() == wanted }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func normalized(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    // MARK: - Texto del aviso

    static func title(for request: ArgosRequest, project: Project?) -> String {
        switch request.action {
        case .createProject(let name, _, _, _):
            return String(localized: "Claude quiere crear el proyecto «\(name)»")
        case .enqueueTask:
            return String(localized: "Claude quiere dejar un encargo en «\(project?.name ?? "?")»")
        case .addMemory:
            return String(localized: "Claude quiere anotar en la memoria de «\(project?.name ?? "?")»")
        case .openProject:
            return String(localized: "Claude quiere que veas «\(project?.name ?? "?")»")
        }
    }

    static func message(for request: ArgosRequest, project: Project?, serverName: String) -> String {
        switch request.action {
        case .createProject(_, _, let path, let initGit):
            var text = String(localized: "Se creará la carpeta \(path) en \(serverName) y se añadirá como proyecto.")
            if initGit { text += "\n" + String(localized: "También se iniciará un repositorio git.") }
            return text
        case .enqueueTask(let reference, let prompt, let commit):
            guard project != nil else { return unknownProject(reference) }
            var text = prompt + "\n\n" + String(localized: "Se añadirá a la cola y correrá en un agente aparte, en su propia rama.")
            if commit { text += " " + String(localized: "Al terminar hará commit.") }
            return text
        case .addMemory(let reference, let kind, let text):
            guard project != nil else { return unknownProject(reference) }
            return "\(kindLabel(kind)): \(text)\n\n" + String(localized: "Los agentes la recibirán al arrancar en ese proyecto.")
        case .openProject(let reference):
            return project == nil ? unknownProject(reference) : String(localized: "Se abrirá en \(serverName).")
        }
    }

    static func kindLabel(_ kind: MemoryEntry.Kind) -> String {
        switch kind {
        case .build: return String(localized: "Comando de build")
        case .convention: return String(localized: "Convención")
        case .trap: return String(localized: "Trampa conocida")
        }
    }

    private static func unknownProject(_ reference: String) -> String {
        String(localized: "No hay ningún proyecto en Argos que corresponda a «\(reference)». Solo puedes descartarla.")
    }

    /// ¿Se puede aceptar? (las que se refieren a un proyecto exigen que exista).
    static func isActionable(_ request: ArgosRequest, project: Project?) -> Bool {
        switch request.action {
        case .createProject: return true
        case .enqueueTask, .addMemory, .openProject: return project != nil
        }
    }

    /// Proyecto al que se refiere (`nil` en «crear proyecto» o si no se encuentra).
    static func project(of request: ArgosRequest, in projects: [Project]) -> Project? {
        switch request.action {
        case .createProject: return nil
        case .enqueueTask(let ref, _, _), .addMemory(let ref, _, _), .openProject(let ref): return resolve(ref, in: projects)
        }
    }
}
