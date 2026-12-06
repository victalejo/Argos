//
//  WeeklyCommitScript.swift
//  ArgosCore
//
//  Commits de los últimos 7 días por proyecto (todas las ramas, también las de los
//  worktrees de los agentes), en una sola orden de solo lectura. Es lo único del informe
//  semanal que no está ya en el servidor como dato de Argos.
//

import Foundation

enum WeeklyCommitScript {
    static let maxProjects = 40
    static let marker = "ARGOS_WEEK"

    /// Una línea `ARGOS_WEEK <posición> <commits>` por carpeta que sea un repositorio.
    static func command(paths: [String]) -> String {
        let parts = paths.prefix(maxProjects).enumerated().map { index, path -> String in
            let quoted = ShellQuoting.singleQuoted(path)
            return "n=$(cd \(quoted) 2>/dev/null && GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 git -c core.fsmonitor=false "
                + "log --all --no-merges --since='\(WeeklyReport.days) days ago' --format=%h -n 2000 2>/dev/null | wc -l | tr -d ' '); "
                + "[ -n \"$n\" ] && echo \"\(marker) \(index) $n\""
        }
        return (parts + ["exit 0"]).joined(separator: "; ")
    }

    /// Commits por proyecto (`paths` en el mismo orden que al pedirlos).
    static func parse(_ output: String, paths: [String]) -> [String: Int] {
        var result: [String: Int] = [:]
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count == 3, fields[0] == marker, let index = Int(fields[1]), let count = Int(fields[2]),
                  paths.indices.contains(index), (0...100_000).contains(count)
            else { continue }
            result[ClaudeUsageProjects.key(forPath: paths[index])] = count
        }
        return result
    }
}
