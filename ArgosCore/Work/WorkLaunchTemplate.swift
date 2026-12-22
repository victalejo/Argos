//
//  WorkLaunchTemplate.swift
//  ArgosCore
//
//  Plantilla de lanzamiento de un proyecto en su nodo (Argos 3.0, fase 3, lógica pura). Para
//  que el nodo lance una tarea sin la app (a una hora, con una orden firmada) necesita el
//  lanzador del agente, que construye Swift; como las tareas programadas de la 2.x
//  (`ClaudeScheduleScripts`), la app deja en `~/.config/argos/work/launch/<proyecto>/<variante>/`:
//   - `launch.tpl`: worktree + lanzador con un id de agente centinela y sus datos en
//     `$ARGOS_META_B64`;
//   - `meta.tpl`: esos datos (JSON) con huecos `@@RUN@@`, `@@NOW@@` y título `@@TITLE@@`;
//   - `send.tpl`: la entrega por la FIFO con la línea en `@@LINE_B64@@`;
//   - `task.tpl`: el `meta` del encargo, con `@@RUN@@`, `@@TASK@@`, `@@WRUN@@` y `title=@@TITLE@@`;
//   - `config`: la clave del proyecto para el despachador.
//  Con más de un motor (paso 3 de los motores, argos-work 8), el primero va en esas plantillas
//  y cada uno de los demás en `<motor>.launch.tpl`, `<motor>.meta.tpl` y `<motor>.send.tpl`; el
//  `task.tpl` lleva `engines=` y el despachador elige al lanzar (`pick_engine`). El nodo sabe
//  de qué motor es cada plantilla por el `engine` de su meta (Codex recibe el texto también en
//  base64, `argos_b64`).
//  La variante son 12 hex del SHA-256 de las plantillas: la orden firmada la nombra, y el nodo
//  comprueba que lo que tiene es justo eso antes de lanzar. Motores, modelo, esfuerzo y modo de
//  permisos van dentro (otra elección = otra variante; con solo Claude, la de siempre). El nodo
//  solo sustituye valores sin caracteres especiales (hex, ULID, UUID, fecha ISO, base64) y
//  reescribe la línea del título.
//

import CryptoKit
import Foundation

enum WorkLaunchTemplate {

    static let directoryRelativePath = ".config/argos/work/launch"
    static let keysRelativePath = ".config/argos/work/keys"
    static let runPlaceholder = "@@RUN@@"
    static let titlePlaceholder = "@@TITLE@@"
    static let taskPlaceholder = "@@TASK@@"
    static let workRunPlaceholder = "@@WRUN@@"
    static let lineB64Placeholder = "@@LINE_B64@@"
    static let variantPattern = "^[0-9a-f]{12}$"
    /// Días que se conserva una variante que ya no se usa.
    static let keepDays = 30

    /// Lanzador, meta del agente y entrega de un motor.
    struct EngineFiles: Equatable {
        let engine: AgentEngine
        let launch: String
        let meta: String
        let send: String
    }

    struct Files: Equatable {
        let variant: String
        let config: String
        let launch: String
        let meta: String
        let send: String
        let task: String
        /// Los demás motores entre los que elige el despachador (vacío: solo el de las plantillas base).
        var others: [EngineFiles] = []

        /// Motor de las plantillas base: el que lanza un despachador que no sabe elegir.
        var engine: AgentEngine

        var named: [(name: String, content: String)] {
            [("launch.tpl", launch), ("meta.tpl", meta), ("send.tpl", send), ("task.tpl", task)]
                + others.flatMap { other in
                    [("\(other.engine.rawValue).launch.tpl", other.launch), ("\(other.engine.rawValue).meta.tpl", other.meta),
                     ("\(other.engine.rawValue).send.tpl", other.send)]
                }
                + [("config", config)]
        }
    }

    /// Un motor con su binario en el nodo.
    struct Engine: Equatable, Sendable {
        let engine: AgentEngine
        let path: String
    }

    static func make(project: Project, claudePath: String, permissionMode: ClaudeAgentCommand.PermissionMode,
                     modelChoice: ClaudeTaskModelChoice) throws -> Files {
        try make(project: project, engines: [Engine(engine: .claude, path: claudePath)], permissionMode: permissionMode,
                 modelChoice: modelChoice)
    }

    /// `engines`: los motores del encargo con su binario, el primero en las plantillas base. El
    /// modelo y el esfuerzo de la lista solo valen con Claude solo (en automático, cada motor
    /// con el suyo por defecto, como los encargos).
    static func make(project: Project, engines: [Engine], permissionMode: ClaudeAgentCommand.PermissionMode,
                     modelChoice: ClaudeTaskModelChoice) throws -> Files {
        guard let first = engines.first else { throw PersistentAgentError.claudeMissing }
        let sentinel = ClaudeScheduleScripts.sentinelAgentID
        let folder = (project.path as NSString).lastPathComponent
        let parent = (project.path as NSString).deletingLastPathComponent
        let worktree = "\(parent)/\(folder)-encargo-\(runPlaceholder)"
        let branch = "argos/encargo-\(runPlaceholder)"
        let modelChoice = engines.map(\.engine) == [.claude] ? modelChoice : .default
        let scripts = try engines.map {
            try engineFiles($0, worktree: worktree, permissionMode: permissionMode, modelChoice: modelChoice)
        }
        let worktreeCommand = GitWorktreeCommands.add(GitWorktreeRequest(
            repository: project.path, branch: branch, createsBranch: true, base: "HEAD", path: worktree
        ))
        let launch = "\(worktreeCommand) </dev/null >/dev/null 2>&1 || exit 1\n" + scripts[0].launch
        let others = scripts.dropFirst().map {
            EngineFiles(engine: $0.engine, launch: "\(worktreeCommand) </dev/null >/dev/null 2>&1 || exit 1\n" + $0.launch,
                        meta: $0.meta, send: $0.send)
        }

        var request = ClaudeTaskRequest(prompt: "", session: project.sessionName, window: 0)
        request.target = .agent(id: sentinel, worktree: worktree, branch: branch)
        request.customTitle = titlePlaceholder
        request.permissionMode = permissionMode
        request.modelChoice = modelChoice
        request.engine = first.engine
        request.engines = engines.count > 1 ? engines.map(\.engine) : []
        request.commit = true
        // `review_push=1` en la plantilla: el nodo quita la línea si la orden no pide subir.
        request.push = true
        request.source = "work"
        request.reference = taskPlaceholder
        request.extraMeta = ["work_task": taskPlaceholder, "work_run": workRunPlaceholder]
        // El revisor usa ese `claude` (sin él, el despachador lo busca).
        if let claude = engines.first(where: { $0.engine == .claude }) { request.extraMeta["claude"] = claude.path }
        let task = request.metaText(directory: project.path)

        let config = "v=1\nkey=\(ClaudeUsageProjects.key(forPath: project.path))\nproject=\(project.id.uuidString.lowercased())\n"
        let parts = [launch, scripts[0].meta, scripts[0].send, task] + others.flatMap { [$0.launch, $0.meta, $0.send] }
        return Files(variant: variant(parts), config: config, launch: launch, meta: scripts[0].meta, send: scripts[0].send,
                     task: task, others: others, engine: first.engine)
    }

    /// Lanzador (sin el worktree), meta y entrega del agente de ese motor, con huecos.
    private static func engineFiles(_ engine: Engine, worktree: String, permissionMode: ClaudeAgentCommand.PermissionMode,
                                    modelChoice: ClaudeTaskModelChoice) throws -> EngineFiles {
        let sentinel = ClaudeScheduleScripts.sentinelAgentID
        let fixedDate = Date(timeIntervalSinceReferenceDate: 0)
        let claude = engine.engine == .claude
        let agentMeta = PersistentAgentMeta(
            workingDirectory: worktree, title: titlePlaceholder, createdAt: fixedDate,
            permissionMode: permissionMode.rawValue,
            model: claude ? modelChoice.model?.rawValue : nil, effort: claude ? modelChoice.effort?.rawValue : nil,
            engine: engine.engine.storedValue
        )
        let metaJSON = String(decoding: try JSONEncoder.projects.encode(agentMeta), as: UTF8.self)
        let metaB64 = Data(metaJSON.utf8).base64EncodedString()
        let meta = metaJSON.replacingOccurrences(of: ISO8601DateFormatter().string(from: fixedDate),
                                                 with: ClaudeScheduleScripts.nowPlaceholder) + "\n"
        let launcher: String
        if let other = try EngineAgentRunner.launch(engine: engine.engine, id: sentinel, meta: agentMeta, path: engine.path) {
            launcher = other
        } else {
            let invocation = ClaudeAgentCommand.persistent(
                claudePath: engine.path, sessionID: sentinel, resume: false, permissionMode: permissionMode, modelChoice: modelChoice
            )
            launcher = try PersistentAgentScript.launch(id: sentinel, meta: agentMeta, claudeInvocation: invocation)
        }
        let launch = launcher.replacingOccurrences(of: "'\(metaB64)'", with: "\"$ARGOS_META_B64\"") + "\n"
        let marker = "ARGOS_WORK_LINE_PLACEHOLDER"
        let markerB64 = Data((marker + "\n").utf8).base64EncodedString()
        let send = PersistentAgentScript.send(id: sentinel, line: marker)
            .replacingOccurrences(of: markerB64, with: lineB64Placeholder) + "\n"
        return EngineFiles(engine: engine.engine, launch: launch, meta: meta, send: send)
    }

    /// 12 hex del SHA-256 de las plantillas separadas por un byte 0 (el nodo lo repite igual).
    static func variant(launch: String, meta: String, send: String, task: String) -> String {
        variant([launch, meta, send, task])
    }

    /// Base (lanzador, meta, entrega, encargo) y, por cada motor más, lanzador, meta y entrega.
    static func variant(_ parts: [String]) -> String {
        var data = Data()
        for (index, part) in parts.enumerated() {
            if index > 0 { data.append(0) }
            data.append(Data(part.utf8))
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(12).description
    }

    /// Script (por stdin a `sh -s`) que deja la plantilla y la clave pública de este dispositivo
    /// en el nodo: todo en base64, sin heredocs. Imprime `ARGOS_WORK_LAUNCH_READY <variante>`.
    static func installScript(files: Files, projectID: UUID, signer: any WorkSigner, device: String,
                              deviceName: String, now: Date = Date()) -> String {
        let project = projectID.uuidString.lowercased()
        let base = "$HOME/\(directoryRelativePath)/\(project)"
        let dir = "\(base)/\(files.variant)"
        let keys = "$HOME/\(keysRelativePath)"
        func b64(_ text: String) -> String { ShellQuoting.singleQuoted(Data(text.utf8).base64EncodedString()) }
        let info = "device=\(clean(device))\nname=\(clean(deviceName))\nadded=\(ISO8601DateFormatter().string(from: now))\n"
        var lines = [
            "set -u",
            "umask 077",
            "d=\"\(dir)\"",
            "if [ ! -f \"$d/config\" ]; then",
            "  t=\"$d.tmp.$$\"",
            "  rm -rf \"$t\" && mkdir -p \"$t\" || exit 1",
        ]
        for (name, content) in files.named {
            lines.append("  printf '%s' \(b64(content)) | base64 -d > \"$t/\(name)\" || exit 1")
        }
        lines += [
            "  rm -rf \"$d\" && mv \"$t\" \"$d\" || exit 1",
            "fi",
            "touch \"$d\"",
            "find \"\(base)\" -mindepth 1 -maxdepth 1 -type d -mtime +\(keepDays) ! -name '\(files.variant)' -exec rm -rf {} + 2>/dev/null",
            "k=\"\(keys)\"",
            "mkdir -p \"$k\" || exit 1",
            "printf '%s' \(b64(signer.publicKeyPEM)) | base64 -d > \"$k/\(signer.keyID).pem.tmp\" && mv -f \"$k/\(signer.keyID).pem.tmp\" \"$k/\(signer.keyID).pem\" || exit 1",
            "[ -f \"$k/\(signer.keyID).info\" ] || printf '%s' \(b64(info)) | base64 -d > \"$k/\(signer.keyID).info\"",
            "echo ARGOS_WORK_LAUNCH_READY \(files.variant)",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    private static func clean(_ text: String) -> String {
        String(text.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7f ? " " : Character($0) }.prefix(120))
    }
}

/// Dispositivos cuyas firmas acepta un nodo (`~/.config/argos/work/keys/`).
struct WorkTrustedDevice: Identifiable, Hashable, Sendable {
    let keyID: String
    var device: String
    var name: String
    var added: Date?
    var id: String { keyID }
}

enum WorkTrustedDevices {

    /// Una línea `ARGOS_WORK_KEY <clave> <info en base64>` por clave.
    /// Con `sh -c`: en zsh (shell de login de macOS y de algunos Linux) un `*.pem` sin claves
    /// aborta el comando con «no matches found».
    static var listCommand: String {
        ShellQuoting.posixShell(
            "k=\"$HOME/\(WorkLaunchTemplate.keysRelativePath)\"; for f in \"$k\"/*.pem; do [ -f \"$f\" ] || continue; "
                + "i=${f##*/}; i=${i%.pem}; printf 'ARGOS_WORK_KEY %s %s\\n' \"$i\" "
                + "\"$(head -c 2048 \"$k/$i.info\" 2>/dev/null | base64 | tr -d '\\n')\"; done; echo ARGOS_WORK_KEYS_END"
        )
    }

    static func removeCommand(keyID: String) -> String? {
        guard keyID.range(of: WorkSigning.keyIDPattern, options: .regularExpression) != nil else { return nil }
        let k = "$HOME/\(WorkLaunchTemplate.keysRelativePath)"
        return "rm -f \"\(k)/\(keyID).pem\" \"\(k)/\(keyID).info\" && echo ARGOS_WORK_KEY_REMOVED"
    }

    /// `nil` si la salida no terminó (cortada): mejor no mostrar una lista incompleta.
    static func parse(_ output: String) -> [WorkTrustedDevice]? {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.contains("ARGOS_WORK_KEYS_END") else { return nil }
        return lines.compactMap { line -> WorkTrustedDevice? in
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, parts[0] == "ARGOS_WORK_KEY",
                  parts[1].range(of: WorkSigning.keyIDPattern, options: .regularExpression) != nil else { return nil }
            var device = WorkTrustedDevice(keyID: parts[1], device: "", name: "", added: nil)
            let info = parts.count == 3 ? Data(base64Encoded: parts[2]).map { String(decoding: $0, as: UTF8.self) } ?? "" : ""
            for entry in info.split(whereSeparator: \.isNewline) {
                let pair = entry.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2 else { continue }
                let value = String(pair[1].prefix(120))
                switch pair[0] {
                case "device": device.device = value
                case "name": device.name = value
                case "added": device.added = ISO8601DateFormatter().date(from: value)
                default: break
                }
            }
            return device
        }.sorted { ($0.added ?? .distantPast, $0.keyID) < ($1.added ?? .distantPast, $1.keyID) }
    }
}
