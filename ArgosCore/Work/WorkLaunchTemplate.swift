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
//  La variante son 12 hex del SHA-256 de las cuatro plantillas: la orden firmada la nombra, y
//  el nodo comprueba que lo que tiene es justo eso antes de lanzar. Modelo, esfuerzo y modo de
//  permisos van dentro (otra elección = otra variante). El nodo solo sustituye valores sin
//  caracteres especiales (hex, ULID, UUID, fecha ISO, base64) y reescribe la línea del título.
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

    struct Files: Equatable {
        let variant: String
        let config: String
        let launch: String
        let meta: String
        let send: String
        let task: String

        var named: [(name: String, content: String)] {
            [("launch.tpl", launch), ("meta.tpl", meta), ("send.tpl", send), ("task.tpl", task), ("config", config)]
        }
    }

    static func make(project: Project, claudePath: String, permissionMode: ClaudeAgentCommand.PermissionMode,
                     modelChoice: ClaudeTaskModelChoice) throws -> Files {
        let sentinel = ClaudeScheduleScripts.sentinelAgentID
        let folder = (project.path as NSString).lastPathComponent
        let parent = (project.path as NSString).deletingLastPathComponent
        let worktree = "\(parent)/\(folder)-encargo-\(runPlaceholder)"
        let branch = "argos/encargo-\(runPlaceholder)"
        let fixedDate = Date(timeIntervalSinceReferenceDate: 0)

        let agentMeta = PersistentAgentMeta(
            workingDirectory: worktree, title: titlePlaceholder, createdAt: fixedDate,
            permissionMode: permissionMode.rawValue,
            model: modelChoice.model?.rawValue, effort: modelChoice.effort?.rawValue
        )
        let metaJSON = String(decoding: try JSONEncoder.projects.encode(agentMeta), as: UTF8.self)
        let metaB64 = Data(metaJSON.utf8).base64EncodedString()
        let meta = metaJSON.replacingOccurrences(of: ISO8601DateFormatter().string(from: fixedDate),
                                                 with: ClaudeScheduleScripts.nowPlaceholder) + "\n"

        let worktreeCommand = GitWorktreeCommands.add(GitWorktreeRequest(
            repository: project.path, branch: branch, createsBranch: true, base: "HEAD", path: worktree
        ))
        let invocation = ClaudeAgentCommand.persistent(
            claudePath: claudePath, sessionID: sentinel, resume: false, permissionMode: permissionMode, modelChoice: modelChoice
        )
        let launcher = try PersistentAgentScript.launch(id: sentinel, meta: agentMeta, claudeInvocation: invocation)
        let launch = "\(worktreeCommand) </dev/null >/dev/null 2>&1 || exit 1\n"
            + launcher.replacingOccurrences(of: "'\(metaB64)'", with: "\"$ARGOS_META_B64\"") + "\n"

        let marker = "ARGOS_WORK_LINE_PLACEHOLDER"
        let markerB64 = Data((marker + "\n").utf8).base64EncodedString()
        let send = PersistentAgentScript.send(id: sentinel, line: marker)
            .replacingOccurrences(of: markerB64, with: lineB64Placeholder) + "\n"

        var request = ClaudeTaskRequest(prompt: "", session: project.sessionName, window: 0)
        request.target = .agent(id: sentinel, worktree: worktree, branch: branch)
        request.customTitle = titlePlaceholder
        request.permissionMode = permissionMode
        request.modelChoice = modelChoice
        request.commit = true
        // `review_push=1` en la plantilla: el nodo quita la línea si la orden no pide subir.
        request.push = true
        request.source = "work"
        request.reference = taskPlaceholder
        request.extraMeta = ["work_task": taskPlaceholder, "work_run": workRunPlaceholder, "claude": claudePath]
        let task = request.metaText(directory: project.path)

        let config = "v=1\nkey=\(ClaudeUsageProjects.key(forPath: project.path))\nproject=\(project.id.uuidString.lowercased())\n"
        return Files(variant: variant(launch: launch, meta: meta, send: send, task: task),
                     config: config, launch: launch, meta: meta, send: send, task: task)
    }

    /// 12 hex del SHA-256 de las plantillas separadas por un byte 0 (el nodo lo repite igual).
    static func variant(launch: String, meta: String, send: String, task: String) -> String {
        var data = Data()
        for (index, part) in [launch, meta, send, task].enumerated() {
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
