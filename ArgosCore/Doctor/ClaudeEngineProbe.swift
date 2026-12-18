//
//  ClaudeEngineProbe.swift
//  ArgosCore
//
//  «Motores» (Argos 3.0, fase 6d): qué hay de Claude Code en cada servidor y cómo inicia
//  sesión. La lectura es de solo lectura, como el Doctor: no escribe en el `HOME` del servidor
//  (si `claude` aún no tiene configuración, su versión se pide con una carpeta temporal y no se
//  pregunta por la sesión: lo crearía). De `auth status` solo salen el método, el plan y el
//  proveedor, nunca la cuenta ni el correo.
//
//  «Probar» es aparte y solo a petición: hace a Claude una pregunta corta con `claude -p` en
//  una carpeta temporal, para saber si funciona sin teclado (gasta muy poco de la suscripción).
//

import Foundation

/// Lo que se sabe de Claude Code en un servidor.
struct ClaudeEngineStatus: Equatable, Sendable {
    var installed: Bool
    var version: String?
    /// `nil` si no se pudo saber.
    var loggedIn: Bool?
    /// `claude.ai` (suscripción) u otro método (clave de API…).
    var authMethod: String?
    /// `max`, `pro`… (solo con suscripción).
    var subscription: String?
    /// `firstParty`, `bedrock`, `vertex`…
    var apiProvider: String?
    /// `nil` si no hay `~/.claude/settings.json` legible.
    var argosHooks: Bool?
    var vaultHooks: Bool?
}

/// Resultado de «Probar»: se guarda en el dispositivo, no en el servidor.
struct ClaudeEngineTest: Codable, Equatable, Sendable {
    var ok: Bool
    var at: Date
    var seconds: Int
}

enum ClaudeEngineProbe {

    /// Plazo de la pregunta de prueba en el servidor (el comando entero cabe en el normal).
    static let testTimeoutSeconds = 75
    static let testPrompt = "Reply with exactly one word: ok"

    /// Encuentra `claude` como el Doctor: el PATH de los shells de login y, si no, los sitios
    /// habituales. Deja la ruta en `cl` (vacía si no está).
    private static let finder = """
    has() { command -v "$1" >/dev/null 2>&1; }
    tmo() { n=$1; shift; if has timeout; then timeout "$n" "$@"; else "$@"; fi; }
    cl=
    for s in "$SHELL" bash zsh sh; do
      [ -n "$s" ] || continue
      p=$(tmo 10 "$s" -lc 'command -v claude' 2>/dev/null </dev/null | tail -n 1)
      case "$p" in /*) cl=$p; break;; esac
    done
    if [ -z "$cl" ]; then
      for c in "$HOME/.local/bin/claude" "$HOME/.claude/local/claude" "$HOME/.claude/bin/claude" "$HOME/bin/claude" /usr/local/bin/claude /opt/homebrew/bin/claude /usr/bin/claude; do
        if [ -x "$c" ]; then cl=$c; break; fi
      done
    fi
    cx() { DISABLE_AUTOUPDATER=1 DISABLE_TELEMETRY=1; export DISABLE_AUTOUPDATER DISABLE_TELEMETRY; tmo "$@"; }
    """

    /// Una línea `ARGOS_ENGINE <clave> <valor>` por dato y `ARGOS_ENGINE_END` al final. La
    /// versión tiene 20 s: el primer `claude` tras un rato parado puede tardar más de 10.
    static var command: String {
        ShellQuoting.posixShell("""
        \(finder)
        e() { printf 'ARGOS_ENGINE %s %s\\n' "$1" "$(printf '%s' "$2" | LC_ALL=C tr -cd 'A-Za-z0-9 ._()+-' | cut -c1-80)"; }
        if [ -n "$cl" ]; then
          e present yes
          if [ -z "$CLAUDE_CONFIG_DIR" ] && [ ! -e "$HOME/.claude" ] && [ ! -e "$HOME/.claude.json" ]; then
            ct=$(mktemp -d "${TMPDIR:-/tmp}/argos-engine.XXXXXX" 2>/dev/null) || ct=
            if [ -n "$ct" ]; then
              e version "$(CLAUDE_CONFIG_DIR=$ct; export CLAUDE_CONFIG_DIR; cx 20 "$cl" --version 2>/dev/null </dev/null | head -n 1)"
              rm -rf -- "$ct"
            fi
            e loggedIn false
          else
            e version "$(cx 20 "$cl" --version 2>/dev/null </dev/null | head -n 1)"
            o=$(cx 15 "$cl" auth status --json 2>/dev/null </dev/null | tr '\\n' ' ')
            for k in loggedIn authMethod subscriptionType apiProvider; do
              e "$k" "$(printf '%s' "$o" | sed -n "s/.*\\"$k\\"[[:space:]]*:[[:space:]]*\\"\\{0,1\\}\\([A-Za-z0-9._-]*\\).*/\\1/p" | head -n 1)"
            done
          fi
        else
          e present no
        fi
        cs="$HOME/.claude/settings.json"
        if [ -r "$cs" ]; then
          if grep -qs \(ClaudeHookInstaller.marker) "$cs"; then e hooks yes; else e hooks no; fi
          if grep -qs \(VaultHookInstaller.marker) "$cs"; then e vault yes; else e vault no; fi
        fi
        echo ARGOS_ENGINE_END
        """)
    }

    /// La pregunta de prueba, por stdin y en una carpeta temporal que se borra al terminar.
    /// Imprime `ARGOS_ENGINE_TEST <ok|fail|missing> <segundos>`.
    static var testCommand: String {
        ShellQuoting.posixShell("""
        \(finder)
        [ -n "$cl" ] || { echo 'ARGOS_ENGINE_TEST missing 0'; exit 0; }
        d=$(mktemp -d "${TMPDIR:-/tmp}/argos-engine.XXXXXX") || { echo 'ARGOS_ENGINE_TEST fail 0'; exit 0; }
        cd "$d" || exit 0
        t0=$(date +%s)
        o=$(printf '%s\\n' \(ShellQuoting.singleQuoted(testPrompt)) | cx \(testTimeoutSeconds) "$cl" -p 2>/dev/null | head -c 4096)
        t1=$(date +%s)
        cd / && rm -rf -- "$d"
        case $o in *[Oo][Kk]*) r=ok;; *) r=fail;; esac
        echo "ARGOS_ENGINE_TEST $r $((t1 - t0))"
        """)
    }

    /// `nil` si la salida se cortó (sin `ARGOS_ENGINE_END`).
    static func parse(_ output: String) -> ClaudeEngineStatus? {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.contains("ARGOS_ENGINE_END") else { return nil }
        var values: [String: String] = [:]
        for line in lines {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, parts[0] == "ARGOS_ENGINE", values[parts[1]] == nil else { continue }
            values[parts[1]] = parts.count == 3 ? parts[2].trimmingCharacters(in: .whitespaces) : ""
        }
        func text(_ key: String) -> String? {
            guard let value = values[key], !value.isEmpty else { return nil }
            return String(value.prefix(80))
        }
        func flag(_ key: String) -> Bool? {
            switch values[key] {
            case "yes", "true": return true
            case "no", "false": return false
            default: return nil
            }
        }
        let installed = flag("present") ?? false
        return ClaudeEngineStatus(
            installed: installed,
            version: text("version").flatMap { DoctorVersion(parsing: $0)?.text ?? $0 },
            loggedIn: installed ? flag("loggedIn") : nil,
            authMethod: text("authMethod"),
            subscription: text("subscriptionType"),
            apiProvider: text("apiProvider"),
            argosHooks: flag("hooks"),
            vaultHooks: flag("vault")
        )
    }

    /// `nil` si no llegó la línea del resultado (o no estaba instalado).
    static func parseTest(_ output: String, now: Date = Date()) -> ClaudeEngineTest? {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("ARGOS_ENGINE_TEST ") }) else {
            return nil
        }
        let parts = line.split(separator: " ").map(String.init)
        guard parts.count == 3, parts[1] == "ok" || parts[1] == "fail", let seconds = Int(parts[2]) else { return nil }
        return ClaudeEngineTest(ok: parts[1] == "ok", at: now, seconds: max(0, seconds))
    }
}

/// Lo que dice la fila de Claude Code en la tabla de Motores.
struct ClaudeEngineSummary: Equatable, Sendable {
    enum Tone: Equatable, Sendable { case ok, warning, problem, neutral }

    let state: String
    let stateTone: Tone
    let session: String
    let headless: String
    let headlessTone: Tone
    let notes: String

    init(status: ClaudeEngineStatus?, test: ClaudeEngineTest?) {
        guard let status else {
            self.init(state: String(localized: "no se pudo comprobar"), stateTone: .warning, session: "—",
                      headless: "—", headlessTone: .neutral, notes: String(localized: "No se pudo leer este servidor."))
            return
        }
        guard status.installed else {
            self.init(state: String(localized: "no instalado"), stateTone: .neutral, session: "—", headless: "—",
                      headlessTone: .neutral, notes: String(localized: "Se instala con el instalador oficial de Claude Code."))
            return
        }
        let headless = Self.headless(test)
        let notes = Self.notes(status)
        switch status.loggedIn {
        case true?:
            let version = status.version.map { String(localized: "listo · \($0)") } ?? String(localized: "listo")
            self.init(state: version, stateTone: .ok, session: Self.session(status), headless: headless.text,
                      headlessTone: headless.tone, notes: notes)
        case false?:
            self.init(state: String(localized: "sin sesión"), stateTone: .warning, session: "—", headless: headless.text,
                      headlessTone: headless.tone,
                      notes: String(localized: "Inicia sesión en ese servidor con «claude auth login»."))
        case nil:
            self.init(state: String(localized: "instalado"), stateTone: .warning, session: String(localized: "no se pudo saber"),
                      headless: headless.text, headlessTone: headless.tone, notes: notes)
        }
    }

    private init(state: String, stateTone: Tone, session: String, headless: String, headlessTone: Tone, notes: String) {
        self.state = state
        self.stateTone = stateTone
        self.session = session
        self.headless = headless
        self.headlessTone = headlessTone
        self.notes = notes
    }

    static func session(_ status: ClaudeEngineStatus) -> String {
        switch status.apiProvider?.lowercased() {
        case "bedrock": return "Amazon Bedrock"
        case "vertex": return "Google Vertex AI"
        case "foundry": return "Microsoft Foundry"
        default: break
        }
        guard let method = status.authMethod?.lowercased() else { return String(localized: "con sesión") }
        guard method == "claude.ai" else { return String(localized: "clave de API") }
        guard let plan = status.subscription?.lowercased(), !plan.isEmpty, plan != "null" else {
            return String(localized: "Suscripción")
        }
        let label: String = plan.prefix(1).uppercased() + String(plan.dropFirst())
        return String(localized: "Suscripción (\(label))")
    }

    private static func headless(_ test: ClaudeEngineTest?) -> (text: String, tone: Tone) {
        guard let test else { return (String(localized: "sin probar"), .neutral) }
        let when = test.at.formatted(date: .abbreviated, time: .shortened)
        return test.ok ? (String(localized: "probado · \(when)"), .ok) : (String(localized: "falló · \(when)"), .problem)
    }

    private static func notes(_ status: ClaudeEngineStatus) -> String {
        switch (status.argosHooks, status.vaultHooks) {
        case (true?, true?): return String(localized: "Hooks de Argos y de la bóveda instalados.")
        case (true?, _): return String(localized: "Hooks de Argos instalados.")
        case (false?, _): return String(localized: "Sin los hooks de Argos: el indicador de Claude no funciona en este servidor.")
        case (nil, _): return String(localized: "Sin ~/.claude/settings.json: aún no hay hooks de Argos.")
        }
    }
}
