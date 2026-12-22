//
//  EngineInventory.swift
//  ArgosCore
//
//  «Motores» (Argos 3.0, fase 5 paso 2): los CLI que no son Claude en cada servidor (Codex,
//  OpenCode y Muse Code): si están, su versión y si tienen sesión. Claude Code tiene su propia
//  sonda (`ClaudeEngineProbe`). Como el Doctor, solo lee:
//  - no escribe en el `HOME` del servidor: a un CLI sin configuración (`~/.codex`, los datos
//    de OpenCode) no se le pregunta por la sesión, porque la crearía;
//  - no deja servicios arrancados: si el servicio de OpenCode no corre, se le pregunta con
//    `--standalone`, que acaba con el comando;
//  - de las sesiones solo sale el tipo (ChatGPT o clave de API), los nombres de los
//    proveedores de OpenCode y si Muse tiene credencial (que exista su archivo: nunca se lee),
//    nunca cuentas, claves ni ids de conexión. `opencode auth export` (imprime los secretos) no
//    se usa nunca.
//
//  «Probar» hace una pregunta corta a cada CLI en una carpeta temporal y sin escribir: `codex
//  exec` en solo lectura, `opencode run` con su agente `plan` (y el modelo de los encargos) y
//  `muse exec` con `--disable-write`.
//

import Foundation

/// Un CLI de la oficina además de Claude Code.
enum EngineCLI: String, CaseIterable, Sendable, Hashable {
    case codex, opencode, muse

    /// Nombre del producto (no se traduce).
    var title: String {
        switch self {
        case .codex: return "Codex"
        case .opencode: return "OpenCode"
        case .muse: return "Muse Code"
        }
    }

    var systemImage: String {
        switch self {
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .opencode: return "curlybraces"
        case .muse: return "wand.and.stars"
        }
    }

    /// Dónde se busca si los shells de login no lo encuentran (como en las palabras de un
    /// `for` de sh: `$HOME` entre comillas dobles).
    var fallbackPaths: [String] {
        switch self {
        case .codex:
            return ["\"$HOME/.npm-global/bin/codex\"", "\"$HOME/.local/bin/codex\"", "\"$HOME/bin/codex\"",
                    "/usr/local/bin/codex", "/opt/homebrew/bin/codex", "/usr/bin/codex"]
        case .opencode:
            return ["\"$HOME/.opencode/bin/opencode\"", "\"$HOME/.local/bin/opencode\"", "\"$HOME/.npm-global/bin/opencode\"",
                    "\"$HOME/bin/opencode\"", "/usr/local/bin/opencode", "/opt/homebrew/bin/opencode", "/usr/bin/opencode"]
        case .muse:
            return ["\"$HOME/.local/bin/muse\"", "\"$HOME/bin/muse\"", "/usr/local/bin/muse", "/opt/homebrew/bin/muse",
                    "/usr/bin/muse"]
        }
    }
}

/// Lo que se sabe de un CLI en un servidor.
struct EngineCLIStatus: Equatable, Sendable {
    enum Session: String, Sendable {
        case chatGPT = "chatgpt"
        case apiKey = "apikey"
        /// Muse Code: cuenta de Meta.
        case meta
        case loggedOut = "none"
    }

    var installed: Bool
    var version: String?
    /// Codex: con qué inicia sesión; Muse: si tiene cuenta. `nil` si no se pudo saber.
    var session: Session?
    /// OpenCode: proveedores con credencial guardada (sus nombres). `nil` si no se pudo saber.
    var providers: [String]?
    /// Codex en Linux: si su aislamiento funciona en este servidor. `nil` si no se comprobó.
    var sandbox: Bool?
    /// Codex y Muse: porcentaje gastado de su cuota (la ventana más llena que aún no se
    /// reinició), según su última sesión (`EngineQuotaScript`). `nil` si no hay ninguna.
    var quota: Int?
}

enum EngineInventory {

    static let testPrompt = ClaudeEngineProbe.testPrompt

    /// Busca los tres CLI: primero el PATH de los shells de login (una sola llamada por shell
    /// para los tres; el primero que da una ruta absoluta gana, como al lanzar un agente) y, si
    /// no, los sitios habituales. Deja las rutas en `cx`, `oc` y `mu` (vacías si no están).
    private static var finder: String {
        let fallbacks = EngineCLI.allCases.map { cli in
            "[ -n \"$\(variable(cli))\" ] || \(variable(cli))=$(first \(cli.fallbackPaths.joined(separator: " ")))"
        }
        return #"""
        has() { command -v "$1" >/dev/null 2>&1; }
        tmo() { n=$1; shift; if has timeout; then timeout "$n" "$@"; else "$@"; fi; }
        first() { for c in "$@"; do if [ -x "$c" ]; then printf '%s' "$c"; return 0; fi; done; return 1; }
        cx= oc= mu=
        for s in "$SHELL" bash zsh sh; do
          [ -n "$s" ] || continue
          [ -n "$cx" ] && [ -n "$oc" ] && [ -n "$mu" ] && break
          o=$(tmo 10 "$s" -lc 'for b in codex opencode muse; do printf "ARGOS_CLI %s %s\n" "$b" "$(command -v "$b" 2>/dev/null)"; done' 2>/dev/null </dev/null)
          while read -r t b p; do
            [ "$t" = ARGOS_CLI ] || continue
            case $p in /*) ;; *) continue ;; esac
            case $b in
              codex) [ -n "$cx" ] || cx=$p ;;
              opencode) [ -n "$oc" ] || oc=$p ;;
              muse) [ -n "$mu" ] || mu=$p ;;
            esac
          done <<ARGOS_CLI_EOF
        $o
        ARGOS_CLI_EOF
        done

        """# + fallbacks.joined(separator: "\n")
    }

    private static func variable(_ cli: EngineCLI) -> String {
        switch cli {
        case .codex: return "cx"
        case .opencode: return "oc"
        case .muse: return "mu"
        }
    }

    /// Ids de los proveedores de `opencode auth list --format json` (una línea JSON): solo los
    /// `"id"` del primer nivel de objetos, no los de sus conexiones.
    private static let providerIDs = #"""
    awk '{ s = s $0 } END {
      n = length(s); d = 0; q = 0; x = 0; b = ""; k = ""; v = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q) {
          if (x) { b = b c; x = 0 }
          else if (c == "\\") x = 1
          else if (c == "\"") { q = 0; if (v) { if (k == "id" && d == 2) print b; v = 0 } else k = b }
          else b = b c
          continue
        }
        if (c == "\"") { q = 1; b = "" }
        else if (c == ":") v = 1
        else if (c == "{" || c == "[") { d++; v = 0 }
        else if (c == "}" || c == "]") d--
        else if (c == ",") v = 0
      }
    }'
    """#

    /// Una línea `ARGOS_ENGINES <cli> <clave> <valor>` por dato y `ARGOS_ENGINES_END` al final.
    static var command: String {
        ShellQuoting.posixShell(finder + "\n" + EngineQuotaScript.codexUsed + "\n" + EngineQuotaScript.museUsed + "\n" + #"""
        e() { printf 'ARGOS_ENGINES %s %s %s\n' "$1" "$2" "$(printf '%s' "$3" | LC_ALL=C tr -cd 'A-Za-z0-9 ._()+-' | cut -c1-160)"; }
        if [ -n "$cx" ]; then
          e codex present yes
          e codex version "$(tmo 15 "$cx" --version 2>/dev/null </dev/null | head -n 1)"
          if [ -d "${CODEX_HOME:-$HOME/.codex}" ]; then
            q=$(codex_used); [ -n "$q" ] && e codex quota "$q"
            o=$(tmo 15 "$cx" login status 2>&1 </dev/null | head -n 5)
            case $o in
              *"Not logged in"*) e codex session none ;;
              *ChatGPT*) e codex session chatgpt ;;
              *"API key"*) e codex session apikey ;;
            esac
            if [ "$(uname -s 2>/dev/null)" = Linux ]; then
              if tmo 15 "$cx" sandbox true >/dev/null 2>&1 </dev/null; then e codex sandbox yes; else e codex sandbox no; fi
            fi
          else
            e codex session none
          fi
        else
          e codex present no
        fi
        if [ -n "$oc" ]; then
          e opencode present yes
          e opencode version "$(tmo 15 "$oc" --version 2>/dev/null </dev/null | head -n 1)"
          if [ -d "${XDG_DATA_HOME:-$HOME/.local/share}/opencode" ]; then
            sa=--standalone
            if has pgrep && pgrep -u "$(id -u)" -f 'opencode[ ]serve' >/dev/null 2>&1; then sa=; fi
            o=$(tmo 25 "$oc" auth list $sa --format json 2>/dev/null </dev/null | head -c 65536 | tr '\n\r\t' '   ' | sed 's/^ *//')
            case $o in
              '['*) e opencode providers "$(printf '%s\n' "$o" | \#(providerIDs) | head -n 12 | tr '\n' ' ')" ;;
            esac
          else
            e opencode providers ''
          fi
        else
          e opencode present no
        fi
        if [ -n "$mu" ]; then
          v=$(tmo 15 "$mu" --version 2>/dev/null </dev/null | head -n 1)
          case $v in
            ''|*'Muse Code'*)
              e muse present yes; e muse version "$v"
              if [ -f "${XDG_CONFIG_HOME:-$HOME/.config}/muse/auth.json" ]; then
                e muse session meta
                q=$(muse_used); [ -n "$q" ] && e muse quota "$q"
              else
                e muse session none
              fi ;;
            *) e muse present no ;;
          esac
        else
          e muse present no
        fi
        echo ARGOS_ENGINES_END
        """#)
    }

    /// «Probar» de Codex: la pregunta por stdin, en una carpeta temporal que se borra al
    /// terminar y en solo lectura. Usa la sesión de ChatGPT, como los agentes
    /// (`CodexAgentScript.invocation`). Imprime `ARGOS_ENGINE_TEST <ok|fail|missing> <segundos>`.
    static var codexTestCommand: String {
        ShellQuoting.posixShell(finder + "\n" + #"""
        [ -n "$cx" ] || { echo 'ARGOS_ENGINE_TEST missing 0'; exit 0; }
        d=$(mktemp -d "${TMPDIR:-/tmp}/argos-engine.XXXXXX") || { echo 'ARGOS_ENGINE_TEST fail 0'; exit 0; }
        cd "$d" || exit 0
        t0=$(date +%s)
        printf '%s\n' \#(ShellQuoting.singleQuoted(testPrompt)) | tmo \#(ClaudeEngineProbe.testTimeoutSeconds) env -u OPENAI_API_KEY -u CODEX_API_KEY "$cx" exec --skip-git-repo-check --sandbox read-only -o "$d/last" - >/dev/null 2>&1
        t1=$(date +%s)
        o=$(head -c 4096 "$d/last" 2>/dev/null)
        cd / && rm -rf -- "$d"
        case $o in *[Oo][Kk]*) r=ok;; *) r=fail;; esac
        echo "ARGOS_ENGINE_TEST $r $((t1 - t0))"
        """#)
    }

    /// «Probar» de OpenCode: la pregunta por stdin, con el modelo de los encargos y su agente
    /// `plan` (solo lee), en una carpeta temporal que se borra al terminar.
    static var openCodeTestCommand: String {
        ShellQuoting.posixShell(finder + "\n" + #"""
        [ -n "$oc" ] || { echo 'ARGOS_ENGINE_TEST missing 0'; exit 0; }
        d=$(mktemp -d "${TMPDIR:-/tmp}/argos-engine.XXXXXX") || { echo 'ARGOS_ENGINE_TEST fail 0'; exit 0; }
        cd "$d" || exit 0
        t0=$(date +%s)
        printf '%s\n' \#(ShellQuoting.singleQuoted(testPrompt)) | tmo \#(ClaudeEngineProbe.testTimeoutSeconds) "$oc" run --format json --agent plan -m \#(ShellQuoting.singleQuoted(OpenCodeAgentScript.defaultModel)) > "$d/out" 2>/dev/null
        t1=$(date +%s)
        o=$(grep -a '^{"type":"text"' "$d/out" 2>/dev/null | tail -n 1 | head -c 4096)
        cd / && rm -rf -- "$d"
        case $o in *'"text":"'*[Oo][Kk]*) r=ok;; *) r=fail;; esac
        echo "ARGOS_ENGINE_TEST $r $((t1 - t0))"
        """#)
    }

    /// «Probar» de Muse Code: la pregunta en un archivo, sin escribir ni guardar la sesión, en
    /// una carpeta temporal que se borra al terminar.
    static var museTestCommand: String {
        ShellQuoting.posixShell(finder + "\n" + #"""
        [ -n "$mu" ] || { echo 'ARGOS_ENGINE_TEST missing 0'; exit 0; }
        d=$(mktemp -d "${TMPDIR:-/tmp}/argos-engine.XXXXXX") || { echo 'ARGOS_ENGINE_TEST fail 0'; exit 0; }
        cd "$d" || exit 0
        printf '%s\n' \#(ShellQuoting.singleQuoted(testPrompt)) > "$d/prompt"
        t0=$(date +%s)
        tmo \#(ClaudeEngineProbe.testTimeoutSeconds) "$mu" exec --json --trust-workspace --approval-mode never --disable-write --no-session-log --prompt-file "$d/prompt" > "$d/out" 2>/dev/null </dev/null
        t1=$(date +%s)
        o=$(grep -a '"payload_type":"run.terminal.completed"' "$d/out" 2>/dev/null | tail -n 1 | sed -n 's/.*"text":"\([^"]*\)".*/\1/p' | head -c 4096)
        cd / && rm -rf -- "$d"
        case $o in *[Oo][Kk]*) r=ok;; *) r=fail;; esac
        echo "ARGOS_ENGINE_TEST $r $((t1 - t0))"
        """#)
    }

    /// «Probar» de ese CLI.
    static func testCommand(_ cli: EngineCLI) -> String {
        switch cli {
        case .codex: return codexTestCommand
        case .opencode: return openCodeTestCommand
        case .muse: return museTestCommand
        }
    }

    /// `nil` si la salida se cortó (sin `ARGOS_ENGINES_END`). Solo trae los CLI que el script
    /// llegó a describir.
    static func parse(_ output: String) -> [EngineCLI: EngineCLIStatus]? {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.contains("ARGOS_ENGINES_END") else { return nil }
        var values: [EngineCLI: [String: String]] = [:]
        for line in lines {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, parts[0] == "ARGOS_ENGINES", let cli = EngineCLI(rawValue: parts[1]),
                  values[cli]?[parts[2]] == nil
            else { continue }
            values[cli, default: [:]][parts[2]] = parts.count == 4 ? parts[3].trimmingCharacters(in: .whitespaces) : ""
        }
        var result: [EngineCLI: EngineCLIStatus] = [:]
        for (cli, fields) in values {
            guard let present = fields["present"] else { continue }
            guard present == "yes" else {
                result[cli] = EngineCLIStatus(installed: false)
                continue
            }
            let version = fields["version"].flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
            let providers = fields["providers"].map { text in
                text.split(separator: " ").prefix(12).map { String($0.prefix(60)) }
            }
            result[cli] = EngineCLIStatus(
                installed: true,
                version: version.map { DoctorVersion(parsing: $0)?.text ?? $0 },
                session: fields["session"].flatMap(EngineCLIStatus.Session.init(rawValue:)),
                providers: providers,
                sandbox: fields["sandbox"].flatMap { (value: String) -> Bool? in
                    switch value {
                    case "yes": return true
                    case "no": return false
                    default: return nil
                    }
                },
                quota: fields["quota"].flatMap { (value: String) -> Int? in
                    guard let percent = Int(value), (0...1000).contains(percent) else { return nil }
                    return percent
                }
            )
        }
        return result
    }
}

/// Lo que dice la fila de un CLI en la tabla de Motores.
struct EngineCLISummary: Equatable, Sendable {
    typealias Tone = ClaudeEngineSummary.Tone

    let state: String
    let stateTone: Tone
    let session: String
    let headless: String
    let headlessTone: Tone
    let notes: String
    /// Se puede pulsar «Probar» (instalado y sin «sin sesión» ni «sin proveedores»).
    let testable: Bool

    init(cli: EngineCLI, status: EngineCLIStatus?, test: ClaudeEngineTest?) {
        guard let status else {
            self.init(state: String(localized: "no se pudo comprobar"), stateTone: .warning, session: "—", headless: "—",
                      headlessTone: .neutral, notes: String(localized: "No se pudo leer este servidor."), testable: false)
            return
        }
        guard status.installed else {
            self.init(state: String(localized: "no instalado"), stateTone: .neutral, session: "—", headless: "—",
                      headlessTone: .neutral, notes: Self.purpose(cli), testable: false)
            return
        }
        switch cli {
        case .codex: self = Self.codex(status, test: test)
        case .opencode: self = Self.opencode(status, test: test)
        case .muse: self = Self.muse(status, test: test)
        }
    }

    private init(state: String, stateTone: Tone, session: String, headless: String, headlessTone: Tone, notes: String,
                 testable: Bool) {
        self.state = state
        self.stateTone = stateTone
        self.session = session
        self.headless = headless
        self.headlessTone = headlessTone
        self.notes = notes
        self.testable = testable
    }

    /// Para qué sirve hoy en Argos.
    static func purpose(_ cli: EngineCLI) -> String {
        switch cli {
        case .codex: return String(localized: "Hace encargos en un agente aparte, con tu sesión de ChatGPT.")
        case .opencode:
            return String(localized: "Hace encargos en un agente aparte, con MiniMax. Sin «Todos los permisos» solo lee, y en automático va cuando los demás motores están frenados.")
        case .muse: return String(localized: "Hace encargos en un agente aparte, con tu cuenta de Meta.")
        }
    }

    private static func codex(_ status: EngineCLIStatus, test: ClaudeEngineTest?) -> EngineCLISummary {
        let headless = ClaudeEngineSummary.headless(test)
        let notes = status.sandbox == false
            ? String(localized: "Su aislamiento no funciona en este servidor: solo trabaja con «Todos los permisos».")
            : purpose(.codex)
        switch status.session {
        case .chatGPT?, .apiKey?, .meta?:
            let account = status.session == .chatGPT ? "ChatGPT" : String(localized: "clave de API")
            let session = status.quota.map { String(localized: "\(account) · \($0) % de cuota") } ?? account
            return EngineCLISummary(state: ready(status.version), stateTone: .ok, session: session, headless: headless.text,
                                    headlessTone: headless.tone, notes: notes, testable: true)
        case .loggedOut?:
            return EngineCLISummary(state: String(localized: "sin sesión"), stateTone: .warning, session: "—",
                                    headless: headless.text, headlessTone: headless.tone,
                                    notes: String(localized: "Inicia sesión en ese servidor con «codex login --device-auth»."),
                                    testable: false)
        case nil:
            return EngineCLISummary(state: String(localized: "instalado"), stateTone: .warning,
                                    session: String(localized: "no se pudo saber"), headless: headless.text,
                                    headlessTone: headless.tone, notes: notes, testable: true)
        }
    }

    private static func opencode(_ status: EngineCLIStatus, test: ClaudeEngineTest?) -> EngineCLISummary {
        let headless = ClaudeEngineSummary.headless(test)
        guard let providers = status.providers else {
            return EngineCLISummary(state: installed(status.version), stateTone: .neutral,
                                    session: String(localized: "no se pudo saber"), headless: headless.text,
                                    headlessTone: headless.tone, notes: purpose(.opencode), testable: true)
        }
        guard !providers.isEmpty else {
            return EngineCLISummary(state: String(localized: "sin proveedores"), stateTone: .warning, session: "—",
                                    headless: headless.text, headlessTone: headless.tone,
                                    notes: String(localized: "Añade un proveedor en ese servidor con «opencode auth login»."),
                                    testable: false)
        }
        return EngineCLISummary(state: ready(status.version), stateTone: .ok, session: providers.joined(separator: ", "),
                                headless: headless.text, headlessTone: headless.tone, notes: purpose(.opencode),
                                testable: true)
    }

    private static func muse(_ status: EngineCLIStatus, test: ClaudeEngineTest?) -> EngineCLISummary {
        let headless = ClaudeEngineSummary.headless(test)
        switch status.session {
        case .loggedOut?:
            return EngineCLISummary(state: String(localized: "sin sesión"), stateTone: .warning, session: "—",
                                    headless: headless.text, headlessTone: headless.tone,
                                    notes: String(localized: "Inicia sesión en ese servidor con «muse login»."), testable: false)
        case nil:
            return EngineCLISummary(state: installed(status.version), stateTone: .neutral,
                                    session: String(localized: "no se pudo saber"), headless: headless.text,
                                    headlessTone: headless.tone, notes: purpose(.muse), testable: true)
        case .some:
            let account = String(localized: "cuenta de Meta")
            let session = status.quota.map { String(localized: "\(account) · \($0) % de cuota") } ?? account
            return EngineCLISummary(state: ready(status.version), stateTone: .ok, session: session, headless: headless.text,
                                    headlessTone: headless.tone, notes: purpose(.muse), testable: true)
        }
    }

    private static func ready(_ version: String?) -> String {
        version.map { String(localized: "listo · \($0)") } ?? String(localized: "listo")
    }

    private static func installed(_ version: String?) -> String {
        version.map { String(localized: "instalado · \($0)") } ?? String(localized: "instalado")
    }
}
