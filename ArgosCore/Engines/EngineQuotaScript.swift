//
//  EngineQuotaScript.swift
//  ArgosCore
//
//  Cuánta cuota lleva gastada cada motor, leída en el servidor sin llamar al CLI (lógica pura:
//  solo construye texto). Claude la deja la statusline de Argos en `claude-limits.json` (ver
//  `ClaudeTaskScript`); Codex la anota en cada sesión (`rate_limits` de sus eventos
//  `token_count`, en `~/.codex/sessions/AAAA/MM/DD/rollout-*.jsonl`):
//      "rate_limits":{"limit_id":"codex",…,"primary":{"used_percent":17.0,"window_minutes":10080,
//      "resets_at":1798422587},"secondary":null,…}
//  Muse Code la trae en cada turno (`run.usage`); el script de su agente deja el último en
//  `MuseAgentScript.usageRelativePath`:
//      "allowance":{"tier":null,"window":{"used_percent":12,"resets_at_ms":1797926208000},
//      "weekly":{"used_percent":3,"resets_at_ms":1798416000000},…}
//  Lo usan el despachador de encargos (reparto automático y frenos) y Motores.
//

import Foundation

enum EngineQuotaScript {

    /// Tope de lo que se lee de cada sesión, desde el final: el último `rate_limits` está ahí.
    static let maxSessionTailBytes = 4 * 1024 * 1024

    /// `codex_used`: el porcentaje más alto (entero) de las ventanas de Codex que aún no se
    /// reiniciaron, según la sesión más reciente que lo anotó (de las 5 últimas); 0 si sus ventanas
    /// ya se reiniciaron y nada si no hay ninguna. No lee ningún archivo de credenciales.
    static let codexUsed = #"""
        codex_used() {
          ls -t "${CODEX_HOME:-$HOME/.codex}"/sessions/*/*/*/rollout-*.jsonl 2>/dev/null | head -n 5 | while IFS= read -r f; do
            l=$(tail -c \#(maxSessionTailBytes) "$f" 2>/dev/null | grep -a '"rate_limits":{' | tail -n 1 | sed 's/.*"rate_limits"://')
            [ -n "$l" ] || continue
            printf '%s\n' "$l" | LC_ALL=C awk -v now="$(date +%s)" '
              { while (match($0, /"(primary|secondary)":[{][^}]*[}]/)) {
                  r = substr($0, RSTART, RLENGTH); $0 = substr($0, RSTART + RLENGTH); u = ""; e = 0
                  if (match(r, /"used_percent":[0-9.]+/)) u = substr(r, RSTART + 15, RLENGTH - 15)
                  if (match(r, /"resets_at":[0-9]+/)) e = substr(r, RSTART + 12, RLENGTH - 12)
                  if (u != "" && e + 0 > now && u + 0 > m) m = u + 0 } }
              END { printf "%d\n", m }'
            break
          done
        }
        """#

    /// `muse_used`: el porcentaje más alto (entero) de las ventanas de Muse que aún no se
    /// reiniciaron, según su último turno; 0 si ya se reiniciaron y nada si no hay ninguno.
    static let museUsed = #"""
        muse_used() {
          f="$HOME/\#(MuseAgentScript.usageRelativePath)"
          [ -f "$f" ] || return 0
          LC_ALL=C awk -v now="$(date +%s)" '
            { while (match($0, /"used_percent":[0-9.]+,"resets_at_ms":[0-9]+/)) {
                r = substr($0, RSTART, RLENGTH); $0 = substr($0, RSTART + RLENGTH); seen = 1
                split(r, a, /[:,]/); if (a[4] / 1000 > now + 0 && a[2] + 0 > m) m = a[2] + 0 } }
            END { if (seen) printf "%d\n", m }' "$f" 2>/dev/null
        }
        """#
}
