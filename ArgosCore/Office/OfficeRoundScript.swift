//
//  OfficeRoundScript.swift
//  ArgosCore
//
//  `argos-office-round`: una ronda de la Recepción de la oficina (Argos 3.0, fase 2).
//  Convierte los lotes que dejaron `argos-office-fetch` (WhatsApp, `wa-*`), `argos-office-gmail`
//  (Gmail, `gm-*`) y `argos-office-meet` (reuniones de Meet, `mt-*`; estos dos en la bandeja
//  propia de la oficina) en propuestas del log de
//  trabajo (`proposal.created`, con `argos-work`), que llegan a todos los dispositivos por el
//  central, y da por resueltas (`proposal.resolved`) las propuestas abiertas que el dueño dice
//  en el chat o en un correo que ya están hechas: solo con SUS mensajes (`from_me`) del mismo proyecto, con
//  confianza, y arrastrando sus seguimientos abiertos (el usuario puede devolverlas a la
//  Bandeja). Lo que se dice en una reunión no resuelve nada: son notas de Gemini, no palabras del
//  dueño. Los mensajes del dueño en un chat o un correo son contexto: nunca originan una
//  propuesta (muchos los escribe Argos en su nombre; ver «Los mensajes del dueño» en el prompt).
//  Corre con el usuario de la oficina (sin sudo, sin docker, solo lee la bandeja).
//
//  El modelo corre sin herramientas, sin MCP y con tope de gasto: lo peor que puede hacer un
//  mensaje malicioso es colar una propuesta falsa, que el usuario ve antes de que nada pase
//  (salvo en un chat en el que confió: `trust.source`, por el id del chat que va en el origen).
//  El proyecto y la cita de cada propuesta salen del lote, nunca del modelo, y todo lo que
//  devuelve se recorta y se limpia antes de escribirlo. Todo en hora de Colombia.
//  Depende de `jq` (además de `sh`, `awk` y `od`); funciona con el `date` de GNU y el de BSD.
//

import Foundation

enum OfficeRoundScript {

    /// Súbela con CADA cambio de `source`, `OfficeScripts.receptionPrompt` o el esquema.
    static let version = "argos-office-round 10"
    static let installedRelativePath = ".config/argos/office/bin/argos-office-round"

    static let source: String = #"""
#!/bin/sh
# argos-office-round 10
# Argos 3.0: una ronda de la Recepcion de la oficina (cron, cada 20 minutos).
# Convierte los lotes aun sin procesar (WhatsApp en la bandeja compartida; Gmail y reuniones de
# Meet en la propia de la oficina) en propuestas del log de trabajo
# (proposal.created, con argos-work) y da por resueltas las abiertas que el dueno dice en el
# chat que ya estan hechas (proposal.resolved: solo sus mensajes, del mismo proyecto, con
# confianza, con sus seguimientos). Una ejecucion de Claude Code sin herramientas, sin
# MCP y con tope de gasto. No envia nada. El proyecto y la cita de cada propuesta salen del
# lote, nunca del modelo. La clave de la API sale de la boveda de Argos (argos-secret exec):
# con la boveda bloqueada la ronda espera y no se pierde nada.
set -u
umask 077
export TZ=America/Bogota
OFFICE=${ARGOS_OFFICE_HOME:-$HOME/.config/argos/office}
[ -f "$OFFICE/office.env" ] && . "$OFFICE/office.env"
INBOX=${ARGOS_OFFICE_INBOX:-/srv/argos-office/inbox}
MAILBOX=$OFFICE/inbox
CLAUDE=${ARGOS_OFFICE_CLAUDE:-$HOME/.local/bin/claude}
SECRET=${ARGOS_OFFICE_SECRET:-$HOME/.config/argos/bin/argos-secret}
WORK=$HOME/.config/argos/bin/argos-work
EVENTS=$HOME/.config/argos/work/events
MODEL=${OFFICE_MODEL_RECEPTION:-claude-sonnet-5-5}
BUDGET=${OFFICE_ROUND_BUDGET_USD:-1.00}
MAX_MESSAGES=${OFFICE_MAX_MESSAGES:-150}
OWNER=${OFFICE_OWNER:-}
RESOLVE_MIN=${OFFICE_RESOLVE_MIN_CONFIDENCE:-0.8}
case $RESOLVE_MIN in ''|*[!0-9.]*) RESOLVE_MIN=0.8 ;; esac
MAX_FAILURES=3
STATE=$OFFICE/state
METRICS=$OFFICE/metrics/rounds.ndjson
mkdir -p "$STATE" "$OFFICE/metrics" "$OFFICE/log/rounds" || exit 1
\#(OfficeStatusShell.functions)
# Cerrojo con mkdir (portable); uno de mas de una hora es de una ronda que murio.
find "$STATE" -maxdepth 1 -name round.lock -type d -mmin +60 -exec rmdir {} \; 2>/dev/null
mkdir "$STATE/round.lock" 2>/dev/null || exit 0
work=
cleanup() { [ -n "$work" ] && rm -rf "$work"; rmdir "$STATE/round.lock" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
work=$(mktemp -d "$STATE/round.XXXXXX") || exit 1

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# Fecha UTC de unos segundos con el formato dado (date de GNU o de BSD).
utc_of() { date -u -d "@$1" "+$2" 2>/dev/null || date -u -r "$1" "+$2"; }
set_status() {
  jq -n --arg at "$(now_utc)" --arg state "$1" --arg message "$2" \
    '{at: $at, state: $state, message: $message}' > "$STATE/round-status.tmp" \
    && mv -f "$STATE/round-status.tmp" "$STATE/round-status.json" && publish_status round
}
mark_processed() { cat "$work/batches" >> "$STATE/processed-batches"; }
# N ULID con la misma hora (milisegundos) y 80 bits aleatorios cada uno.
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
# Hora de los eventos (UTC con milisegundos), su mes y $1 ULID de esa hora en $work/ids.
stamp() {
  ms=$(date +%s%3N 2>/dev/null)
  case $ms in ''|*[!0-9]*) ms=$(perl -MTime::HiRes=time -e 'printf("%.0f", time() * 1000)' 2>/dev/null) ;; esac
  case $ms in ''|*[!0-9]*) ms=$(( $(date +%s) * 1000 )) ;; esac
  sec=$((ms / 1000))
  ts=$(printf '%s.%03dZ' "$(utc_of "$sec" '%Y-%m-%dT%H:%M:%S')" $((ms % 1000)))
  month=$(utc_of "$sec" '%Y-%m')
  ulids "$1" "$ms" > "$work/ids"
}

if paused; then set_status paused "en pausa: no se propone nada hasta que la reanudes"; exit 0; fi
touch "$STATE/processed-batches" "$STATE/seen-ids"
# Donde vive cada lote: los de Gmail y reuniones en la bandeja de la oficina, los de WhatsApp en la compartida.
batch_path() { case $1 in gm-*|mt-*) echo "$MAILBOX/$1" ;; *) echo "$INBOX/$1" ;; esac; }
pending=$( { ls -1 "$INBOX" 2>/dev/null | grep -E '^wa-[0-9]{8}T[0-9]{6}Z\.json$'
             ls -1 "$MAILBOX" 2>/dev/null | grep -E '^(gm|mt)-[0-9]{8}T[0-9]{6}Z\.json$'; } | sort \
  | grep -vxF -f "$STATE/processed-batches" || true)
[ -n "$pending" ] || { set_status idle "sin lotes nuevos"; exit 0; }
printf '%s\n' $pending > "$work/batches"
round=r-$(date -u +%Y%m%dT%H%M%SZ)

# Mensajes nuevos de todos los lotes pendientes, sin los que ya vio una ronda anterior.
for b in $pending; do
  jq -c '(if .source == "gmail" or .source == "meet" then .source else "whatsapp" end) as $s | .messages[]? | objects | .source = $s' \
    "$(batch_path "$b")" 2>/dev/null
done > "$work/all.ndjson"
for b in $pending; do jq -c '.projects // {} | objects' "$(batch_path "$b")" 2>/dev/null; done \
  | jq -s -c 'add // {}' > "$work/projects.json"
# `projects`: los proyectos posibles de cada mensaje, el principal (`project`) primero. Un mensaje
# repetido (un correo de dos proyectos, de dos lotes) va una vez con todos.
jq -s -c --rawfile seen "$STATE/seen-ids" '
  def uniq: reduce .[] as $x ([]; if index($x) == null then . + [$x] else . end);
  ($seen | split("\n") | map(select(length > 0)) | INDEX(.)) as $s
  | map(select((.id | type) == "string" and (.project | type) == "string")
        | .projects = ([.project] + [(.projects | if type == "array" then .[] else empty end) | strings] | uniq))
  | group_by(.id) | map(.[0] + {projects: ([.[].projects[]] | uniq)})
  | map(select($s[.id] | not)) | sort_by(.ts)
' "$work/all.ndjson" > "$work/messages.json"
count=$(jq length "$work/messages.json")
if [ "$count" -eq 0 ]; then
  mark_processed
  set_status idle "sin mensajes nuevos"
  exit 0
fi
backlog=0
if [ "$count" -gt "$MAX_MESSAGES" ]; then
  backlog=$((count - MAX_MESSAGES))
  jq -c --argjson n "$MAX_MESSAGES" '.[:$n]' "$work/messages.json" > "$work/m.tmp" && mv -f "$work/m.tmp" "$work/messages.json"
  count=$MAX_MESSAGES
fi

# Lo abierto en los proyectos del lote (propuestas y tareas, con su id), para que un
# seguimiento se sume a lo que ya existe en vez de duplicarlo y para resolver lo que el dueno
# ya hizo. `familia` (todas las propuestas abiertas, con proyecto y de que son seguimiento) no
# va al modelo: sirve para validar y arrastrar seguimientos. Sale del log de este nodo.
{ [ -d "$EVENTS" ] && find "$EVENTS" -name '*.json' -type f -exec awk 1 {} + ; } 2>/dev/null \
  | jq -R -c 'fromjson? // empty | objects' \
  | jq -s -c --slurpfile m "$work/messages.json" '
    ($m[0] | map(.projects[]) | unique) as $projects
    | def pid: (.project | if type == "object" then .id else null end);
      map(select((.task | type) == "string" and (.kind | type) == "string")
          | .data = (if (.data | type) == "object" then .data else {} end))
    | sort_by(.ts, .id)
    | reduce .[] as $e ({p: {}, t: {}, c: {}};
        if $e.kind == "proposal.created" then
          if .p[$e.task] == null then
            .p[$e.task] = {id: $e.task, ts: $e.ts, title: $e.data.title, kind: ($e.data.kind // "task"),
                           project: ($e.data | pid), from: ($e.data.source.from? // null),
                           followup_of: ($e.data.followup_of | if type == "string" then . else null end)}
          else . end
        elif $e.kind == "proposal.accepted" or $e.kind == "proposal.rejected" then .c[$e.task] = "closed"
        elif $e.kind == "proposal.resolved" then (if .c[$e.task] == null then .c[$e.task] = "resolved" else . end)
        elif $e.kind == "proposal.reopened" then (if .c[$e.task] == "resolved" then .c |= del(.[$e.task]) else . end)
        elif $e.kind == "proposal.merged" and .p[$e.task] != null and ($e.data.into | type) == "string" then
          .p[$e.task].followup_of = $e.data.into
        elif $e.kind == "task.created" or $e.kind == "task.updated" then
          .t[$e.task] = ((.t[$e.task] // {id: $e.task, ts: $e.ts, state: "pending"})
                         + ($e.data | {title, state, project: pid} | with_entries(select(.value != null))))
        else . end)
    | .c as $closed
    | [.p[] | select(($closed[.id] | not) and (.title | type) == "string" and (.project as $x | $projects | index($x)))] as $openp
    | {propuestas: ($openp | sort_by(.ts) | reverse | .[:60]
                    | map({id, titulo: .title, tipo: .kind, de: .from, proyecto: .project}
                          + (if .followup_of != null then {seguimiento_de: .followup_of} else {} end))),
       tareas: ([.t[] | select((.title | type) == "string" and (.state == "pending" or .state == "running" or .state == "blocked" or .state == "review")
                                and (.project as $x | $projects | index($x)))]
                | sort_by(.ts) | reverse | .[:60] | map({id, titulo: .title, estado: .state, proyecto: .project})),
       familia: ($openp | map({id, project, followup_of}))}
  ' > "$work/open.json" 2>/dev/null || printf '{"propuestas":[],"tareas":[],"familia":[]}\n' > "$work/open.json"

{
  printf 'Ronda de recepcion (WhatsApp y correo). Ahora: %s (hora de Colombia).' "$(date '+%Y-%m-%d %H:%M')"
  [ -n "$OWNER" ] && printf ' El dueno de la oficina se llama %s.' "$OWNER"
  printf ' Devuelve las propuestas segun el esquema.\n\n'
  jq -n --slurpfile m "$work/messages.json" --slurpfile o "$work/open.json" --slurpfile p "$work/projects.json" \
    '{proyectos: ($p[0] | with_entries(.value |= {nombre: .name, descripcion: (.about // "")})),
      abiertas: ($o[0] | {propuestas, tareas}), mensajes: $m[0]}'
} > "$work/prompt.txt"

started=$(date +%s)
"$SECRET" exec --env ANTHROPIC_API_KEY=ANTHROPIC_API_KEY -- \
  "$CLAUDE" --bare -p --tools "" --strict-mcp-config --no-session-persistence \
    --model "$MODEL" --max-budget-usd "$BUDGET" \
    --system-prompt-file "$OFFICE/prompts/reception.md" \
    --json-schema "$(cat "$OFFICE/schemas/reception.json")" \
    --output-format json < "$work/prompt.txt" > "$work/out.json" 2> "$work/err.txt"
rc=$?
elapsed=$(( $(date +%s) - started ))
cp "$work/out.json" "$OFFICE/log/rounds/$round.json" 2>/dev/null

if grep -q ARGOS_VAULT_LOCKED "$work/err.txt"; then
  set_status locked "boveda bloqueada: desbloqueala desde Argos; $count mensajes esperan"
  exit 0
fi

so=$(jq -c 'if (.structured_output | type) == "object" then .structured_output
            else (.result // "" | fromjson? // empty) end' "$work/out.json" 2>/dev/null)
if [ "$rc" -ne 0 ] || [ -z "$so" ] || ! printf '%s' "$so" | jq -e '.proposals | type == "array"' >/dev/null 2>&1; then
  fails=$(( $(cat "$STATE/failures" 2>/dev/null || echo 0) + 1 ))
  printf '%s\n' "$fails" > "$STATE/failures"
  reason=$(head -c 400 "$work/err.txt" | tr '\n' ' ')
  jq -n -c --arg round "$round" --arg at "$(now_utc)" --arg day "$(date +%F)" \
    --argjson rc "$rc" --argjson messages "$count" --argjson fails "$fails" --arg reason "$reason" \
    --rawfile out "$work/out.json" \
    '{round: $round, at: $at, day: $day, ok: false, rc: $rc, messages: $messages, failures: $fails,
      reason: $reason, cost_usd: (($out | fromjson? | .total_cost_usd?) // 0), dropped: ($fails >= 3)}' \
    >> "$METRICS" 2>/dev/null || true
  if [ "$fails" -ge "$MAX_FAILURES" ]; then
    mark_processed
    rm -f "$STATE/failures"
    set_status error "ronda fallida $fails veces: lote descartado ($count mensajes). $reason"
  else
    set_status error "ronda fallida ($fails/$MAX_FAILURES): $reason"
  fi
  exit 1
fi
rm -f "$STATE/failures"
printf '%s' "$so" > "$work/so.json"

# Resueltas: propuestas abiertas que el dueno da por hechas. Solo valen ids de las que vio el
# modelo, con confianza y citando un mensaje SUYO (from_me, de un chat o un correo: las notas de
# una reunion no cuentan) del mismo proyecto; sus
# seguimientos abiertos (en cadena; un ciclo no se repite) se resuelven con ellas.
jq -c --slurpfile m "$work/messages.json" --slurpfile o "$work/open.json" --argjson min "$RESOLVE_MIN" '
  def line($n): tostring | gsub("[[:cntrl:]]"; " ") | .[:$n];
  def text($n): tostring | gsub("[\\x00-\\x08\\x0b-\\x1f\\x7f]"; " ") | .[:$n];
  ($m[0] | INDEX(.id)) as $msgs
  | ($o[0].familia // []) as $fam
  | ($fam | INDEX(.id)) as $open
  | (($o[0].propuestas // []) | map(.id) | INDEX(.)) as $shown
  | [(.resolved // [])[]? | objects
     | select((.id | type) == "string" and $shown[.id] != null and $open[.id] != null)
     | select((.confidence | type) == "number" and .confidence >= $min and .confidence <= 1)
     | . as $r | $open[$r.id] as $prop
     | [($r.message_ids // [])[]? | strings | $msgs[.] // empty
        | select(.from_me == true and (.projects | index($prop.project)) != null and .source != "meet")] as $refs
     | select(($refs | length) > 0)
     | {id: $r.id, reason: (($r.reason // "") | line(300)), quote: (($refs[0].text // "") | text(600)),
        ref: ($refs[0].id | line(256)), source: $refs[0].source}]
  | unique_by(.id)
  | reduce .[] as $r ([];
      . + [$r]
      + ({seen: {($r.id): true}, front: [$r.id], out: []}
         | until((.front | length) == 0;
             . as $st
             | [$fam[] | select(.followup_of as $f | $f != null and ($st.front | index($f)) != null and ($st.seen[.id] | not)) | .id]
             | unique as $new
             | {seen: ($st.seen + ($new | map({key: ., value: true}) | from_entries)), front: $new, out: ($st.out + $new)})
         | .out | map({id: ., reason: $r.reason, quote: $r.quote, ref: $r.ref, source: $r.source, via: $r.id})))
  | unique_by(.id)
' "$work/so.json" > "$work/resolved.json" 2> "$work/jq-err.txt" || {
  set_status error "no se pudieron validar las resueltas: $(head -c 300 "$work/jq-err.txt" | tr '\n' ' ')"
  exit 1
}

# Los mensajes del dueno (de un chat o un correo) son contexto, nunca el origen de una propuesta:
# muchos los escribe Argos en su nombre y la oficina se alimentaria de si misma. Sin al menos un
# mensaje citado de otra persona (o de una reunion) no hay propuesta, y de ese sale su chat y su
# cita; «yo» como quien la pide solo vale si ese mensaje es del dueno (una reunion).
# Una propuesta por elemento valido: chat y cita del primer mensaje citado. El proyecto es el que
# eligio el modelo si es uno de los posibles de sus mensajes; si no, el principal del primero. Con
# varios posibles y el modelo dudando (o eligiendo uno que no vale) queda «por confirmar»
# (`project_unsure`). Propuestas y resueltas van en un solo append: si fallara, la ronda se
# repite entera sin duplicar nada.
n=$(jq '.proposals | length' "$work/so.json")
nres=$(jq length "$work/resolved.json")
added=0
resolved=0
: > "$work/events.txt"
if [ $((n + nres)) -gt 0 ]; then
  stamp $((n * 2 + nres))
fi
if [ "$n" -gt 0 ]; then
  jq -r --slurpfile m "$work/messages.json" --slurpfile o "$work/open.json" --slurpfile p "$work/projects.json" \
    --rawfile ids "$work/ids" --arg ts "$ts" --arg month "$month" --arg owner "$OWNER" '
    def line($n): tostring | gsub("[[:cntrl:]]"; " ") | .[:$n];
    def text($n): tostring | gsub("[\\x00-\\x08\\x0b-\\x1f\\x7f]"; " ") | .[:$n];
    def blank: (type != "string") or (gsub("[[:space:]]"; "") | length == 0);
    def opt($k; $v): if ($v | blank) then {} else {($k): $v} end;
    ($m[0] | INDEX(.id)) as $msgs
    | (($o[0].propuestas // []) + ($o[0].tareas // []) | map(.id) | INDEX(.)) as $open
    | ($ids | split("\n") | map(select(length > 0))) as $u
    | (.proposals // []) | to_entries[]
    | .key as $i | .value as $q
    | (($q.message_ids // []) | if type == "array" then map(strings | $msgs[.] // empty) else [] end) as $refs
    | [$refs[] | select(.from_me != true or .source == "meet")] as $asks
    | select(($asks | length) > 0)
    | $asks[0] as $first
    | ([$refs[].projects[]] | reduce .[] as $x ([]; if index($x) == null then . + [$x] else . end)) as $cands
    | (($q.project | strings | ascii_upcase) // "") as $want
    | ($cands | index($want) != null) as $valid
    | (if $valid then $want else $first.project end) as $pid
    | (($cands | length) > 1 and (($valid | not) or $q.project_unsure == true)) as $unsure
    | ($p[0][$pid] // null) as $proj
    | select(($proj | type) == "object" and ($proj.name | blank | not))
    | (($q.title // "") | line(300)) as $title
    | select($title | blank | not)
    | ((($q.followup_of | strings) // "") as $f | if $q.kind == "followup" and $open[$f] != null then $f else null end) as $target
    | ([($q.requested_by | select(. != "yo" or $first.from_me == true)), $first.sender] | map(select(type == "string") | line(120) | select(blank | not)) | first
       | if . == "yo" and $owner != "" then $owner else . end) as $from
    | {v: 1, id: $u[2 * $i], ts: $ts, task: $u[2 * $i + 1], kind: "proposal.created",
       by: {kind: "office", id: ("recepcion-" + $first.source)},
       data: ({kind: (if $target != null then "followup" elif $q.kind == "question" then "question" else "task" end),
               title: $title,
               project: {id: $pid, name: ($proj.name | line(120)),
                         node: (if ($proj.node | blank) then "-" else ($proj.node | line(64)) end)},
               source: ({kind: $first.source, ref: ($first.id | line(256))}
                        + opt("from"; $from) + opt("chat"; ($first.chat // "" | line(120)))
                        + opt("chat_id"; ($first.chat_id // "" | line(256)))
                        + opt("account"; ($first.account // "" | line(254)))
                        + opt("quote"; ($first.text // "" | text(600)))),
               priority: (if ($q.urgency | IN("low", "normal", "high")) then $q.urgency else "normal" end)}
              + opt("detail"; ($q.detail // "" | text(4000)))
              + opt("reply"; ($q.suggested_reply // "" | text(2000)))
              + (if $target != null then {followup_of: $target} else {} end)
              + (if (($q.due | strings) // "" | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")) then {due: {day: $q.due, tz: "America/Bogota"}} else {} end)
              + (if ($q.confidence | type) == "number" and $q.confidence >= 0 and $q.confidence <= 1 then {confidence: $q.confidence} else {} end)
              + (if $unsure then {project_unsure: true} else {} end))}
    | "\($month)/\(.id) \(tojson)"
  ' "$work/so.json" > "$work/events.txt" 2> "$work/jq-err.txt" || {
    set_status error "no se pudieron preparar las propuestas: $(head -c 300 "$work/jq-err.txt" | tr '\n' ' ')"
    exit 1
  }
fi
if [ "$nres" -gt 0 ]; then
  jq -r --rawfile ids "$work/ids" --arg ts "$ts" --arg month "$month" --argjson base $((n * 2)) '
    ($ids | split("\n") | map(select(length > 0))) as $u
    | to_entries[] | .key as $i | .value as $r
    | {v: 1, id: $u[$base + $i], ts: $ts, task: $r.id, kind: "proposal.resolved", by: {kind: "office", id: ("recepcion-" + $r.source)},
       data: ({ref: $r.ref}
              + (if ($r.reason | length) > 0 then {reason: $r.reason} else {} end)
              + (if ($r.quote | length) > 0 then {quote: $r.quote} else {} end)
              + (if $r.via != null then {via: $r.via} else {} end))}
    | "\($month)/\(.id) \(tojson)"
  ' "$work/resolved.json" >> "$work/events.txt" 2> "$work/jq-err.txt" || {
    set_status error "no se pudieron preparar las resueltas: $(head -c 300 "$work/jq-err.txt" | tr '\n' ' ')"
    exit 1
  }
fi
if [ -s "$work/events.txt" ]; then
  sh "$WORK" append < "$work/events.txt" > /dev/null || {
    set_status error "no se pudieron guardar las propuestas en el log"
    exit 1
  }
  added=$(grep -c '"kind":"proposal.created"' "$work/events.txt")
  resolved=$(grep -c '"kind":"proposal.resolved"' "$work/events.txt")
  [ -f "$HOME/.config/argos/work/hub/conf" ] && ( sh "$WORK" sync > /dev/null 2>&1 & )
fi

# Con atasco los lotes siguen pendientes: sus mensajes vistos se saltan en la siguiente ronda.
[ "$backlog" -eq 0 ] && mark_processed
jq -r '.[].id // empty' "$work/messages.json" >> "$STATE/seen-ids"
tail -n 20000 "$STATE/seen-ids" > "$STATE/seen-ids.tmp" && mv -f "$STATE/seen-ids.tmp" "$STATE/seen-ids"

jq -c --arg round "$round" --arg at "$(now_utc)" --arg day "$(date +%F)" \
  --arg model "$MODEL" --argjson messages "$count" --argjson elapsed "$elapsed" \
  --argjson batches "$(wc -l < "$work/batches")" --argjson proposals "${added:-0}" --argjson resolved "${resolved:-0}" \
  --slurpfile so "$work/so.json" '
  {round: $round, at: $at, day: $day, ok: true, model: $model, batches: $batches,
   messages: $messages, proposals: $proposals, resolved: $resolved, cost_usd: (.total_cost_usd // 0),
   seconds: $elapsed, turns: .num_turns, usage: .usage, note: $so[0].note}
' "$work/out.json" >> "$METRICS" 2>/dev/null
extra=
[ "$backlog" -gt 0 ] && extra="; quedan $backlog para la siguiente ronda"
set_status ok "$count mensajes, ${added:-0} propuestas, ${resolved:-0} resueltas$extra"
find "$OFFICE/log/rounds" -name 'r-*.json' -mtime +14 -exec rm -f {} + 2>/dev/null
exit 0

"""#
}
