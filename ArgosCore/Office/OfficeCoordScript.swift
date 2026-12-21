//
//  OfficeCoordScript.swift
//  ArgosCore
//
//  `argos-office-coord`: la Coordinación de la oficina (Argos 3.0, fase 2), con el usuario de
//  la oficina. Une propuestas duplicadas (`proposal.merged`: la sobrante queda dentro de la
//  otra en la Bandeja; nunca acepta ni descarta) y escribe el resumen del día a las 19:00,
//  hora de Colombia (`office.summary`, se ve en Hoy). Claude corre sin herramientas, sin MCP
//  y con tope de gasto; las uniones se validan aquí (mismo proyecto, ambas abiertas) y la
//  app vuelve a validarlas al plegar. Depende de `jq`; `date` de GNU o de BSD.
//

import Foundation

enum OfficeCoordScript {

    /// Súbela con CADA cambio de `source` o de las instrucciones de `OfficeCoordination`.
    static let version = "argos-office-coord 9"
    static let installedRelativePath = ".config/argos/office/bin/argos-office-coord"

    static let source: String = #"""
#!/bin/sh
# argos-office-coord 9
# Argos 3.0: Coordinacion de la oficina (cron a los 0, 15, 35 y 55 minutos).
#   argos-office-coord              pendientes de las ejecuciones de agentes que terminaron,
#                                   duplicados si hay propuestas nuevas y, a partir de las 19:00
#                                   (hora de Colombia, en la pasada de la hora en punto), el resumen
#   argos-office-coord followups    solo los pendientes de las ejecuciones
#   argos-office-coord dedupe       solo duplicados
#   argos-office-coord daily [--force]   solo el resumen de hoy
#   argos-office-coord daily --dry-run   escribe el resumen en pantalla, sin guardarlo en el log
# Cada respuesta de Claude queda en log/coord/ (14 dias) para poder revisar lo que decidio.
# Pendientes: lo que el resumen de un agente dice que queda por hacer pasa a la Bandeja como
# propuesta (proyecto y origen salen del log, nunca del modelo; una vez por ejecucion).
# Duplicados: proposal.merged (la sobrante queda dentro de la otra en la Bandeja; nada se acepta
# ni se descarta solo). Resumen: office.summary (se ve en Hoy); si Claude no puede escribirlo
# (boveda bloqueada, fallo), el resumen lo dice. Claude va sin herramientas, sin MCP y con tope.
set -u
umask 077
export TZ=America/Bogota
OFFICE=${ARGOS_OFFICE_HOME:-$HOME/.config/argos/office}
[ -f "$OFFICE/office.env" ] && . "$OFFICE/office.env"
INBOX=${ARGOS_OFFICE_INBOX:-/srv/argos-office/inbox}
CLAUDE=${ARGOS_OFFICE_CLAUDE:-$HOME/.local/bin/claude}
SECRET=${ARGOS_OFFICE_SECRET:-$HOME/.config/argos/bin/argos-secret}
WORK=$HOME/.config/argos/bin/argos-work
EVENTS=$HOME/.config/argos/work/events
MODEL=${OFFICE_MODEL_COORDINATION:-claude-sonnet-5-5}
BUDGET=${OFFICE_COORD_BUDGET_USD:-1.00}
SUMMARY_HOUR=${OFFICE_SUMMARY_HOUR:-19}
OWNER=${OFFICE_OWNER:-}
STATE=$OFFICE/state
METRICS=$OFFICE/metrics
MAX_SUMMARY_ATTEMPTS=4
mkdir -p "$STATE" "$METRICS" "$OFFICE/log/coord" || exit 1
\#(OfficeStatusShell.functions)
find "$STATE" -maxdepth 1 -name coord.lock -type d -mmin +60 -exec rmdir {} \; 2>/dev/null
mkdir "$STATE/coord.lock" 2>/dev/null || exit 0
work=
cleanup() { [ -n "$work" ] && rm -rf "$work"; rmdir "$STATE/coord.lock" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
work=$(mktemp -d "$STATE/coord.XXXXXX") || exit 1

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# Estado de la ultima pasada (lo ve la app en Oficina).
set_status() {
  jq -n --arg at "$(now_utc)" --arg state "$1" --arg message "$2" \
    '{at: $at, state: $state, message: $message}' > "$STATE/coord-status.tmp" \
    && mv -f "$STATE/coord-status.tmp" "$STATE/coord-status.json" && publish_status coord
}
vault_locked=
utc_of() { date -u -d "@$1" "+$2" 2>/dev/null || date -u -r "$1" "+$2"; }
ulids() {
  od -An -v -tu1 -N $(($1 * 10)) /dev/urandom | awk -v n="$1" -v ms="$2" '
    BEGIN { a = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"; t = ""; x = ms
            for (i = 0; i < 10; i++) { t = substr(a, x % 32 + 1, 1) t; x = int(x / 32) } }
    { for (i = 1; i <= NF; i++) b[k++] = $i }
    END { for (j = 0; j < n; j++) { r = ""; buf = 0; bits = 0
            for (i = 0; i < 10; i++) { buf = buf * 256 + b[j * 10 + i]; bits += 8
              while (bits >= 5) { bits -= 5; p = 2 ^ bits; r = r substr(a, int(buf / p) % 32 + 1, 1); buf = buf % p } }
            print t r } }'
}
# Hora del evento (UTC con milisegundos), su mes y $1 ULID de esa hora en $work/ids. Con $2, la
# hora queda despues de ese milisegundo (el resumen nuevo de un dia siempre manda sobre el anterior).
stamp() {
  ms=$(date +%s%3N 2>/dev/null)
  case $ms in ''|*[!0-9]*) ms=$(perl -MTime::HiRes=time -e 'printf("%.0f", time() * 1000)' 2>/dev/null) ;; esac
  case $ms in ''|*[!0-9]*) ms=$(( $(date +%s) * 1000 )) ;; esac
  case ${2:-} in ''|*[!0-9]*) ;; *) [ "$ms" -gt "$2" ] || ms=$(($2 + 1)) ;; esac
  sec=$((ms / 1000))
  ts=$(printf '%s.%03dZ' "$(utc_of "$sec" '%Y-%m-%dT%H:%M:%S')" $((ms % 1000)))
  month=$(utc_of "$sec" '%Y-%m')
  ulids "$1" "$ms" > "$work/ids"
}
append() {
  out=$(sh "$WORK" append < "$1") || return 1
  [ -f "$HOME/.config/argos/work/hub/conf" ] && ( sh "$WORK" sync > /dev/null 2>&1 & )
  printf '%s\n' "$out" | awk '/^ARGOS_WORK_APPENDED/ { print $2 }'
}
metric() {
  jq -n -c --arg at "$(now_utc)" --arg kind "$1" --argjson ok "$2" --arg note "$3" --rawfile out "$4" \
    '{at: $at, kind: $kind, ok: $ok, note: $note, cost_usd: (($out | fromjson? | .total_cost_usd?) // 0)}' \
    >> "$METRICS/coord.ndjson" 2>/dev/null || true
}
ask() {
  # ask <instrucciones> <entrada> <salida> [esquema]
  if [ -n "${4:-}" ]; then
    "$SECRET" exec --env ANTHROPIC_API_KEY=ANTHROPIC_API_KEY -- \
      "$CLAUDE" --bare -p --tools "" --strict-mcp-config --no-session-persistence \
        --model "$MODEL" --max-budget-usd "$BUDGET" --system-prompt-file "$1" \
        --json-schema "$(cat "$4")" --output-format json < "$2" > "$3" 2> "$3.err"
  else
    "$SECRET" exec --env ANTHROPIC_API_KEY=ANTHROPIC_API_KEY -- \
      "$CLAUDE" --bare -p --tools "" --strict-mcp-config --no-session-persistence \
        --model "$MODEL" --max-budget-usd "$BUDGET" --system-prompt-file "$1" \
        --output-format json < "$2" > "$3" 2> "$3.err"
  fi
}

# El log plegado: propuestas, tareas y resumenes por dia.
{ [ -d "$EVENTS" ] && find "$EVENTS" -name '*.json' -type f -exec awk 1 {} + ; } 2>/dev/null \
  | jq -R -c 'fromjson? // empty | objects' \
  | jq -s -c '
    def pref: if type == "object" and (.id | type) == "string" and (.name | type) == "string"
              then {id, name} + (if (.node | type) == "string" then {node} else {} end) else null end;
    map(select((.kind | type) == "string" and (.ts | type) == "string" and ((.task | type) == "string" or .kind == "office.summary")))
    | sort_by(.ts, .id)
    | reduce .[] as $e ({p: {}, t: {}, s: {}, r: {}};
        (if ($e.data | type) == "object" then $e.data else {} end) as $d
        | if $e.kind == "proposal.created" then
            if .p[$e.task] == null and ($d.title | type) == "string" then
              .p[$e.task] = {id: $e.task, ts: $e.ts, title: $d.title, kind: ($d.kind // "task"), project: ($d.project | pref),
                             from: ($d.source.from? // null), priority: ($d.priority // "normal"), due: ($d.due.day? // null),
                             followup_of: ($d.followup_of // null), status: "open"}
            else . end
          elif $e.kind == "proposal.accepted" and .p[$e.task] != null then .p[$e.task].status = "accepted"
          elif $e.kind == "proposal.rejected" and .p[$e.task] != null then .p[$e.task].status = "rejected"
          elif $e.kind == "proposal.resolved" and .p[$e.task].status? == "open" then
            .p[$e.task].status = "resolved" | .p[$e.task].resolved_ts = $e.ts
            | .p[$e.task].resolved_reason = ($d.reason | if type == "string" then . else null end)
            | .p[$e.task].via = ($d.via | if type == "string" then . else null end)
          elif $e.kind == "proposal.reopened" and .p[$e.task].status? == "resolved" then .p[$e.task].status = "open"
          elif $e.kind == "proposal.merged" and .p[$e.task] != null and ($d.into | type) == "string" then
            .p[$e.task].followup_of = $d.into | .p[$e.task].merged = true
          elif $e.kind == "task.created" or $e.kind == "task.updated" then
            .t[$e.task] = ((.t[$e.task] // {id: $e.task, ts: $e.ts, state: "pending"})
              + ($d | {title, state, priority} | with_entries(select(.value != null)))
              + (if ($d | has("project")) then {project: ($d.project | pref)} else {} end)
              + (if ($d | has("due")) then {due: ($d.due.day? // null)} else {} end)
              + (if $d.state == "done" then {done_ts: $e.ts} else {} end))
          elif $e.kind == "office.summary" and ($d.day | type) == "string" then
            .s[$d.day] = {ts: $e.ts, ok: ($d.ok != false)}
          elif $e.kind == "run.finished" and ($d.run | type) == "string" and ($d.summary | type) == "string" then
            .r[$d.run] = {run: $d.run, task: $e.task, ts: $e.ts, summary: $d.summary,
                          state: ($d.state | if type == "string" then . else null end),
                          verdict: ($d.verdict | if type == "string" then . else null end)}
          else . end)
  ' > "$work/log.json" || { echo 'argos-office-coord: no se pudo leer el log' >&2; exit 1; }

# --- Pendientes de las ejecuciones -------------------------------------------------------
# Una vez por ejecucion (state/coord-runs-seen), las de los ultimos 7 dias, hasta 10 por pasada.
# Con la boveda bloqueada o un fallo no se marca nada: se reintenta en la siguiente pasada.
followups() {
  touch "$STATE/coord-runs-seen"
  since=$(utc_of $(( $(date +%s) - 7 * 86400 )) '%Y-%m-%dT%H:%M:%S')
  jq -c --rawfile seen "$STATE/coord-runs-seen" --arg since "$since" '
    . as $l
    | ($seen | split("\n") | map(select(length > 0))) as $done
    | ([.t[] | select(.state == "pending" or .state == "running" or .state == "blocked" or .state == "review")]
       + [.p[] | select(.status == "open")]) as $open
    | [.r[] | select(.ts >= $since and (.run as $x | $done | index($x) | not))
       | . as $r | ($l.t[$r.task] // null) as $t
       | select($t != null and $t.project != null and ($t.project.node | type) == "string")
       | {run: $r.run, tarea: $t.title, proyecto: $t.project.name, estado: $r.state, veredicto: $r.verdict,
          resumen: ($r.summary | .[:6000]),
          abiertas: ($open | map(select(.project.id? == $t.project.id and .id != $r.task)) | sort_by(.ts) | .[-60:] | map(.title))}]
    | sort_by(.run) | .[:10]
  ' "$work/log.json" > "$work/followups-input.json" 2> "$work/followups-jq.err" || return 1
  [ "$(jq length "$work/followups-input.json")" -gt 0 ] || return 0
  { printf 'Ejecuciones de agentes que acaban de terminar. Devuelve sus pendientes segun el esquema.\n\n'
    cat "$work/followups-input.json"; } > "$work/followups-prompt.txt"
  ask "$OFFICE/prompts/coord-followups.md" "$work/followups-prompt.txt" "$work/followups-out.json" "$OFFICE/schemas/coord-followups.json"
  rc=$?
  cp "$work/followups-out.json" "$OFFICE/log/coord/followups-$(date -u +%Y%m%dT%H%M%SZ).json" 2>/dev/null
  if grep -q ARGOS_VAULT_LOCKED "$work/followups-out.json.err" 2>/dev/null; then vault_locked=1; return 0; fi
  so=$(jq -c 'if (.structured_output | type) == "object" then .structured_output
              else (.result // "" | fromjson? // empty) end' "$work/followups-out.json" 2>/dev/null)
  if [ "$rc" -ne 0 ] || [ -z "$so" ] || ! printf '%s' "$so" | jq -e '.pendientes | type == "array"' > /dev/null 2>&1; then
    metric followups false "$(head -c 300 "$work/followups-out.json.err" | tr '\n' ' ')" "$work/followups-out.json"
    return 1
  fi
  printf '%s' "$so" > "$work/followups-so.json"
  n=$(jq '[.pendientes[]?] | length' "$work/followups-so.json")
  added=0
  if [ "$n" -gt 0 ]; then
    stamp $((2 * n))
    jq -r --slurpfile log "$work/log.json" --slurpfile input "$work/followups-input.json" --rawfile ids "$work/ids" \
      --arg ts "$ts" --arg month "$month" '
      def line($n): tostring | gsub("[[:cntrl:]]"; " ") | gsub("^[[:space:]]+|[[:space:]]+$"; "") | .[:$n];
      def text($n): tostring | gsub("[\\x00-\\x08\\x0b-\\x1f\\x7f]"; " ") | gsub("^[[:space:]]+|[[:space:]]+$"; "") | .[:$n];
      def blank: gsub("[[:space:]]"; "") | length == 0;
      $log[0] as $l
      | ($input[0] | map({key: .run, value: .}) | from_entries) as $in
      | ($ids | split("\n") | map(select(length > 0))) as $u
      | [.pendientes[] | select((.run | type) == "string" and $in[.run] != null)]
      | group_by(.run) | map(.[:5]) | add // []
      | to_entries[]
      | .key as $i | .value as $q
      | $in[$q.run] as $r | $l.r[$q.run] as $run | $l.t[$run.task] as $t
      | (($q.titulo // "") | line(200)) as $title
      | select($title | blank | not)
      | (($q.cita // "") | text(600)) as $quote
      | {v: 1, id: $u[2 * $i], ts: $ts, task: $u[2 * $i + 1], kind: "proposal.created",
         by: {kind: "office", id: "coordinacion"},
         data: ({kind: "task", title: $title,
                 project: {id: $t.project.id, name: ($t.project.name | line(120)), node: ($t.project.node | line(64))},
                 source: ({kind: "agent", ref: ($run.task + "/" + $run.run), from: "Claude", chat: ($t.title | line(120))}
                          + (if ($quote | blank | not) and ($run.summary | contains($quote)) then {quote: $quote} else {} end)),
                 priority: (if ($q.prioridad | IN("low", "normal", "high")) then $q.prioridad else "normal" end)}
                + (if (($q.detalle // "") | text(4000) | blank | not) then {detail: ($q.detalle | text(4000))} else {} end))}
      | "\($month)/\(.id) \(tojson)"
    ' "$work/followups-so.json" > "$work/followups-events.txt" 2> "$work/followups-jq.err" || return 1
    if [ -s "$work/followups-events.txt" ]; then
      added=$(append "$work/followups-events.txt") || return 1
    fi
  fi
  jq -r '.[].run' "$work/followups-input.json" >> "$STATE/coord-runs-seen"
  tail -n 5000 "$STATE/coord-runs-seen" > "$STATE/coord-runs-seen.tmp" && mv -f "$STATE/coord-runs-seen.tmp" "$STATE/coord-runs-seen"
  metric followups true "${added:-0} pendientes" "$work/followups-out.json"
  return 0
}

# --- Duplicados ---------------------------------------------------------------------------
dedupe() {
  newest=$(jq -r '[.p[] | select(.status == "open") | .id] | max // ""' "$work/log.json")
  last=$(cat "$STATE/coord-dedupe-last" 2>/dev/null || true)
  [ -n "$newest" ] || return 0
  if [ -n "$last" ] && [ "$(printf '%s\n%s\n' "$newest" "$last" | sort | tail -n 1)" = "$last" ]; then return 0; fi
  jq -c '
    (.t | map(select(.state == "pending" or .state == "running" or .state == "blocked" or .state == "review") | select(.project != null))) as $tasks
    | [.p[] | select(.status == "open" and .project != null)] as $open
    | ($open | map(.project.id) | unique) as $ids
    | [$ids[] as $pid
       | {proyecto: ($open | map(select(.project.id == $pid)) | .[0].project.name), id: $pid,
          propuestas: ($open | map(select(.project.id == $pid)) | sort_by(.ts) | .[-80:]
                       | map({id, titulo: .title, tipo: .kind, de: .from, creada: .ts[0:10], seguimiento_de: .followup_of})),
          tareas: ($tasks | map(select(.project.id == $pid)) | sort_by(.ts) | .[-80:] | map({id, titulo: .title, estado: .state}))}
       | select((.propuestas | length) + (.tareas | length) >= 2 and (.propuestas | length) >= 1)]
  ' "$work/log.json" > "$work/dedupe-input.json"
  if [ "$(jq length "$work/dedupe-input.json")" -eq 0 ]; then
    printf '%s\n' "$newest" > "$STATE/coord-dedupe-last"
    return 0
  fi
  { printf 'Revision de duplicados. Devuelve las uniones segun el esquema.\n\n'; cat "$work/dedupe-input.json"; } > "$work/dedupe-prompt.txt"
  ask "$OFFICE/prompts/coord-dedupe.md" "$work/dedupe-prompt.txt" "$work/dedupe-out.json" "$OFFICE/schemas/coord-dedupe.json"
  rc=$?
  cp "$work/dedupe-out.json" "$OFFICE/log/coord/dedupe-$(date -u +%Y%m%dT%H%M%SZ).json" 2>/dev/null
  if grep -q ARGOS_VAULT_LOCKED "$work/dedupe-out.json.err" 2>/dev/null; then vault_locked=1; return 0; fi
  so=$(jq -c 'if (.structured_output | type) == "object" then .structured_output
              else (.result // "" | fromjson? // empty) end' "$work/dedupe-out.json" 2>/dev/null)
  if [ "$rc" -ne 0 ] || [ -z "$so" ] || ! printf '%s' "$so" | jq -e '.merges | type == "array"' > /dev/null 2>&1; then
    metric dedupe false "$(head -c 300 "$work/dedupe-out.json.err" | tr '\n' ' ')" "$work/dedupe-out.json"
    return 1
  fi
  printf '%s' "$so" > "$work/dedupe-so.json"
  n=$(jq '.merges | length' "$work/dedupe-so.json")
  merged=0
  if [ "$n" -gt 0 ]; then
    stamp "$n"
    jq -r --slurpfile log "$work/log.json" --rawfile ids "$work/ids" --arg ts "$ts" --arg month "$month" '
      def line($n): tostring | gsub("[[:cntrl:]]"; " ") | .[:$n];
      $log[0] as $l
      | ($ids | split("\n") | map(select(length > 0))) as $u
      | (.merges // []) | to_entries[]
      | .key as $i | .value as $m
      | select(($m.id | type) == "string" and ($m.into | type) == "string" and $m.id != $m.into)
      | $l.p[$m.id] as $p
      | select($p != null and $p.status == "open" and $p.project != null and $p.followup_of != $m.into)
      | ($l.p[$m.into] // null) as $tp | ($l.t[$m.into] // null) as $tt
      | select(($tp != null and $tp.status == "open" and $tp.project.id == $p.project.id and $tp.followup_of != $m.id)
               or ($tt != null and ($tt.state == "pending" or $tt.state == "running" or $tt.state == "blocked" or $tt.state == "review")
                   and $tt.project.id == $p.project.id))
      | {v: 1, id: $u[$i], ts: $ts, task: $m.id, kind: "proposal.merged", by: {kind: "office", id: "coordinacion"},
         data: ({into: $m.into} + (if ($m.reason | type) == "string" and ($m.reason | gsub("[[:space:]]"; "") | length) > 0
                                   then {reason: ($m.reason | line(300))} else {} end))}
      | "\($month)/\(.id) \(tojson)"
    ' "$work/dedupe-so.json" > "$work/dedupe-events.txt" 2> "$work/dedupe-jq.err" || return 1
    if [ -s "$work/dedupe-events.txt" ]; then
      merged=$(append "$work/dedupe-events.txt") || return 1
    fi
  fi
  printf '%s\n' "$newest" > "$STATE/coord-dedupe-last"
  metric dedupe true "${merged:-0} uniones" "$work/dedupe-out.json"
  return 0
}

# --- Resumen del dia ----------------------------------------------------------------------
daily() {
  day=$(date +%F)
  if [ "${1:-}" != "--force" ] && [ "${1:-}" != "--dry-run" ]; then
    [ "$(date +%H)" -ge "$SUMMARY_HOUR" ] || return 0
    [ "$(jq -r --arg d "$day" '.s[$d].ok // empty' "$work/log.json")" = "true" ] && return 0
    attempts=$(cat "$STATE/summary-$day.attempts" 2>/dev/null || echo 0)
    [ "$attempts" -lt "$MAX_SUMMARY_ATTEMPTS" ] || return 0
    printf '%s\n' $((attempts + 1)) > "$STATE/summary-$day.attempts"
  fi
  find "$STATE" -maxdepth 1 -name 'summary-*.attempts' -mtime +7 -exec rm -f {} + 2>/dev/null
  vs=$("$SECRET" status 2>&1 | head -n 1)
  case $vs in
    'ARGOS_VAULT_UNLOCKED '*)
      exp=$(printf '%s\n' "$vs" | awk '{ print $2 }')
      case $exp in ''|*[!0-9]*) vault=desbloqueada ;;
        *) vault="desbloqueada hasta $(date -d "@$exp" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$exp" '+%Y-%m-%d %H:%M')" ;; esac ;;
    *ARGOS_VAULT_LOCKED*) vault=bloqueada ;;
    *) vault='sin datos' ;;
  esac
  touch "$METRICS/rounds.ndjson" "$METRICS/coord.ndjson"
  cat "$(dirname "$INBOX")/whatsapp-status.json" > "$work/fetch.json" 2>/dev/null || : > "$work/fetch.json"
  cat "$STATE/round-status.json" > "$work/round.json" 2>/dev/null || : > "$work/round.json"
  cat "$STATE/gmail-status.json" > "$work/gmail.json" 2>/dev/null || : > "$work/gmail.json"
  cat "$STATE/meet-status.json" > "$work/meet.json" 2>/dev/null || : > "$work/meet.json"
  touch "$METRICS/gmail.ndjson" "$METRICS/meet.ndjson"
  # Colombia no cambia de hora: el dia va de las 05:00 a las 05:00 UTC.
  jq -c --arg day "$day" --arg now "$(date '+%Y-%m-%d %H:%M')" --arg vault "$vault" --arg owner "$OWNER" \
    --rawfile rounds "$METRICS/rounds.ndjson" --rawfile coord "$METRICS/coord.ndjson" \
    --rawfile fetch "$work/fetch.json" --rawfile round "$work/round.json" --rawfile gmail "$work/gmail.json" \
    --rawfile gmailm "$METRICS/gmail.ndjson" --rawfile meet "$work/meet.json" --rawfile meetm "$METRICS/meet.ndjson" '
    . as $l
    | ($day + "T05:00:00Z") as $s
    | ($s | fromdateiso8601 + 86400 | todate) as $e
    | ($s | sub("Z$"; ".000Z")) as $sm | ($e | sub("Z$"; ".000Z")) as $em
    | def pname: .project.name? // "Sin proyecto";
      ($rounds | split("\n") | map(fromjson? // empty) | map(select((.at // "") >= $s and (.at // "") < $e))) as $r
    | ($coord | split("\n") | map(fromjson? // empty) | map(select((.at // "") >= $s and (.at // "") < $e))) as $c
    | ($gmailm | split("\n") | map(fromjson? // empty) | map(select((.at // "") >= $s and (.at // "") < $e))) as $g
    | ($meetm | split("\n") | map(fromjson? // empty) | map(select((.at // "") >= $s and (.at // "") < $e))) as $mt
    | [.p[] | select(.ts >= $sm and .ts < $em)] as $new
    | {dia: $day, ahora: $now, dueno: $owner,
       nuevas: ($new | sort_by(.ts) | map({titulo: .title, tipo: .kind, proyecto: pname, de: .from, prioridad: .priority,
                                           estado: .status,
                                           seguimiento_de: (.followup_of as $f | if $f == null then null
                                                            else ($l.p[$f].title // $l.t[$f].title // "otra propuesta") end)})),
       abiertas_anteriores: ([.p[] | select(.status == "open" and .ts < $sm)] | sort_by(.ts)
                             | map({titulo: .title, tipo: .kind, proyecto: pname, desde: .ts[0:10], prioridad: .priority, vence: .due})),
       resueltas_hoy: ([.p[] | select(.status == "resolved" and .via == null
                                       and (.resolved_ts // "") >= $sm and (.resolved_ts // "") < $em)]
                       | map({titulo: .title, proyecto: pname, motivo: .resolved_reason})),
       tareas_hechas_hoy: ([.t[] | select((.done_ts // "") >= $sm and (.done_ts // "") < $em and .state == "done")]
                           | map({titulo: .title, proyecto: pname})),
       tareas_vencidas_o_para_hoy: ([.t[] | select((.state == "pending" or .state == "running" or .state == "blocked" or .state == "review")
                                                   and .due != null and .due <= $day)]
                                    | map({titulo: .title, proyecto: pname, vence: .due, estado: .state})),
       tareas_en_marcha_o_bloqueadas: ([.t[] | select(.state == "running" or .state == "blocked")]
                                       | map({titulo: .title, proyecto: pname, estado: .state})),
       tareas_por_revisar: ([.t[] | select(.state == "review")] | map({titulo: .title, proyecto: pname})),
       oficina: {rondas: ($r | length), rondas_fallidas: ($r | map(select(.ok == false)) | length),
                 mensajes_leidos: ($r | map(.messages // 0) | add // 0),
                 coste_usd: (($r + $c) | map(.cost_usd // 0) | add // 0),
                 lectura_whatsapp: ($fetch | fromjson? // "sin datos"),
                 lectura_gmail: {estado: ($gmail | fromjson? // "sin datos"), pasadas: ($g | map(select(.kind == "fetch")) | length),
                                 correos: ($g | map(.messages // 0) | add // 0),
                                 coste_suscripcion_usd: ($g | map(.cost_usd // 0) | add // 0)},
                 lectura_reuniones: {estado: ($meet | fromjson? // "sin datos"), pasadas: ($mt | map(select(.kind == "list")) | length),
                                     reuniones_leidas: ($mt | map(select(.kind == "read") | .meetings // 0) | add // 0),
                                     coste_suscripcion_usd: ($mt | map(.cost_usd // 0) | add // 0)},
                 ultima_ronda: ($round | fromjson? // "sin datos"),
                 boveda: $vault}}
  ' "$work/log.json" > "$work/daily-input.json" 2> "$work/daily-jq.err" || {
    printf '{"dia":"%s","error":"no se pudieron reunir los datos"}\n' "$day" > "$work/daily-input.json"
  }
  { printf 'Resumen del dia %s (hora de Colombia). Escribe el resumen en Markdown.\n\n' "$day"
    cat "$work/daily-input.json"; } > "$work/daily-prompt.txt"
  ask "$OFFICE/prompts/coord-daily.md" "$work/daily-prompt.txt" "$work/daily-out.json"
  rc=$?
  cp "$work/daily-out.json" "$OFFICE/log/coord/daily-$(date -u +%Y%m%dT%H%M%SZ).json" 2>/dev/null
  ok=true
  if [ "$rc" -eq 0 ] && jq -e '.is_error != true and (.result | type) == "string" and (.result | length) > 0' "$work/daily-out.json" > /dev/null 2>&1; then
    jq -r '.result' "$work/daily-out.json" > "$work/daily-text.md"
  else
    ok=false
    if grep -q ARGOS_VAULT_LOCKED "$work/daily-out.json.err" 2>/dev/null; then
      vault_locked=1
      why='la bóveda de la oficina está bloqueada. Desbloquéala desde Argos en el iPhone.'
    else
      why="Claude no respondió (código $rc). $(head -c 200 "$work/daily-out.json.err" | tr '\n' ' ')"
    fi
    jq -r --arg why "$why" '
      "Coordinación no pudo escribir el resumen de hoy: \($why)\n\n"
      + "- Propuestas nuevas: \(.nuevas // [] | length) (\(.nuevas // [] | map(select(.prioridad == "high")) | length) urgentes)\n"
      + "- Siguen abiertas de días anteriores: \(.abiertas_anteriores // [] | length)\n"
      + "- Tareas vencidas o para hoy: \(.tareas_vencidas_o_para_hoy // [] | length)\n"
      + "- Rondas de recepción: \(.oficina.rondas // 0) (\(.oficina.rondas_fallidas // 0) fallidas)"
    ' "$work/daily-input.json" > "$work/daily-text.md" 2>/dev/null || printf 'Coordinación no pudo escribir el resumen de hoy: %s\n' "$why" > "$work/daily-text.md"
  fi
  if [ "${1:-}" = "--dry-run" ]; then
    cat "$work/daily-text.md"
    metric daily-dry-run "$ok" "$day" "$work/daily-out.json"
    return 0
  fi
  prev=$(jq -r --arg d "$day" '.s[$d].ts // empty
    | (.[0:19] + "Z" | fromdateiso8601) * 1000 + (.[20:23] | tonumber? // 0) | floor' "$work/log.json" 2>/dev/null)
  stamp 1 "$prev"
  jq -n -r --rawfile text "$work/daily-text.md" --rawfile ids "$work/ids" --arg ts "$ts" --arg month "$month" \
    --arg day "$day" --argjson ok "$ok" '
    ($ids | split("\n") | map(select(length > 0)) | .[0]) as $id
    | {v: 1, id: $id, ts: $ts, kind: "office.summary", by: {kind: "office", id: "coordinacion"},
       data: {day: $day, tz: "America/Bogota", ok: $ok,
              text: ($text | gsub("[\\x00-\\x08\\x0b-\\x1f\\x7f]"; " ") | sub("[[:space:]]+$"; "") | .[:12000])}}
    | "\($month)/\(.id) \(tojson)"
  ' > "$work/daily-event.txt" || return 1
  append "$work/daily-event.txt" > /dev/null || return 1
  cp "$work/daily-text.md" "$OFFICE/log/coord/summary-$day.md" 2>/dev/null
  metric daily "$ok" "$day" "$work/daily-out.json"
  find "$OFFICE/log/coord" -name 'summary-*.md' -mtime +30 -exec rm -f {} + 2>/dev/null
  find "$OFFICE/log/coord" -name '*.json' -mtime +14 -exec rm -f {} + 2>/dev/null
  [ "$ok" = true ]
}

case ${1:-run} in
  run)
    if paused; then set_status paused "en pausa: no ordena ni escribe el resumen hasta que la reanudes"; exit 0; fi
    failed=
    followups || failed="pendientes"
    dedupe || failed="${failed:+$failed, }duplicados"
    if [ "$(date +%M)" -lt 15 ]; then daily || failed="${failed:+$failed, }resumen"; fi
    if [ -n "$vault_locked" ]; then set_status locked "boveda bloqueada: desbloqueala desde Argos"
    elif [ -n "$failed" ]; then set_status error "fallo: $failed (detalles en log/coord)"
    else set_status ok "${added:-0} pendientes nuevos, ${merged:-0} duplicados unidos"; fi
    exit 0 ;;
  followups) followups ;;
  dedupe) dedupe ;;
  daily) shift; daily "${1:-}" ;;
  *) echo 'uso: argos-office-coord [run|followups|dedupe|daily [--force|--dry-run]]' >&2; exit 64 ;;
esac

"""#
}
