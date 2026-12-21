//
//  OfficeMeetScript.swift
//  ArgosCore
//
//  `argos-office-meet`: la lectura de las reuniones de Google Meet de la oficina (Argos 3.0, fase
//  7a), con el usuario de la oficina y su sesión de claude.ai (los conectores de Google Calendar y
//  Google Drive). No entra a ninguna reunión: lee las «Notas de Gemini» que Meet adjunta al evento
//  cuando termina. Son dos ejecuciones de Claude Code con lista permitida y
//  `--permission-mode dontAsk` (lo demás se deniega), con el resto de conectores fuera y, de las
//  herramientas propias, solo `Read` y solo de los resultados que esa misma ejecución guardó en un
//  archivo (`~/.claude/projects/*/<id de sesión>/tool-results/`, con `--session-id` nuevo cada
//  vez): una respuesta de un MCP de más de 50 000 caracteres
//  (unas notas con su transcripción, una lista larga de eventos) no llega entera al modelo y sin
//  `Read` no podría leer el resto:
//   1. `list`: solo `list_events` de cada calendario; copia las reuniones terminadas con notas.
//   2. `read`: solo `read_file_content` del Drive de la misma cuenta; copia resumen, detalles y
//      próximos pasos de las reuniones que son de un proyecto.
//  A qué proyecto va cada reunión lo decide este script, no el modelo, con las reglas de
//  `mail-sources.json` (las deja el lector de WhatsApp): el título contiene una de sus palabras
//  (gana), un asistente es una de sus direcciones, o uno es de uno de sus dominios. Lo que no es
//  de ningún proyecto no se lee. Lo leído se valida aquí y queda en un lote `mt-<UTC>.json` de la
//  bandeja de la oficina con el formato de los de WhatsApp: un mensaje con el resumen de la
//  reunión y uno por cada próximo paso, para que la Recepción cite el paso exacto.
//
//  Fase 7b: en los proyectos con el bot activado (`meet.bot`), la lista trae también las reuniones
//  que van a empezar y quedan en `state/meet-upcoming.json` para `argos-office-meetbot`, que manda
//  el bot y deja la transcripción en `state/meetbot/done/`. De esas reuniones no se leen las notas:
//  un tercer paso, sin herramientas ni conectores (`--tools "" --strict-mcp-config`), saca de la
//  transcripción el resumen y los próximos pasos, y van al mismo lote. Si el bot no entra o falla,
//  se leen las notas como siempre.
//
//  Límite conocido: el título, los asistentes y «es mío» de un paso (`owner_email`) salen de lo
//  que copia el modelo, y un documento malicioso podría hacerle inventar algo. Lo peor es una
//  propuesta falsa o en otro proyecto, que el usuario ve en la Bandeja y puede descartar.
//

import Foundation

enum OfficeMeetScript {

    /// Súbela con CADA cambio de `source` o de las instrucciones de `OfficeMeet`.
    static let version = "argos-office-meet 4"
    static let installedRelativePath = ".config/argos/office/bin/argos-office-meet"

    static let source: String = #"""
#!/bin/sh
# argos-office-meet 4
# Argos 3.0 (fases 7a y 7b): lectura de las reuniones de Google Meet de la oficina (cron a los 3, 23 y
# 43 minutos, antes de cada ronda de la Recepcion).
#   argos-office-meet            una pasada (si toca: OFFICE_MEET_EVERY_MINUTES)
#   argos-office-meet accounts   vuelve a averiguar la direccion de cada calendario y Drive
#   argos-office-meet dry-run    lista ya y dice cuantas reuniones leeria (no lee notas ni escribe)
# Claude Code con la sesion de claude.ai de la oficina, en dos pasos: listar las reuniones
# terminadas de los calendarios (solo list_events) y leer las notas de Gemini de las que son de un
# proyecto (solo read_file_content del Drive de la misma cuenta), con lista permitida y
# --permission-mode dontAsk; de las herramientas propias, solo Read de los resultados largos que
# esa misma sesion guarda en un archivo (tool-results). El proyecto lo decide este script con las reglas de mail-sources.json
# (palabras del titulo, asistentes o sus dominios); lo que devuelve el modelo se valida aqui y queda
# en un lote mt-<UTC>.json para la ronda de la Recepcion. Con el bot (OFFICE_MEETBOT_HOST y proyectos
# con meet.bot) lista tambien las que van a empezar (state/meet-upcoming.json, para
# argos-office-meetbot) y saca los proximos pasos de las transcripciones del bot (sin herramientas).
set -u
umask 077
export TZ=America/Bogota
OFFICE=${ARGOS_OFFICE_HOME:-$HOME/.config/argos/office}
[ -f "$OFFICE/office.env" ] && . "$OFFICE/office.env"
INBOX=${ARGOS_OFFICE_INBOX:-/srv/argos-office/inbox}
SOURCES=${ARGOS_OFFICE_MAIL_SOURCES:-$(dirname "$INBOX")/mail-sources.json}
MAILBOX=$OFFICE/inbox
CLAUDE=${ARGOS_OFFICE_CLAUDE:-$HOME/.local/bin/claude}
MODEL=${OFFICE_MODEL_MEET:-claude-sonnet-5-5}
BUDGET=${OFFICE_MEET_BUDGET_USD:-3.00}
EVERY=${OFFICE_MEET_EVERY_MINUTES:-20}
LOOKBACK_HOURS=${OFFICE_MEET_LOOKBACK_HOURS:-12}
SETTLE_MINUTES=${OFFICE_MEET_SETTLE_MINUTES:-10}
MAX_MEETINGS=${OFFICE_MEET_MAX_MEETINGS:-5}
READ_TRIES=3
UPCOMING_MINUTES=${OFFICE_MEET_UPCOMING_MINUTES:-35}
MAX_TRANSCRIPTS=2
BOT_HOST=${OFFICE_MEETBOT_HOST:-}
OWNER=${OFFICE_OWNER:-}
STATE=$OFFICE/state
BOT=$STATE/meetbot
METRICS=$OFFICE/metrics/meet.ndjson
CAL_OTHERS="create_event delete_event get_event list_calendars respond_to_event search_events suggest_time update_event"
DRIVE_OTHERS="add_comment_reply copy_file create_file download_file_content get_file_metadata get_file_permissions
get_shared_drive_metadata list_file_revisions list_recent_files list_shared_drives request_access
resolve_comment_thread search_files share_file trash_file update_file upload_file_revision"
CAL_RE='^claude\.ai Google Calendar( [0-9a-f]+)?$'
DRIVE_RE='^claude\.ai Google Drive( [0-9a-f]+)?$'
EMAIL_RE='^[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}$'
# Cada ejecucion de Claude lleva un id de sesion nuevo y Read solo puede abrir las respuestas largas
# de los conectores que esa misma sesion guardo aparte (nunca las de otra pasada de la oficina).
new_session() {
  od -An -N16 -tx1 /dev/urandom | tr -d ' \n' |
    awk '{ print substr($0,1,8) "-" substr($0,9,4) "-4" substr($0,14,3) "-a" substr($0,18,3) "-" substr($0,21,12) }'
}
results_of() { printf 'Read(~/.claude/projects/*/%s/tool-results/**)' "$1"; }
for v in "$EVERY" "$LOOKBACK_HOURS" "$SETTLE_MINUTES" "$MAX_MEETINGS" "$UPCOMING_MINUTES"; do
  case $v in ''|*[!0-9]*) echo 'argos-office-meet: ajuste no numerico' >&2; exit 64 ;; esac
done
mkdir -p "$STATE" "$MAILBOX" "$OFFICE/metrics" "$OFFICE/log/meet" || exit 1
\#(OfficeStatusShell.functions)
find "$STATE" -maxdepth 1 -name 'meet.lock' -type d -mmin +60 -exec rmdir {} \; 2>/dev/null
mkdir "$STATE/meet.lock" 2>/dev/null || exit 0
work=
cleanup() { [ -n "$work" ] && rm -rf "$work"; rmdir "$STATE/meet.lock" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
work=$(mktemp -d "$STATE/meet.XXXXXX") || exit 1
# Claude corre desde una carpeta vacia: Claude Code deja leer sin permiso lo que cuelga de su
# directorio de trabajo, y desde $HOME Read abriria cualquier archivo de la oficina.
mkdir "$work/cwd" || exit 1

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
limited() { if command -v timeout > /dev/null 2>&1; then timeout "$@"; else shift; "$@"; fi; }
set_status() {
  jq -n --arg at "$(now_utc)" --arg state "$1" --arg message "$2" \
    '{at: $at, state: $state, message: $message}' > "$STATE/meet-status.tmp" \
    && mv -f "$STATE/meet-status.tmp" "$STATE/meet-status.json" && publish_status meet
}
metric() {
  jq -n -c --arg at "$(now_utc)" --arg kind "$1" --argjson ok "$2" --argjson meetings "$3" --rawfile out "$4" \
    '{at: $at, kind: $kind, ok: $ok, meetings: $meetings, cost_usd: (($out | fromjson? | .total_cost_usd?) // 0)}' \
    >> "$METRICS" 2>/dev/null || true
}
# Por que fallo Claude: sesion caducada, limite de uso u otra cosa.
failed() {
  if grep -qiE 'login|authenticat|oauth|401|credential' "$1" 2>/dev/null; then
    set_status login "la sesion de claude.ai de la oficina no vale: haz /login con el usuario de la oficina"
  elif grep -qiE 'usage limit|rate limit|429' "$1" 2>/dev/null; then
    set_status limit "limite de uso de la suscripcion: se reintenta en la siguiente pasada"
  else
    set_status error "$2: $(head -c 300 "$1" | tr '\n' ' ')"
  fi
}
# Hora local (Colombia) de un instante, sin zona: como la pide list_events.
local_time() { date -d "@$1" '+%Y-%m-%dT%H:%M:%S' 2>/dev/null || date -r "$1" '+%Y-%m-%dT%H:%M:%S'; }
structured() {
  jq -c 'if (.structured_output | type) == "object" then .structured_output
         else (.result // "" | fromjson? // empty) end' "$1" 2>/dev/null
}

# Servidores MCP que ve la sesion: los conectores de claude.ai y los de plugins.
# Prefijo de herramientas de un servidor (claude.ai Google Drive a1b2c3d4 -> mcp__claude_ai_Google_Drive_a1b2c3d4).
to_prefix() { awk 'NF { s = $0; gsub(/[^A-Za-z0-9_-]/, "_", s); print "mcp__" s }'; }
discover() {
  { jq -r '.claudeAiMcpEverConnected[]? | strings' "$HOME/.claude.json" 2>/dev/null
    limited 120 "$CLAUDE" mcp list 2>/dev/null | awk '/ - / { i = index($0, ": "); if (i > 1) print substr($0, 1, i - 1) }'
  } | sort -u > "$work/servers"
  grep -E "$CAL_RE" "$work/servers" | to_prefix > "$work/calendars" || true
  grep -E "$DRIVE_RE" "$work/servers" | to_prefix > "$work/drives" || true
  cat "$work/calendars" "$work/drives" > "$work/known"
  # Fuera los demas servidores y, de estos, todo lo que no es listar eventos o leer un archivo.
  grep -vE "$CAL_RE" "$work/servers" | grep -vE "$DRIVE_RE" | to_prefix > "$work/deny" || true
  for p in $(cat "$work/calendars"); do for w in $CAL_OTHERS; do echo "${p}__$w"; done; done >> "$work/deny"
  for p in $(cat "$work/drives"); do for w in $DRIVE_OTHERS; do echo "${p}__$w"; done; done >> "$work/deny"
}

# Direccion de cada calendario y Drive: OFFICE_MEET_ACCOUNTS ("prefijo=direccion ...") o, si no, se
# le pregunta a Claude (la ve en las instrucciones de cada conector) y queda en cache una semana.
accounts() {
  if [ -n "${OFFICE_MEET_ACCOUNTS:-}" ]; then
    printf '%s\n' $OFFICE_MEET_ACCOUNTS | jq -R -n --rawfile k "$work/known" --arg re "$EMAIL_RE" '
      ($k | split("\n") | map(select(length > 0))) as $known
      | [inputs | capture("^(?<p>[^=]+)=(?<a>.+)$")? | select(.p as $p | $known | index($p)) | select(.a | test($re))
         | {key: .p, value: (.a | ascii_downcase)}] | from_entries' > "$STATE/meet-accounts.json"
    return
  fi
  if [ "${1:-}" != "--refresh" ] && [ -s "$STATE/meet-accounts.json" ] \
     && [ -z "$(find "$STATE/meet-accounts.json" -mtime +7 2>/dev/null)" ] \
     && jq -e --rawfile k "$work/known" '. as $a | $k | split("\n") | map(select(length > 0)) | all($a[.] != null)' \
          "$STATE/meet-accounts.json" > /dev/null 2>&1; then
    return
  fi
  ENABLE_TOOL_SEARCH=false limited 300 "$CLAUDE" -p --model "$MODEL" --tools "" \
    --no-session-persistence --permission-mode dontAsk --max-budget-usd "$BUDGET" \
    --system-prompt-file "$OFFICE/prompts/meet-accounts.md" \
    --json-schema "$(cat "$OFFICE/schemas/meet-accounts.json")" --output-format json \
    --disallowedTools $(cat "$work/deny") \
    > "$work/accounts.json" 2> "$work/accounts.err" <<EOF
Servidores de Calendar: $(tr '\n' ' ' < "$work/calendars")
Servidores de Drive: $(tr '\n' ' ' < "$work/drives")
EOF
  rc=$?
  metric accounts "$([ "$rc" -eq 0 ] && echo true || echo false)" 0 "$work/accounts.json"
  [ "$rc" -eq 0 ] || { failed "$work/accounts.err" "no se pudieron leer las cuentas de Calendar y Drive"; return 1; }
  jq --rawfile k "$work/known" --arg re "$EMAIL_RE" '
    ($k | split("\n") | map(select(length > 0))) as $known
    | (if (.structured_output | type) == "object" then .structured_output else (.result // "" | fromjson? // {}) end)
    | [(.accounts // [])[]? | objects | select((.prefix | type) == "string" and (.address | type) == "string")
       | select(.prefix as $p | $known | index($p)) | select(.address | test($re))
       | {key: .prefix, value: (.address | ascii_downcase)}]
    | from_entries' "$work/accounts.json" > "$work/acc.tmp" 2>/dev/null && mv -f "$work/acc.tmp" "$STATE/meet-accounts.json"
}

DRY=
[ "${1:-}" = dry-run ] && DRY=1
# En pausa no se lee nada (las notas siguen en Drive: se leen al reanudar, dentro de la ventana).
if paused && [ -z "${1:-}" ]; then
  set_status paused "en pausa"
  exit 0
fi
discover
if [ "${1:-}" = accounts ]; then
  [ -s "$work/calendars" ] || { echo 'argos-office-meet: la sesion no tiene conectores de Google Calendar' >&2; exit 1; }
  accounts --refresh || exit 1
  cat "$STATE/meet-accounts.json"
  exit 0
fi

# Proyectos con reuniones (validado otra vez: las palabras van a una comparacion y a un prompt).
jq -c '
  def addr: strings | ascii_downcase | select(test("^([a-z0-9._%+-]+)?@[a-z0-9-]+(\\.[a-z0-9-]+)*\\.[a-z]{2,}$"));
  def word: strings | select(length > 0 and length <= 100 and (test("[\\x00-\\x1f\\x7f\"\\\\]") | not));
  (.projects // {}) | to_entries
  | map(select(.key | test("^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$")) | select(.value | type == "object")
        | {id: (.key | ascii_upcase), name: (.value.name // "" | tostring | .[:120]), node: (.value.node // "" | tostring | .[:64]),
           about: (.value.about // "" | tostring | .[:2000]),
           attendees: ([.value.meet.attendees[]? | addr] | unique | .[:50]),
           titles: ([.value.meet.titles[]? | word | ascii_downcase] | unique | .[:20]),
           bot: (.value.meet.bot == true)}
        | select(.name != "" and ((.attendees | length) + (.titles | length)) > 0))
  | sort_by(.name, .id)
' "$SOURCES" > "$work/projects.json" 2>/dev/null || echo '[]' > "$work/projects.json"
if [ "$(jq length "$work/projects.json")" -eq 0 ]; then
  set_status idle "ningun proyecto tiene reuniones en sus fuentes"
  exit 0
fi
if [ ! -s "$work/calendars" ]; then
  set_status error "la sesion de la oficina no tiene conectores de Google Calendar (conectalos en claude.ai)"
  exit 1
fi
started=$(date +%s)
last=$(cat "$STATE/meet-last" 2>/dev/null || echo 0)
case $last in ''|*[!0-9]*) last=0 ;; esac
[ -n "$DRY" ] || [ $((started - last)) -ge $((EVERY * 60 - 60)) ] || exit 0

# Un lote para la Recepcion con estos mensajes (nombre nuevo aunque haya otro del mismo segundo).
batch=
write_batch() {
  batch=mt-$(date -u +%Y%m%dT%H%M%SZ).json
  while [ -e "$MAILBOX/$batch" ]; do sleep 1; batch=mt-$(date -u +%Y%m%dT%H%M%SZ).json; done
  jq -c --slurpfile p "$work/projects.json" '
    (map(.project) | unique) as $used
    | {source: "meet", fetched_at: (now | todate),
       projects: ($p[0] | map(select(.id as $i | $used | index($i))) | map({key: .id, value: {name, node, about}}) | from_entries),
       messages: .}
  ' "$1" > "$MAILBOX/.$batch" && mv -f "$MAILBOX/.$batch" "$MAILBOX/$batch" && chmod 600 "$MAILBOX/$batch"
}
# Un mensaje con el resumen y los detalles de cada reunion ($1: lo leido; $2: las reuniones) y uno
# por cada proximo paso. Un paso es del dueno (from_me) si su responsable es una de las cuentas de
# la oficina.
to_messages() {
  acc=$STATE/meet-accounts.json
  [ -s "$acc" ] || { echo '{}' > "$work/no-accounts.json"; acc=$work/no-accounts.json; }
  jq -c --slurpfile m "$2" --slurpfile acc "$acc" --arg re "$EMAIL_RE" '
    def line($n): tostring | gsub("[[:cntrl:]]"; " ") | .[:$n];
    def text($n): tostring | gsub("[\\x00-\\x08\\x0b-\\x1f\\x7f]"; " ") | .[:$n];
    def blank: gsub("[[:space:]]"; "") | length == 0;
    def addr: strings | ascii_downcase | sub("^mailto:"; "") | select(test($re));
    ($m[0] | INDEX(.key)) as $meetings
    | ([$acc[0][]?] | unique) as $mine
    | [(.meetings // [])[]? | objects
       | select((.id | type) == "string" and $meetings[.id] != null and .read == true)
       | $meetings[.id] as $mt
       | {time: ($mt.end | todate), ts: $mt.end, chat_id: ("mt:" + ($mt.meet // $mt.key)), chat: $mt.title,
          project: $mt.project, account: $mt.account} as $base
       | ((.summary // "") | text(3000)) as $summary
       | ((.details // "") | text(5000)) as $details
       | {key: $mt.key,
          messages: ((if ($summary | blank) and ($details | blank) then []
                      else [$base + {id: ($mt.key + ":notas"), from_me: false,
                                     sender: (if $mt.organizer == "" then "reunion" else $mt.organizer end),
                                     text: ([if ($summary | blank) then empty else "Resumen:\n" + $summary end,
                                             if ($details | blank) then empty else "Detalles:\n" + $details end]
                                            | join("\n\n") | .[:4000])}] end)
                     + ([(.steps // [])[]? | objects | select((.text | type) == "string") | select(.text | blank | not)] | .[:30]
                        | to_entries
                        | map(.key as $i | .value as $st
                              | (($st.owner_email | addr) // "") as $email
                              | (($st.owner // "") | line(120)) as $owner
                              | $base + {id: ($mt.key + ":paso-" + ($i + 1 | tostring)),
                                         from_me: ($email != "" and ($mine | index($email)) != null),
                                         sender: (if ($owner | blank | not) then $owner elif $email != "" then $email else "sin responsable" end),
                                         text: ($st.text | text(1000))})))}]
    | unique_by(.key)
  ' "$1" > "$3" 2> "$work/jq-err.txt"
}
# Suma un intento a cada clave de $1 (prefijo $2 en meet-tries.json); deja en $3 las que ya agotaron.
count_tries() {
  [ -s "$STATE/meet-tries.json" ] || echo '{}' > "$STATE/meet-tries.json"
  jq -c --slurpfile u "$1" --arg pre "$2" --argjson max "$READ_TRIES" '
    reduce $u[0][] as $k (.; .[$pre + $k] = ((.[$pre + $k] // 0) + 1))
    | . as $t | {tries: ($t | to_entries | .[-200:] | from_entries), dead: [$u[0][] | select($t[$pre + .] >= $max)]}
  ' "$STATE/meet-tries.json" > "$work/tries.json" && jq '.tries' "$work/tries.json" > "$STATE/meet-tries.json"
  jq -c '.dead' "$work/tries.json" > "$3"
}

# --- Paso 0 (fase 7b): lo que se hablo en las reuniones a las que entro el bot ---
# argos-office-meetbot deja cada transcripcion en $BOT/done/<evento>.json; aqui Claude, sin
# herramientas ni conectores, saca el resumen y los proximos pasos, y van al lote como las notas.
tsum=
transcripts() {
  ls -1 "$BOT/done" 2>/dev/null | grep -E '^[A-Za-z0-9_]{5,200}\.json$' | head -n 50 > "$work/t-files"
  [ -s "$work/t-files" ] || return 0
  touch "$STATE/meet-seen"
  while read -r f; do
    if jq -e 'type == "object"' "$BOT/done/$f" > /dev/null 2>&1; then cat "$BOT/done/$f"; echo; else rm -f "$BOT/done/$f"; fi
  done < "$work/t-files" \
    | jq -c -s --slurpfile p "$work/projects.json" --rawfile seen "$STATE/meet-seen" --arg re "$EMAIL_RE" '
    def line($n): tostring | gsub("[[:cntrl:]]"; " ") | .[:$n];
    def hhmm: strings | sub("\\.[0-9]+"; "") | (fromdateiso8601? // empty) | strflocaltime("%H:%M");
    ($p[0] | INDEX(.id)) as $projects
    | ($seen | split("\n") | map(select(length > 0)) | INDEX(.)) as $s
    | [.[] | objects | .meta as $m | select(($m | type) == "object")
       | select(($m.key | type) == "string" and ($m.key | test("^mt:[A-Za-z0-9_]{5,200}$")) and ($s[$m.key] | not))
       | select(($m.project | type) == "string" and $projects[$m.project] != null)
       | select(($m.end | type) == "number" and ($m.start | type) == "number")
       | {key: $m.key, meet: (($m.meet | strings | select(test("^[a-z]{3}-[a-z]{4}-[a-z]{3}$"))) // null),
          title: ($m.title // "" | line(200)), start: $m.start, end: $m.end, project: $m.project,
          account: ($m.account // "" | line(200)), organizer: ($m.organizer // "" | line(200)),
          attendees: ([$m.attendees[]? | strings | ascii_downcase | select(test($re))] | .[:100]),
          lines: [.segments[]? | objects | select((.text | type) == "string")
                  | "[" + ((.at | hhmm) // "--:--") + "] "
                    + (.speaker // "" | line(80) | if . == "" then "?" else . end) + ": " + (.text | line(4000))]}]
    | unique_by(.key)
  ' > "$work/t-meetings.json" 2> "$work/jq-err.txt" || { tsum="; no se pudieron validar las transcripciones del bot"; return 0; }
  # Las que no valen (o ya se leyeron) se quitan: si no, se volverian a mirar en cada pasada.
  while read -r f; do
    jq -e --arg k "mt:${f%.json}" 'any(.[]; .key == $k)' "$work/t-meetings.json" > /dev/null || rm -f "$BOT/done/$f"
  done < "$work/t-files"
  jq -c --argjson n "$MAX_TRANSCRIPTS" 'sort_by(.end, .key) | .[:$n]' "$work/t-meetings.json" > "$work/t-batch.json"
  [ "$(jq length "$work/t-batch.json")" -gt 0 ] || return 0
  {
    printf 'Transcripciones de reuniones. Ahora: %s (hora de Colombia).\n\n' "$(date '+%Y-%m-%d %H:%M')"
    jq '{reuniones: map({id: .key, titulo: .title, inicio: (.start | strflocaltime("%Y-%m-%d %H:%M")), asistentes: .attendees,
         transcripcion: (.lines | join("\n") | .[:150000])})}' "$work/t-batch.json"
  } > "$work/t-prompt.txt"
  (cd "$work/cwd" && ENABLE_TOOL_SEARCH=false limited 900 "$CLAUDE" -p --model "$MODEL" --tools "" --strict-mcp-config \
    --no-session-persistence --permission-mode dontAsk --max-budget-usd "$BUDGET" \
    --system-prompt-file "$OFFICE/prompts/meet-transcript.md" \
    --json-schema "$(cat "$OFFICE/schemas/meet-read.json")" --output-format json \
    < "$work/t-prompt.txt" > "$work/t-out.json" 2> "$work/t-err.txt")
  rc=$?
  cp "$work/t-out.json" "$OFFICE/log/meet/t-$(date -u +%Y%m%dT%H%M%SZ).json" 2>/dev/null
  so=$(structured "$work/t-out.json")
  if [ "$rc" -ne 0 ] || [ -z "$so" ] || ! printf '%s' "$so" | jq -e '.meetings | type == "array"' > /dev/null 2>&1; then
    metric transcript false 0 "$work/t-out.json"
    echo '{"meetings": []}' > "$work/t-read.json"
    tsum="; las transcripciones del bot fallaron (codigo $rc)"
  else
    printf '%s' "$so" > "$work/t-read.json"
    metric transcript true "$(jq length "$work/t-batch.json")" "$work/t-out.json"
  fi
  to_messages "$work/t-read.json" "$work/t-batch.json" "$work/t-got.json" || {
    tsum="; no se pudieron validar las transcripciones leidas"
    return 0
  }
  jq -c '[.[].messages[]] | sort_by(.ts, .id)' "$work/t-got.json" > "$work/t-messages.json"
  tcount=$(jq length "$work/t-messages.json")
  if [ "$tcount" -gt 0 ]; then
    write_batch "$work/t-messages.json" || { set_status error "no se pudo escribir el lote"; exit 1; }
  fi
  for k in $(jq -r '.[].key' "$work/t-got.json"); do
    echo "$k" >> "$STATE/meet-seen"
    rm -f "$BOT/done/${k#mt:}.json"
  done
  # Las que no se pudieron leer se reintentan; a la tercera vuelven a las notas de Gemini.
  jq -c --slurpfile got "$work/t-got.json" '[.[].key] - [$got[0][].key]' "$work/t-batch.json" > "$work/t-unread.json"
  count_tries "$work/t-unread.json" bot: "$work/t-dead.json"
  for k in $(jq -r '.[]' "$work/t-dead.json"); do
    mv -f "$BOT/done/${k#mt:}.json" "$BOT/failed/${k#mt:}.json" 2>/dev/null
  done
  [ -n "$tsum" ] || tsum="; $(jq length "$work/t-got.json") del bot, $tcount mensajes${batch:+ ($batch)}"
}
accounts || exit 1
[ -n "$DRY" ] || transcripts
# Cada calendario con su direccion y el Drive de la misma cuenta (sin el, sus notas no se leen).
jq -c --rawfile c "$work/calendars" --rawfile d "$work/drives" '
  . as $acc
  | ($d | split("\n") | map(select(length > 0))) as $drives
  | [$c | split("\n")[] | select(length > 0) | select($acc[.] != null) | . as $p
     | {prefijo: $p, direccion: $acc[$p], drive: ([$drives[] | select($acc[.] == $acc[$p])] | .[0])}]
' "$STATE/meet-accounts.json" > "$work/cals.json" 2>/dev/null || echo '[]' > "$work/cals.json"
if [ "$(jq length "$work/cals.json")" -eq 0 ]; then
  set_status error "no se sabe la direccion de ningun calendario (prueba: argos-office-meet accounts)"
  exit 1
fi

# Ventana: las reuniones que terminaron desde hace LOOKBACK horas (o desde una hora antes de la
# ultima pasada buena, si fue antes; 3 dias como mucho) hasta hace SETTLE minutos (las notas
# tardan en llegar). Lo ya leido no se repite (meet-seen).
last_ok=$(cat "$STATE/meet-last-ok" 2>/dev/null || echo 0)
case $last_ok in ''|*[!0-9]*) last_ok=0 ;; esac
from=$((started - LOOKBACK_HOURS * 3600))
if [ "$last_ok" -gt 0 ] && [ $((last_ok - 3600)) -lt "$from" ]; then from=$((last_ok - 3600)); fi
[ "$from" -ge $((started - 259200)) ] || from=$((started - 259200))
until=$((started - SETTLE_MINUTES * 60))

# Con el bot (fase 7b: OFFICE_MEETBOT_HOST y algun proyecto con meet.bot) se listan tambien las
# reuniones que van a empezar, para argos-office-meetbot.
bot_on=
if [ -n "$BOT_HOST" ] && [ "$(jq 'map(select(.bot)) | length' "$work/projects.json")" -gt 0 ]; then bot_on=1; fi

# --- Paso 1: la lista de reuniones terminadas con notas (y, con el bot, las que van a empezar) ---
{
  printf 'Lista de reuniones. Ahora: %s (hora de Colombia).\n\n' "$(date '+%Y-%m-%d %H:%M')"
  jq -n --slurpfile c "$work/cals.json" --arg from "$(local_time "$from")" --arg to "$(local_time "$until")" \
    --arg bot "$bot_on" --arg nfrom "$(local_time $((started - 1800)))" --arg nto "$(local_time $((started + UPCOMING_MINUTES * 60)))" \
    '{calendarios: ($c[0] | map({prefijo, direccion})), desde: $from, hasta: $to}
     + (if $bot == "" then {} else {proximas: {desde: $nfrom, hasta: $nto}} end)'
} > "$work/list-prompt.txt"
allow=
for p in $(jq -r '.[].prefijo' "$work/cals.json"); do allow="$allow ${p}__list_events"; done
{ cat "$work/deny"; for p in $(cat "$work/drives"); do echo "${p}__read_file_content"; done; } > "$work/list-deny"
sid=$(new_session)
(cd "$work/cwd" && ENABLE_TOOL_SEARCH=false limited 900 "$CLAUDE" -p --model "$MODEL" --tools Read \
  --no-session-persistence --session-id "$sid" --permission-mode dontAsk --max-budget-usd "$BUDGET" \
  --system-prompt-file "$OFFICE/prompts/meet-list.md" \
  --json-schema "$(cat "$OFFICE/schemas/meet-list.json")" --output-format json \
  --allowedTools $allow "$(results_of "$sid")" --disallowedTools $(cat "$work/list-deny") \
  < "$work/list-prompt.txt" > "$work/list-out.json" 2> "$work/list-err.txt")
rc=$?
[ -n "$DRY" ] || cp "$work/list-out.json" "$OFFICE/log/meet/l-$(date -u +%Y%m%dT%H%M%SZ).json" 2>/dev/null
so=$(structured "$work/list-out.json")
if [ "$rc" -ne 0 ] || [ -z "$so" ] || ! printf '%s' "$so" | jq -e '.events | type == "array"' > /dev/null 2>&1; then
  cat "$work/list-out.json" >> "$work/list-err.txt" 2>/dev/null
  metric list false 0 "$work/list-out.json"
  failed "$work/list-err.txt" "la lista de reuniones fallo (codigo $rc)"
  exit 1
fi
printf '%s' "$so" > "$work/list.json"
metric list true "$(jq '.events | length' "$work/list.json")" "$work/list-out.json"

# Solo eventos de calendarios conocidos, con id, horas y enlace de Meet validos; cada uno con su
# proyecto, si las reglas le dan uno: una palabra del titulo (entre dos, la mas larga), un
# asistente o el organizador, o su dominio; si empatan, el primero por nombre.
jq -c --slurpfile cals "$work/cals.json" --slurpfile p "$work/projects.json" --arg re "$EMAIL_RE" '
  def line($n): tostring | gsub("[[:cntrl:]]"; " ") | .[:$n];
  def epoch: strings
    | capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\\.[0-9]+)?(?<z>Z|[+-][0-9]{2}:[0-9]{2})$")
    | (.d + "Z" | fromdateiso8601)
      - (if .z == "Z" then 0
         else ((.z[1:3] | tonumber) * 3600 + (.z[4:6] | tonumber) * 60) * (if .z[0:1] == "+" then 1 else -1 end) end);
  def addr: strings | ascii_downcase | sub("^mailto:"; "") | select(test($re));
  ($cals[0] | INDEX(.prefijo)) as $c
  | [(.events // [])[]? | objects
     | select((.calendar | type) == "string" and $c[.calendar] != null)
     | select((.event_id | type) == "string" and (.event_id | test("^[A-Za-z0-9_]{5,300}$")))
     | ("mt:" + .event_id) as $key
     | (.end | epoch) as $end
     | (.start | epoch) as $start
     | select($start <= $end)
     | (.meet | strings | capture("^https://meet\\.google\\.com/(?<c>[a-z]{3}-[a-z]{4}-[a-z]{3})([/?#]|$)") | .c) as $code
     | ([.notes[]? | strings | select(test("^[A-Za-z0-9_-]{20,100}$"))] | unique | .[:4]) as $notes
     | ((.organizer | addr) // "") as $organizer
     | ([.attendees[]? | addr] | unique | .[:100]) as $attendees
     | (.title // "" | line(200)) as $title
     | ($title | ascii_downcase) as $t
     | ([$organizer] + $attendees | map(select(. != "")) | unique) as $people
     | ([$p[0][] | . as $q
         | ([$q.titles[] | select(. as $w | $t | contains($w)) | length] | max) as $hit
         | (if $hit != null then [3, $hit]
            elif any($q.attendees[]; . as $a | ($a | startswith("@") | not) and ($people | index($a)) != null) then [2, 0]
            elif any($q.attendees[]; . as $a | ($a | startswith("@")) and any($people[]; endswith($a))) then [1, 0]
            else [0, 0] end) as $score
         | select($score[0] > 0) | {id: $q.id, score: $score, name: $q.name, bot: $q.bot}]
        | sort_by(-.score[0], -.score[1], .name, .id) | .[0]) as $best
     | {key: $key, event_id: .event_id, calendar: .calendar, account: $c[.calendar].direccion, drive: $c[.calendar].drive,
        title: $title, start: $start, end: $end, meet: $code, organizer: $organizer, attendees: $attendees,
        notes: $notes, project: $best.id, bot: ($best.bot == true)}]
  | unique_by(.key) | sort_by(.end, .key)
' "$work/list.json" > "$work/all.json" 2> "$work/jq-err.txt" || {
  set_status error "no se pudo validar la lista de reuniones: $(head -c 300 "$work/jq-err.txt" | tr '\n' ' ')"
  exit 1
}
# Las terminadas dentro de la ventana, con notas y sin leer; ni las que tiene el bot (las lee el
# paso 0 con su transcripcion; si el bot falla, vuelven aqui).
touch "$STATE/meet-seen"
ls "$BOT/sent" "$BOT/done" 2>/dev/null | sed -n 's/^\([A-Za-z0-9_]*\)\.json$/mt:\1/p' > "$work/bot-keys"
jq -c --rawfile seen "$STATE/meet-seen" --rawfile bot "$work/bot-keys" --argjson from "$from" --argjson until "$until" '
  ($seen + "\n" + $bot | split("\n") | map(select(length > 0)) | INDEX(.)) as $s
  | map(select(($s[.key] | not) and .end >= $from and .end <= $until and (.notes | length) > 0))
' "$work/all.json" > "$work/events.json"
# Las que van a empezar (o empezaron hace poco) de un proyecto con el bot, para argos-office-meetbot.
if [ -z "$DRY" ]; then
  if [ -n "$bot_on" ]; then
    jq -c --argjson now "$started" --argjson ahead $((UPCOMING_MINUTES * 60)) '
      map(select(.bot and (.event_id | length) <= 200 and .start >= $now - 1800 and .start <= $now + $ahead and .end > $now)
          | {name: .event_id, key, meet, title, start, end, project, account, organizer, attendees})
    ' "$work/all.json" > "$STATE/meet-upcoming.tmp" && mv -f "$STATE/meet-upcoming.tmp" "$STATE/meet-upcoming.json"
  else
    rm -f "$STATE/meet-upcoming.json"
  fi
fi
jq -c 'map(select(.project != null))' "$work/events.json" > "$work/matched.json"
matched=$(jq length "$work/matched.json")
loose=$(( $(jq length "$work/events.json") - matched ))
if [ -n "$DRY" ]; then
  jq -r --argjson loose "$loose" \
    '"ARGOS_OFFICE_MEET_DRY \(length) \($loose)", (group_by(.project)[] | "\(.[0].project) \(length)")' "$work/matched.json"
  exit 0
fi
done_ok() {
  printf '%s\n' "$started" > "$STATE/meet-last"
  printf '%s\n' "$started" > "$STATE/meet-last-ok"
  find "$MAILBOX" -name 'mt-*.json' -mtime +7 -exec rm -f {} + 2>/dev/null
  find "$OFFICE/log/meet" -name '*.json' -mtime +14 -exec rm -f {} + 2>/dev/null
}
jq -c --argjson n "$MAX_MEETINGS" 'map(select(.drive != null)) | .[:$n]' "$work/matched.json" > "$work/to-read.json"
nodrive=$(jq 'map(select(.drive == null)) | length' "$work/matched.json")
if [ "$(jq length "$work/to-read.json")" -eq 0 ]; then
  done_ok
  set_status ok "sin reuniones nuevas$tsum$([ "$loose" -gt 0 ] && echo "; $loose sin proyecto")$([ "$nodrive" -gt 0 ] && echo "; $nodrive sin Drive conectado")"
  exit 0
fi

# --- Paso 2: las notas de las reuniones de un proyecto ---
{
  printf 'Notas de reuniones. Ahora: %s (hora de Colombia).\n\n' "$(date '+%Y-%m-%d %H:%M')"
  jq -n --slurpfile m "$work/to-read.json" \
    '{reuniones: ($m[0] | map({id: .key, prefijo: .drive, titulo: .title, documentos: .notes}))}'
} > "$work/read-prompt.txt"
allow=
for d in $(jq -r '[.[].drive] | unique | .[]' "$work/to-read.json"); do allow="$allow ${d}__read_file_content"; done
{ cat "$work/deny"; for p in $(cat "$work/calendars"); do echo "${p}__list_events"; done; } > "$work/read-deny"
sid=$(new_session)
(cd "$work/cwd" && ENABLE_TOOL_SEARCH=false limited 900 "$CLAUDE" -p --model "$MODEL" --tools Read \
  --no-session-persistence --session-id "$sid" --permission-mode dontAsk --max-budget-usd "$BUDGET" \
  --system-prompt-file "$OFFICE/prompts/meet-read.md" \
  --json-schema "$(cat "$OFFICE/schemas/meet-read.json")" --output-format json \
  --allowedTools $allow "$(results_of "$sid")" --disallowedTools $(cat "$work/read-deny") \
  < "$work/read-prompt.txt" > "$work/read-out.json" 2> "$work/read-err.txt")
rc=$?
cp "$work/read-out.json" "$OFFICE/log/meet/r-$(date -u +%Y%m%dT%H%M%SZ).json" 2>/dev/null
so=$(structured "$work/read-out.json")
if [ "$rc" -ne 0 ] || [ -z "$so" ] || ! printf '%s' "$so" | jq -e '.meetings | type == "array"' > /dev/null 2>&1; then
  cat "$work/read-out.json" >> "$work/read-err.txt" 2>/dev/null
  metric read false 0 "$work/read-out.json"
  failed "$work/read-err.txt" "la lectura de las notas fallo (codigo $rc)"
  exit 1
fi
printf '%s' "$so" > "$work/read.json"

to_messages "$work/read.json" "$work/to-read.json" "$work/got.json" || {
  set_status error "no se pudieron validar las notas: $(head -c 300 "$work/jq-err.txt" | tr '\n' ' ')"
  exit 1
}
jq -c '[.[].messages[]] | sort_by(.ts, .id)' "$work/got.json" > "$work/messages.json"
count=$(jq length "$work/messages.json")

# Las que no se pudieron leer se reintentan; a la tercera se dan por vistas.
jq -c --slurpfile got "$work/got.json" '[.[].key] - [$got[0][].key]' "$work/to-read.json" > "$work/unread.json"
count_tries "$work/unread.json" "" "$work/dead.json"

nbatch=
if [ "$count" -gt 0 ]; then
  write_batch "$work/messages.json" || { set_status error "no se pudo escribir el lote"; exit 1; }
  nbatch=$batch
fi
{ jq -r '.[].key' "$work/got.json"; jq -r '.[]' "$work/dead.json"; } >> "$STATE/meet-seen"
tail -n 5000 "$STATE/meet-seen" > "$STATE/meet-seen.tmp" && mv -f "$STATE/meet-seen.tmp" "$STATE/meet-seen"
metric read true "$(jq length "$work/got.json")" "$work/read-out.json"
done_ok
unread=$(jq length "$work/unread.json")
set_status ok "$(jq length "$work/got.json") reuniones leidas, $count mensajes${nbatch:+ ($nbatch)}$tsum$([ "$unread" -gt 0 ] && echo "; $unread sin poder leer")$([ "$loose" -gt 0 ] && echo "; $loose sin proyecto")$([ "$nodrive" -gt 0 ] && echo "; $nodrive sin Drive conectado")"
exit 0

"""#
}
