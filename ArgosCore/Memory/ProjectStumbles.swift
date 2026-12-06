//
//  ProjectStumbles.swift
//  ArgosCore
//
//  «Claude tropieza dos veces con lo mismo» (lógica pura): se leen las últimas
//  conversaciones de Claude Code del proyecto (`~/.claude/projects/<clave>/*.jsonl`), se
//  buscan órdenes de Bash que fallaron y, si el mismo comando falla con el mismo error en
//  dos o más ocasiones, Argos propone una nota de «trampa conocida». Nada de esto lo lee
//  una IA: la propuesta sale de reglas fijas (no hay inyección de prompt) y el usuario la
//  edita antes de guardarla. Texto para Claude: va en español y no se traduce.
//

import Foundation

struct MemoryStumble: Identifiable, Equatable, Sendable {
    /// Hash estable de comando + error normalizado (no cambia entre apps ni versiones).
    let signature: String
    /// Programa y subcomando («swift build»).
    let program: String
    /// Primera línea significativa del error, sin rutas, números ni secretos.
    let error: String
    let count: Int

    var id: String { signature }

    /// Nota propuesta (el usuario la completa con lo que hay que hacer).
    var suggestedText: String {
        "«\(program)» falla con «\(error)»."
    }
}

enum ProjectStumbles {
    static let minimumOccurrences = 2
    static let maxSuggestions = 5
    static let maxErrorLength = 120

    /// Lectura acotada de las 4 conversaciones más recientes de la última semana: solo las
    /// líneas que pueden ser una orden de Bash o un resultado con error.
    static func command(projectPath: String) -> String {
        let key = ClaudeUsageProjects.key(forPath: projectPath)
        return "d=\"$HOME/.claude/projects/\(key)\"; [ -d \"$d\" ] || exit 0; "
            + "for f in $(ls -t \"$d\"/*.jsonl 2>/dev/null | head -n 4); do "
            + "[ -f \"$f\" ] && [ -n \"$(find \"$f\" -mtime -7 2>/dev/null)\" ] && "
            + "tail -c 400000 \"$f\" 2>/dev/null | grep -a -E '\"is_error\":true|\"name\":\"Bash\"' | awk 'length($0) < 30000'; "
            + "done | head -c 800000; exit 0"
    }

    static func detect(from output: String, memory: ProjectMemory) -> [MemoryStumble] {
        var commands: [String: String] = [:]
        var failures: [(id: String, command: String, error: String)] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)),
                  let content = value.objectValue?["message"]?.objectValue?["content"]?.arrayValue
            else { continue }
            for item in content {
                guard let object = item.objectValue else { continue }
                switch object["type"]?.stringValue {
                case "tool_use":
                    if object["name"]?.stringValue == "Bash", let id = object["id"]?.stringValue,
                       let command = object["input"]?.objectValue?["command"]?.stringValue {
                        commands[id] = command
                    }
                case "tool_result":
                    guard object["is_error"]?.boolValue == true, let id = object["tool_use_id"]?.stringValue,
                          let command = commands[id]
                    else { continue }
                    failures.append((id, command, resultText(object["content"])))
                default: break
                }
            }
        }
        var groups: [String: (program: String, error: String, ids: Set<String>)] = [:]
        for failure in failures {
            guard !isNotAFailure(failure.error), let program = normalizedProgram(failure.command) else { continue }
            let error = normalizedError(failure.error)
            guard !error.isEmpty else { continue }
            let signature = fnv1a("\(program)|\(error)")
            var group = groups[signature] ?? (program, error, [])
            group.ids.insert(failure.id)
            groups[signature] = group
        }
        let known = memory.entries.map { $0.text.lowercased() }
        return groups
            .filter { $0.value.ids.count >= minimumOccurrences }
            .filter { !memory.dismissed.contains($0.key) }
            .filter { group in
                let probe = String(group.value.error.prefix(30)).lowercased()
                return !known.contains { $0.contains(probe) }
            }
            .map { MemoryStumble(signature: $0.key, program: $0.value.program, error: $0.value.error, count: $0.value.ids.count) }
            .sorted { ($0.count, $1.signature) > ($1.count, $0.signature) }
            .prefix(maxSuggestions)
            .map { $0 }
    }

    // MARK: - Normalización

    private static func resultText(_ value: JSONValue?) -> String {
        if let text = value?.stringValue { return text }
        return (value?.arrayValue ?? []).compactMap { $0.objectValue?["text"]?.stringValue }.joined(separator: "\n")
    }

    /// Lo que no es un fallo del comando: el usuario lo rechazó, se interrumpió o se canceló.
    private static func isNotAFailure(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["user doesn't want to proceed", "request interrupted", "user rejected", "sibling tool call errored", "the user denied"]
            .contains { lower.contains($0) }
    }

    private static let wrappers: Set<String> = ["sudo", "time", "env", "nohup", "command", "exec"]

    /// Programa y subcomando del primer comando de la línea («cd x && npm run build» → «npm run»).
    static func normalizedProgram(_ command: String) -> String? {
        var text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        // Se queda con lo que va tras el último `cd … &&` inicial.
        while text.hasPrefix("cd "), let range = text.range(of: "&&") {
            text = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        var words: [String] = []
        for token in text.split(whereSeparator: { " \t\n".contains($0) }).map(String.init) {
            if token.contains("=") && !token.hasPrefix("-") && words.isEmpty { continue }
            if wrappers.contains(token) && words.isEmpty { continue }
            if token.hasPrefix("-") || token.hasPrefix("|") || token.hasPrefix(">") || token.hasPrefix("&") || token.hasPrefix(";") { break }
            let clean = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard clean.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._/-:".contains($0)) }), !clean.isEmpty else { break }
            words.append(clean.hasPrefix("/") || clean.hasPrefix("./") ? String(clean.split(separator: "/").last ?? "") : clean)
            if words.count == 2 { break }
        }
        let program = words.joined(separator: " ")
        return program.isEmpty ? nil : program
    }

    /// Línea más reveladora del error (la que dice «error», «fatal»… o, si no, la primera),
    /// sin secretos, rutas, números ni identificadores.
    static func normalizedError(_ text: String) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("exit code") }
        let hints = ["error", "fatal", "not found", "no such", "cannot", "failed", "denied", "unable"]
        guard let line = lines.first(where: { l in hints.contains { l.lowercased().contains($0) } }) ?? lines.first else { return "" }
        var result = DiagnosticSecretScrubber.scrub(line)
        result = replace("(/[A-Za-z0-9._@+~-]+)+(:[0-9]+)*", in: result, with: "<ruta>")
        result = replace("\\b[0-9a-f]{7,}\\b", in: result, with: "<id>")
        result = replace("[0-9]+", in: result, with: "#")
        return String(result.prefix(maxErrorLength)).trimmingCharacters(in: .whitespaces)
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// FNV-1a de 64 bits en hexadecimal (determinista; `hashValue` cambia en cada arranque).
    static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}
