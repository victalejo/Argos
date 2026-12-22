//
//  OfficeReplyScript.swift
//  ArgosCore
//
//  `argos-office-reply`: Comunicación, el puesto de la oficina que redacta la respuesta a quien
//  pidió una tarea por WhatsApp cuando queda hecha (Argos 3.0, fase 4), con el usuario de la
//  oficina. Solo escribe borradores (`reply.drafted`): nunca envía. Envía el central cuando el
//  usuario lo aprueba desde la app (`argos-office-fetch reply`). Claude corre sin herramientas,
//  sin MCP y con tope de gasto; lo que devuelve se valida aquí (una tarea de la entrada, un
//  texto limpio y corto) y la app vuelve a validarlo al plegar. Depende de `jq`.
//

import Foundation

enum OfficeReplyScript {

    /// Súbela con CADA cambio de `source` o de las instrucciones de `OfficeCommunication`.
    static let version = "argos-office-reply 4"
    static let installedRelativePath = ".config/argos/office/bin/argos-office-reply"

    static let source: String = #"""
#!/bin/sh
# argos-office-reply 4
# Argos 3.0: Comunicacion de la oficina (cron cada 5 minutos, a los 2, 7, 12... de cada hora).
#   argos-office-reply             borradores de respuesta de las tareas de WhatsApp y de correo hechas
#   argos-office-reply --dry-run   muestra lo que se le pasaria a Claude, sin llamarlo
# Un borrador (reply.drafted) por tarea y por ciclo: el de una tarea que se hizo desde que se instalo
# este puesto (state/reply-since; nada de lo anterior) y el de cada vez que el dueno pide otro
# (reply.requested, con su indicacion). Nunca envia nada: lo envia el central (o, si es un correo,
# la oficina desde la cola que deja el central) cuando el dueno lo aprueba. Cada respuesta de Claude queda en log/reply/ (14 dias); un fallo se reintenta en la
# pasada siguiente y, a la tercera, esa tarea se deja (el dueno puede pedirla otra vez).
set -u
umask 077
export TZ=America/Bogota
OFFICE=${ARGOS_OFFICE_HOME:-$HOME/.config/argos/office}
[ -f "$OFFICE/office.env" ] && . "$OFFICE/office.env"
CLAUDE=${ARGOS_OFFICE_CLAUDE:-$HOME/.local/bin/claude}
SECRET=${ARGOS_OFFICE_SECRET:-$HOME/.config/argos/bin/argos-secret}
WORK=$HOME/.config/argos/bin/argos-work
EVENTS=$HOME/.config/argos/work/events
MODEL=${OFFICE_MODEL_COMMUNICATION:-claude-opus-5-5}
BUDGET=${OFFICE_REPLY_BUDGET_USD:-1.00}
OWNER=${OFFICE_OWNER:-}
STATE=$OFFICE/state
METRICS=$OFFICE/metrics
MAX_PER_PASS=10
MAX_ATTEMPTS=3
TEXT_LIMIT=1500
INBOX=${ARGOS_OFFICE_INBOX:-/srv/argos-office/inbox}
mkdir -p "$STATE" "$METRICS" "$OFFICE/log/reply" || exit 1
\#(OfficeStatusShell.functions)
# `reply.lock` es el cerrojo de los envios de argos-office-fetch (un archivo) y, con la oficina en
# un solo usuario, comparten esta carpeta: el de este puesto es `draft.lock`. La carpeta que dejo
# la version 3 se quita (vacia), porque el lector no puede abrirla.
[ -d "$STATE/reply.lock" ] && rmdir "$STATE/reply.lock" 2>/dev/null
find "$STATE" -maxdepth 1 -name draft.lock -type d -mmin +60 -exec rmdir {} \; 2>/dev/null
mkdir "$STATE/draft.lock" 2>/dev/null || exit 0
work=
cleanup() { [ -n "$work" ] && rm -rf "$work"; rmdir "$STATE/draft.lock" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
work=$(mktemp -d "$STATE/reply.XXXXXX") || exit 1

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# Estado de la ultima pasada (lo ve la app en Oficina).
set_status() {
  jq -n --arg at "$(now_utc)" --arg state "$1" --arg message "$2" \
    '{at: $at, state: $state, message: $message}' > "$STATE/reply-status.tmp" \
    && mv -f "$STATE/reply-status.tmp" "$STATE/reply-status.json" && publish_status reply
}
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
# Hora del evento (UTC con milisegundos), su mes y $1 ULID de esa hora en $work/ids.
stamp() {
  ms=$(date +%s%3N 2>/dev/null)
  case $ms in ''|*[!0-9]*) ms=$(perl -MTime::HiRes=time -e 'printf("%.0f", time() * 1000)' 2>/dev/null) ;; esac
  case $ms in ''|*[!0-9]*) ms=$(( $(date +%s) * 1000 )) ;; esac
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
# El coste va al mismo registro que la Coordinacion: el resumen del dia lo suma.
metric() {
  jq -n -c --arg at "$(now_utc)" --argjson ok "$1" --arg note "$2" --rawfile out "$3" \
    '{at: $at, kind: "reply", ok: $ok, note: $note, cost_usd: (($out | fromjson? | .total_cost_usd?) // 0)}' \
    >> "$METRICS/coord.ndjson" 2>/dev/null || true
}

if paused && [ "${1:-}" != "--dry-run" ]; then set_status paused "en pausa: no redacta hasta que la reanudes"; exit 0; fi
[ -s "$STATE/reply-since" ] || printf '%s\n' "$(date -u +%Y-%m-%dT%H:%M:%S).000Z" > "$STATE/reply-since"
since=$(head -n 1 "$STATE/reply-since")
recent="$(utc_of $(( $(date +%s) - 7 * 86400 )) '%Y-%m-%dT%H:%M:%S').000Z"
[ -s "$STATE/reply-attempts.json" ] || echo '{}' > "$STATE/reply-attempts.json"

# El log plegado: tareas, comentarios del dueno, resumenes de agentes y ciclos de respuesta
# (mismas reglas que la app: pedir abre un ciclo, enviar, encolar o no responder lo cierran y un
# fallo al enviar lo reabre).
{ [ -d "$EVENTS" ] && find "$EVENTS" -name '*.json' -type f -exec awk 1 {} + ; } 2>/dev/null \
  | jq -R -c 'fromjson? // empty | objects' \
  | jq -s -c '
    def pending: (. // "requested") | IN("requested", "drafted", "failed");
    map(select((.kind | type) == "string" and (.ts | type) == "string" and (.task | type) == "string"
               and (.id | type) == "string"))
    | sort_by(.ts, .id)
    | reduce .[] as $e ({t: {}, c: {}, y: {}, r: {}, s: []};
        (if ($e.data | type) == "object" then $e.data else {} end) as $d
        | if $e.kind == "task.created" or $e.kind == "task.updated" then
            .t[$e.task] = ((.t[$e.task] // {id: $e.task, state: "pending", created: false, notes: ""})
              + ($d | {title, state, notes} | with_entries(select(.value | type == "string")))
              + (if $e.kind == "task.created" then {created: true} else {} end)
              + (if ($d | has("project")) then {project: ($d.project | if type == "object" and (.id | type) == "string"
                                                                   then {id, name} else null end)} else {} end)
              + (if ($d | has("source")) then {source: ($d.source | if type == "object" then . else null end)} else {} end)
              + (if $d.state == "done" then {done_ts: $e.ts} else {} end))
          elif $e.kind == "task.comment" and $e.by.kind? == "device" and ($d.text | type) == "string" then
            .c[$e.task] = ((.c[$e.task] // []) + [$d.text])
          elif $e.kind == "run.finished" and ($d.summary | type) == "string" then
            .y[$e.task] = ((.y[$e.task] // {}) + {last: $d.summary}
                           + (if $d.state == "done" then {done: $d.summary} else {} end))
          elif $e.kind == "reply.requested" then
            .r[$e.task] = {status: "requested", cycle: $e.id, draft: (.r[$e.task].draft // null),
                           hint: ($d.hint | if type == "string" then . else null end)}
          elif $e.kind == "reply.drafted" and ($d.text | type) == "string" and (.r[$e.task].status | pending) then
            .r[$e.task] = ((.r[$e.task] // {cycle: "first"}) + {status: "drafted", draft: $d.text})
          elif $e.kind == "reply.dismissed" and (.r[$e.task].status | pending) then
            .r[$e.task] = ((.r[$e.task] // {cycle: "first"}) + {status: "dismissed"})
          elif $e.kind == "reply.queued" and ($d.text | type) == "string" then
            .r[$e.task] = ((.r[$e.task] // {cycle: "first"}) + {status: "queued"})
          elif $e.kind == "reply.failed" and .r[$e.task].status? == "queued" then
            .r[$e.task] += {status: "failed"}
          elif $e.kind == "reply.sent" and ($d.text | type) == "string" then
            .r[$e.task] = ((.r[$e.task] // {cycle: "first"}) + {status: "sent"})
            | .s += [{task: $e.task, ts: $e.ts, text: $d.text}]
          else . end)
  ' > "$work/log.json" || { echo 'argos-office-reply: no se pudo leer el log' >&2; set_status error "no se pudo leer el log"; exit 1; }

# Lo que espera borrador: hecho, de WhatsApp o de correo y sin respuesta desde que se instalo el puesto
# (de la ultima semana), o con una peticion abierta; menos lo que ya fallo MAX_ATTEMPTS veces en su
# ciclo. Los ejemplos del tono del dueno son del mismo canal: un correo no se escribe como un chat.
jq -c --arg since "$since" --arg recent "$recent" --arg owner "$OWNER" --argjson max "$MAX_PER_PASS" \
  --argjson tries "$MAX_ATTEMPTS" --slurpfile attempts "$STATE/reply-attempts.json" '
  def chatof: (.chat_id? // null) as $c
    | if ($c | type) == "string" and $c != "" then $c
      else ((.ref? // "") | if type == "string" then split("_") else [] end
            | if length >= 3 and (.[0] | IN("true", "false")) then .[1] else "" end) end;
  def channel: if .source.kind? == "gmail" then "correo" else "whatsapp" end;
  . as $l
  | ($l.s | map(. as $x | ($l.t[$x.task] // {}) as $xt
                | $x + {chat: (($xt.source // {}) | chatof), project: ($xt.project.id? // null),
                        canal: ($xt | channel)})) as $sent
  | [.t[] | select(.created and .state == "done" and (.source.kind? | IN("whatsapp", "gmail")) and (.title | type) == "string")
     | . as $t | ($l.r[$t.id] // null) as $r
     | select(($r == null and (.done_ts // "") >= $since and (.done_ts // "") >= $recent)
              or ($r != null and $r.status == "requested"))
     | ($t.id + ":" + ($r.cycle? // "first")) as $key
     | select(($attempts[0][$key] // 0) < $tries)
     | ($t.source | chatof) as $chat
     | ($t | channel) as $canal
     | {tarea: $t.id, clave: $key, ts: ($t.done_ts // ""), canal: $canal, titulo: $t.title, detalle: ($t.notes | .[:1500]),
        proyecto: ($t.project.name? // null), de: ($t.source.from? // null)}
       + (if $canal == "correo" then {asunto: ($t.source.chat? // null)}
          else {chat: ($t.source.chat? // null), es_grupo: ($chat | endswith("@g.us"))} end)
       + {cita: ($t.source.quote? // null),
        resumen: (($l.y[$t.id].done? // $l.y[$t.id].last? // null) | if type == "string" then .[:3000] else null end),
        notas_del_dueno: (($l.c[$t.id] // []) | .[-2:] | join("\n\n") | .[:1000] | if . == "" then null else . end),
        indicacion: ($r.hint? // null), borrador_anterior: (if $r != null then $r.draft else null end),
        ejemplos: ((($sent | map(select(.chat == $chat and $chat != "")) | sort_by(.ts) | .[-5:])
                    + ($sent | map(select(.chat != $chat and .canal == $canal and .project != null and .project == $t.project.id?))
                       | sort_by(.ts) | .[-3:]))
                   | map(.text | .[:600]))}]
  | sort_by(.ts) | .[:$max]
  | {dueno: (if $owner == "" then null else $owner end), tareas: .}
' "$work/log.json" > "$work/input.json" 2> "$work/jq.err" || { echo 'argos-office-reply: no se pudo preparar la entrada' >&2; set_status error "no se pudo preparar la entrada"; exit 1; }

n=$(jq '.tareas | length' "$work/input.json")
[ "$n" -gt 0 ] || { [ "${1:-}" = "--dry-run" ] || set_status ok "nada por redactar"; exit 0; }
{ printf 'Tareas hechas que esperan respuesta. Devuelve una por tarea segun el esquema.\n\n'
  jq 'del(.tareas[].clave, .tareas[].ts)' "$work/input.json"; } > "$work/prompt.txt"
if [ "${1:-}" = "--dry-run" ]; then cat "$work/prompt.txt"; exit 0; fi

"$SECRET" exec --env ANTHROPIC_API_KEY=ANTHROPIC_API_KEY -- \
  "$CLAUDE" --bare -p --tools "" --strict-mcp-config --no-session-persistence \
    --model "$MODEL" --max-budget-usd "$BUDGET" --system-prompt-file "$OFFICE/prompts/reply.md" \
    --json-schema "$(cat "$OFFICE/schemas/reply.json")" --output-format json \
    < "$work/prompt.txt" > "$work/out.json" 2> "$work/out.json.err"
rc=$?
cp "$work/out.json" "$OFFICE/log/reply/reply-$(date -u +%Y%m%dT%H%M%SZ).json" 2>/dev/null
find "$OFFICE/log/reply" -name '*.json' -mtime +14 -exec rm -f {} + 2>/dev/null
# Boveda bloqueada: nada cuenta como intento; se reintenta cuando se desbloquee.
if grep -q ARGOS_VAULT_LOCKED "$work/out.json.err" 2>/dev/null; then
  set_status locked "boveda bloqueada: desbloqueala desde Argos"; exit 0
fi
so=$(jq -c 'if (.structured_output | type) == "object" then .structured_output
            else (.result // "" | fromjson? // empty) end' "$work/out.json" 2>/dev/null)
if [ "$rc" -ne 0 ] || [ -z "$so" ] || ! printf '%s' "$so" | jq -e '.respuestas | type == "array"' > /dev/null 2>&1; then
  so='{"respuestas":[]}'
  ok=false
else
  ok=true
fi
printf '%s' "$so" > "$work/so.json"

stamp "$n"
jq -r --slurpfile input "$work/input.json" --rawfile ids "$work/ids" --arg ts "$ts" --arg month "$month" \
  --argjson limit "$TEXT_LIMIT" '
  def clean: tostring | gsub("\r\n?"; "\n") | gsub("[\\x00-\\x08\\x0b-\\x1f\\x7f]"; " ")
             | gsub("^[[:space:]]+|[[:space:]]+$"; "");
  ($input[0].tareas | map({key: .tarea, value: .}) | from_entries) as $in
  | ($ids | split("\n") | map(select(length > 0))) as $u
  | [.respuestas[]? | select((.tarea | type) == "string" and $in[.tarea] != null and (.texto | type) == "string")]
  | unique_by(.tarea) | to_entries[]
  | .key as $i | .value as $q
  | ($q.texto | clean) as $text
  | select(($text | length) > 0 and ($text | length) <= $limit)
  | {v: 1, id: $u[$i], ts: $ts, task: $q.tarea, kind: "reply.drafted", by: {kind: "office", id: "comunicacion"},
     data: ({channel: (if $in[$q.tarea].canal == "correo" then "gmail" else "whatsapp" end), text: $text}
            + (if ($in[$q.tarea].indicacion | type) == "string" then {hint: $in[$q.tarea].indicacion} else {} end))}
  | "\($month)/\(.id) \(tojson)"
' "$work/so.json" > "$work/events.txt" 2> "$work/jq.err" || : > "$work/events.txt"
drafted=0
if [ -s "$work/events.txt" ]; then
  drafted=$(append "$work/events.txt") || {
    metric false 'no se pudo guardar en el log' "$work/out.json"; set_status error "no se pudo guardar en el log"; exit 1
  }
fi
# Un intento mas para lo que se quedo sin borrador (por ciclo: pedir otra vez empieza de cero).
jq -c --slurpfile input "$work/input.json" --rawfile events "$work/events.txt" '
  ($events | split("\n") | map(select(length > 0) | sub("^[^ ]+ "; "") | fromjson? | .task)) as $done
  | reduce $input[0].tareas[] as $t (.; if ($done | index($t.tarea)) then . else .[$t.clave] = ((.[$t.clave] // 0) + 1) end)
  | to_entries | .[-500:] | from_entries
' "$STATE/reply-attempts.json" > "$work/attempts.json" 2>/dev/null \
  && mv -f "$work/attempts.json" "$STATE/reply-attempts.json"
metric "$ok" "${drafted:-0} borradores de $n" "$work/out.json"
if [ "$ok" = true ]; then set_status ok "${drafted:-0} borradores de $n"
else set_status error "Claude no devolvio borradores: se reintenta en la siguiente pasada"; fi
[ "$ok" = true ]

"""#
}
