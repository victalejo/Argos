//
//  OfficeMailScript.swift
//  ArgosCore
//
//  `argos-office-gmail`: la lectura de Gmail de la oficina (Argos 3.0, fase 2), con el usuario
//  de la oficina y su sesión de claude.ai (los conectores de Gmail). Una ejecución de Claude
//  Code que solo puede buscar y leer hilos: lista permitida + `--permission-mode dontAsk` (lo
//  demás se deniega), sin herramientas propias y con el resto de conectores fuera (no caben y
//  no hacen falta). La búsqueda la arma el script con los remitentes y etiquetas de cada
//  proyecto (`mail-sources.json`, que deja el lector de WhatsApp); el modelo solo copia los
//  mensajes, que se validan aquí y quedan en un lote `gm-<UTC>.json` de la bandeja de la
//  oficina con el mismo formato que los de WhatsApp.
//
//  Desde la fase 4 también envía las respuestas a correos que el dueño aprobó (`send`, por
//  cron): las órdenes las deja el central en `outbox/` (solo él puede escribir ahí; ver
//  `OfficeFetchScript`), y cada una sale con una ejecución de Claude que solo puede llamar a la
//  herramienta de responder del buzón donde llegó el correo. Un hook `PreToolUse` (`hook`)
//  deja pasar UNA llamada y solo con el mensaje, el texto exacto, sin más destinatarios y con
//  la firma; lo que pasó se lee de la salida `stream-json`, no de lo que diga el modelo.
//
//  Límite conocido: «es mío» (`from_me`) sale del remitente que copia el modelo; un correo
//  malicioso podría hacerle inventar uno. Lo peor es una propuesta falsa o una resuelta de más,
//  que el usuario ve en la Bandeja y puede deshacer.
//

import Foundation

enum OfficeMailScript {

    /// Súbela con CADA cambio de `source` o de las instrucciones de `OfficeMail`.
    static let version = "argos-office-gmail 4"
    static let installedRelativePath = ".config/argos/office/bin/argos-office-gmail"

    static let source: String = #"""
#!/bin/sh
# argos-office-gmail 4
# Argos 3.0: lectura de Gmail de la oficina (cron a los 1, 21 y 41 minutos, antes de cada ronda).
#   argos-office-gmail            una pasada (si toca: OFFICE_GMAIL_EVERY_MINUTES)
#   argos-office-gmail accounts   vuelve a averiguar la direccion de cada buzon
#   argos-office-gmail dry-run    busca ya y solo dice cuantos correos tomaria (no escribe nada)
#   argos-office-gmail send       envia las respuestas en cola (cron cada 2 minutos; ver abajo)
# Claude Code con la sesion de claude.ai de la oficina: solo busca y lee hilos (lista permitida y
# --permission-mode dontAsk), sin herramientas propias y sin el resto de conectores. La busqueda
# sale de mail-sources.json (lo deja el lector de WhatsApp); lo que devuelve el modelo se valida
# aqui y queda en un lote gm-<UTC>.json para la ronda de la Recepcion.
# Envio: cada orden de $(dirname ARGOS_OFFICE_INBOX)/outbox/ (la deja el central, que es el unico que
# puede escribir ahi) sale una vez, en el hilo, solo al remitente y con la firma de Gmail: Claude solo
# puede llamar a la herramienta de responder de ese buzon, y el hook de abajo solo deja pasar una
# llamada con los argumentos exactos de la orden. Lo que salio se lee de la salida stream-json y se
# apunta en el log (reply.sent, o reply.failed tras 3 intentos, a las 24 horas o si no se sabe si salio).
set -u
umask 077
export TZ=America/Bogota

# Hook PreToolUse del envio (lo llama Claude Code con la llamada en stdin): sale con 0 solo para UNA
# llamada a la herramienta de la orden con su mensaje, su texto, la firma y sin otros destinatarios.
if [ "${1:-}" = hook ]; then
  order=${2:-}; tool=${3:-}; once=${4:-}
  if [ -f "$order" ] && [ -n "$tool" ] && [ -n "$once" ] && jq -e --slurpfile o "$order" --arg tool "$tool" '
       def trim: gsub("^[[:space:]]+|[[:space:]]+$"; "");
       $o[0] as $o | (.tool_input // null) as $i
       | .tool_name == $tool and ($i | type) == "object"
         and ([$i | keys[] | select(IN("messageId", "body", "includeSignature", "replyAll") | not)] | length) == 0
         and $i.messageId == $o.message and ($i.body | type) == "string" and ($i.body | trim) == ($o.text | trim)
         and $i.includeSignature == true and ($i.replyAll // false) == false
     ' > /dev/null 2>&1 && mkdir "$once" 2>/dev/null; then
    exit 0
  fi
  echo 'argos-office-gmail: solo se permite una respuesta, al remitente, con el texto exacto y la firma' >&2
  exit 2
fi
OFFICE=${ARGOS_OFFICE_HOME:-$HOME/.config/argos/office}
[ -f "$OFFICE/office.env" ] && . "$OFFICE/office.env"
INBOX=${ARGOS_OFFICE_INBOX:-/srv/argos-office/inbox}
SOURCES=${ARGOS_OFFICE_MAIL_SOURCES:-$(dirname "$INBOX")/mail-sources.json}
MAILBOX=$OFFICE/inbox
CLAUDE=${ARGOS_OFFICE_CLAUDE:-$HOME/.local/bin/claude}
MODEL=${OFFICE_MODEL_GMAIL:-claude-sonnet-5-5}
BUDGET=${OFFICE_GMAIL_BUDGET_USD:-3.00}
EVERY=${OFFICE_GMAIL_EVERY_MINUTES:-20}
MAX_THREADS=${OFFICE_GMAIL_MAX_THREADS:-20}
BACKFILL_HOURS=${OFFICE_GMAIL_BACKFILL_HOURS:-24}
STATE=$OFFICE/state
METRICS=$OFFICE/metrics/gmail.ndjson
OUTBOX=${ARGOS_OFFICE_OUTBOX:-$(dirname "$INBOX")/outbox}
WORK=$HOME/.config/argos/bin/argos-work
SEND_MODEL=${OFFICE_MODEL_GMAIL_SEND:-$MODEL}
SEND_BUDGET=${OFFICE_GMAIL_SEND_BUDGET_USD:-1.00}
SEND_HOURS=24
SEND_TRIES=3
SEND_MAX=5
SENT=$STATE/mail-out
READS="get_message get_thread search_threads"
WRITES="apply_sensitive_message_label apply_sensitive_thread_label create_draft create_label delete_draft
delete_label download_gmail_attachment forward get_draft label_message label_thread list_drafts list_labels
mark_message_spam mark_thread_spam reply send_message trash_message trash_thread unlabel_message
unlabel_thread unmark_message_spam unmark_thread_spam untrash_message untrash_thread update_draft
update_label update_message_labels"
for v in "$EVERY" "$MAX_THREADS" "$BACKFILL_HOURS"; do
  case $v in ''|*[!0-9]*) echo 'argos-office-gmail: ajuste no numerico' >&2; exit 64 ;; esac
done
mkdir -p "$STATE" "$MAILBOX" "$OFFICE/metrics" "$OFFICE/log/gmail" || exit 1
\#(OfficeStatusShell.functions)
# La lectura y el envio van por separado: una lectura larga no retrasa una respuesta.
MODE=read
[ "${1:-}" = send ] && MODE=send
LOCK=gmail
[ "$MODE" = send ] && LOCK=gmail-send
find "$STATE" -maxdepth 1 -name "$LOCK.lock" -type d -mmin +60 -exec rmdir {} \; 2>/dev/null
mkdir "$STATE/$LOCK.lock" 2>/dev/null || exit 0
work=
cleanup() { [ -n "$work" ] && rm -rf "$work"; rmdir "$STATE/$LOCK.lock" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
work=$(mktemp -d "$STATE/gmail.XXXXXX") || exit 1

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
limited() { if command -v timeout > /dev/null 2>&1; then timeout "$@"; else shift; "$@"; fi; }
set_status() {
  jq -n --arg at "$(now_utc)" --arg state "$1" --arg message "$2" \
    '{at: $at, state: $state, message: $message}' > "$STATE/$LOCK-status.tmp" \
    && mv -f "$STATE/$LOCK-status.tmp" "$STATE/$LOCK-status.json" && publish_status "$LOCK"
}
metric() {
  jq -n -c --arg at "$(now_utc)" --arg kind "$1" --argjson ok "$2" --argjson messages "$3" --rawfile out "$4" \
    '{at: $at, kind: $kind, ok: $ok, messages: $messages, cost_usd: (($out | fromjson? | .total_cost_usd?) // 0)}' \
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

# Servidores MCP que ve la sesion: los conectores de claude.ai y los de plugins.
# Prefijo de herramientas de un servidor (claude.ai Gmail a1b2c3d4 -> mcp__claude_ai_Gmail_a1b2c3d4).
to_prefix() { awk 'NF { s = $0; gsub(/[^A-Za-z0-9_-]/, "_", s); print "mcp__" s }'; }
discover() {
  { jq -r '.claudeAiMcpEverConnected[]? | strings' "$HOME/.claude.json" 2>/dev/null
    limited 120 "$CLAUDE" mcp list 2>/dev/null | awk '/ - / { i = index($0, ": "); if (i > 1) print substr($0, 1, i - 1) }'
  } | sort -u > "$work/servers"
  to_prefix < "$work/servers" > "$work/prefixes"
  grep -E '^claude\.ai Gmail( [0-9a-f]+)?$' "$work/servers" | to_prefix > "$work/gmail" || true
  if [ -n "${OFFICE_GMAIL_SERVERS:-}" ]; then
    printf '%s\n' $OFFICE_GMAIL_SERVERS | grep -xF -f "$work/gmail" > "$work/g.tmp"; mv -f "$work/g.tmp" "$work/gmail"
  fi
  grep -vE '^claude\.ai Gmail( [0-9a-f]+)?$' "$work/servers" | to_prefix > "$work/deny" || true
  grep -E '^claude\.ai Gmail( [0-9a-f]+)?$' "$work/servers" | to_prefix | grep -vxF -f "$work/gmail" >> "$work/deny" || true
  for p in $(cat "$work/gmail"); do for w in $WRITES; do echo "${p}__$w"; done; done >> "$work/deny"
}
# En pausa no se lee ni se envia nada (lo que espera sigue en Gmail o en la cola).
if paused && { [ "$MODE" = send ] || [ -z "${1:-}" ]; }; then
  set_status paused "en pausa"
  [ "$MODE" = send ] && echo 'ARGOS_OFFICE_GMAIL_SENT 0 0'
  exit 0
fi
[ "$MODE" = send ] || discover

# Direccion de cada buzon: OFFICE_GMAIL_ACCOUNTS ("prefijo=direccion ...") o, si no, se le pregunta
# a Claude (la ve en las instrucciones de cada conector) y queda en cache una semana.
EMAIL_RE='^[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}$'
accounts() {
  if [ -n "${OFFICE_GMAIL_ACCOUNTS:-}" ]; then
    printf '%s\n' $OFFICE_GMAIL_ACCOUNTS | jq -R -n --rawfile g "$work/gmail" --arg re "$EMAIL_RE" '
      ($g | split("\n") | map(select(length > 0))) as $known
      | [inputs | capture("^(?<p>[^=]+)=(?<a>.+)$")? | select(.p as $p | $known | index($p)) | select(.a | test($re))
         | {key: .p, value: (.a | ascii_downcase)}] | from_entries' > "$STATE/gmail-accounts.json"
    return
  fi
  if [ "${1:-}" != "--refresh" ] && [ -s "$STATE/gmail-accounts.json" ] \
     && [ -z "$(find "$STATE/gmail-accounts.json" -mtime +7 2>/dev/null)" ] \
     && jq -e --rawfile g "$work/gmail" '. as $a | $g | split("\n") | map(select(length > 0)) | all($a[.] != null)' \
          "$STATE/gmail-accounts.json" > /dev/null 2>&1; then
    return
  fi
  ENABLE_TOOL_SEARCH=false limited 300 "$CLAUDE" -p --model "$MODEL" --tools "" \
    --no-session-persistence --permission-mode dontAsk --max-budget-usd "$BUDGET" \
    --system-prompt-file "$OFFICE/prompts/gmail-accounts.md" \
    --json-schema "$(cat "$OFFICE/schemas/gmail-accounts.json")" --output-format json \
    --disallowedTools $(cat "$work/deny") \
    > "$work/accounts.json" 2> "$work/accounts.err" <<EOF
Servidores de Gmail: $(tr '\n' ' ' < "$work/gmail")
EOF
  rc=$?
  metric accounts "$([ "$rc" -eq 0 ] && echo true || echo false)" 0 "$work/accounts.json"
  [ "$rc" -eq 0 ] || { failed "$work/accounts.err" "no se pudieron leer las cuentas de Gmail"; return 1; }
  jq --rawfile g "$work/gmail" --arg re "$EMAIL_RE" '
    ($g | split("\n") | map(select(length > 0))) as $known
    | (if (.structured_output | type) == "object" then .structured_output else (.result // "" | fromjson? // {}) end)
    | [(.accounts // [])[]? | objects | select((.prefix | type) == "string" and (.address | type) == "string")
       | select(.prefix as $p | $known | index($p)) | select(.address | test($re))
       | {key: .prefix, value: (.address | ascii_downcase)}]
    | from_entries' "$work/accounts.json" > "$work/acc.tmp" 2>/dev/null && mv -f "$work/acc.tmp" "$STATE/gmail-accounts.json"
}

# --- Envio de las respuestas en cola (argos-office-gmail send) ---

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
utc_of() { date -u -d "@$1" "+$2" 2>/dev/null || date -u -r "$1" "+$2"; }
# Apunta un evento de una respuesta ($1 tipo, $2 tarea, $3 datos JSON). Va primero a mail-unrecorded:
# lo que el log no tome se reintenta en la pasada siguiente (argos-work no repite un id).
record() {
  ms=$(date +%s%3N 2>/dev/null)
  case $ms in ''|*[!0-9]*) ms=$(perl -MTime::HiRes=time -e 'printf("%.0f", time() * 1000)' 2>/dev/null) ;; esac
  case $ms in ''|*[!0-9]*) ms=$(( $(date +%s) * 1000 )) ;; esac
  sec=$((ms / 1000))
  jq -n -r -c --arg id "$(ulids 1 "$ms")" --arg month "$(utc_of "$sec" '%Y-%m')" \
    --arg ts "$(printf '%s.%03dZ' "$(utc_of "$sec" '%Y-%m-%dT%H:%M:%S')" $((ms % 1000)))" \
    --arg kind "$1" --arg task "$2" --argjson data "$3" \
    '{v: 1, id: $id, ts: $ts, task: $task, kind: $kind, by: {kind: "script", id: "argos-office-gmail"}, data: $data}
     | "\($month)/\(.id) \(tojson)"' >> "$STATE/mail-unrecorded"
}
flush() {
  [ -s "$STATE/mail-unrecorded" ] || return 0
  out=$(sh "$WORK" append < "$STATE/mail-unrecorded" 2>/dev/null) || return 0
  if printf '%s\n' "$out" | grep -qE '^ARGOS_WORK_APPENDED [0-9]+ [0-9]+ 0$'; then
    : > "$STATE/mail-unrecorded"
    [ -f "$HOME/.config/argos/work/hub/conf" ] && ( sh "$WORK" sync > /dev/null 2>&1 & )
  fi
  return 0
}
# Por que no salio: sesion caducada, limite de uso u otra cosa.
reason_of() {
  { cat "$work/send-err.txt"; jq -r '(.result // "" | tostring), (.subtype // "" | tostring)' "$work/send-result.json"; } \
    2>/dev/null > "$work/send-why.txt"
  if grep -qiE 'login|authenticat|oauth|401|credential' "$work/send-why.txt"; then echo login
  elif grep -qiE 'usage limit|rate limit|429' "$work/send-why.txt"; then echo limit
  else echo error; fi
}

# Una orden ($work/order.json) por el buzon $1: deja en $work/sent.json lo que paso (sent, unknown o
# unsent), leido de las llamadas y respuestas de la salida stream-json.
send_one() {
  tool="$1__reply"
  self=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
  rm -rf "$work/once"
  jq -n --arg self "$self" --arg order "$work/order.json" --arg tool "$tool" --arg once "$work/once" '
    {hooks: {PreToolUse: [{matcher: "*", hooks: [{type: "command", timeout: 30,
       command: ("sh " + ([$self, "hook", $order, $tool, $once] | map(@sh) | join(" ")) + " || exit 2")}]}]}}
  ' > "$work/send-settings.json"
  # Fuera los demas servidores y buzones enteros y, de este, todo menos responder.
  { grep -vxF "$1" "$work/prefixes"; for w in $WRITES $READS; do [ "$w" = reply ] || echo "$1__$w"; done; } > "$work/send-deny"
  { printf 'Herramienta: %s\n\nArgumentos (JSON):\n' "$tool"
    jq -c '{messageId: .message, body: .text, includeSignature: true}' "$work/order.json"; } > "$work/send-prompt.txt"
  ENABLE_TOOL_SEARCH=false limited 300 "$CLAUDE" -p --model "$SEND_MODEL" --tools "" \
    --no-session-persistence --permission-mode dontAsk --max-budget-usd "$SEND_BUDGET" \
    --system-prompt-file "$OFFICE/prompts/gmail-send.md" --settings "$work/send-settings.json" \
    --output-format stream-json --verbose --allowedTools "$tool" --disallowedTools $(cat "$work/send-deny") \
    < "$work/send-prompt.txt" > "$work/send-out.ndjson" 2> "$work/send-err.txt"
  cp "$work/send-out.ndjson" "$OFFICE/log/gmail/s-$(date -u +%Y%m%dT%H%M%SZ).ndjson" 2>/dev/null
  jq -R -c 'fromjson? // empty | objects' "$work/send-out.ndjson" > "$work/send-lines.ndjson" 2>/dev/null
  jq -c 'select(.type == "result")' "$work/send-lines.ndjson" 2>/dev/null | tail -n 1 > "$work/send-result.json"
  hooked=0; [ -d "$work/once" ] && hooked=1
  jq -s -c --arg tool "$tool" --arg hooked "$hooked" '
    def body: if type == "string" then . elif type == "array" then map(.text? | strings) | join("") else "" end;
    def gid: strings | select(test("^[A-Za-z0-9_-]{6,128}$"));
    [.[] | select(.type == "assistant") | .message.content[]? | objects
     | select(.type == "tool_use" and .name == $tool) | .id] as $uses
    | [.[] | select(.type == "user") | .message.content[]? | objects
       | select(.type == "tool_result" and (.tool_use_id as $u | $uses | index($u)) != null)] as $results
    | ($results | map(select(.is_error != true))) as $ok
    | if ($ok | length) > 0 then
        ($ok[0].content | body | fromjson? // {}) as $j
        | {state: "sent", hooked: ($hooked == "1"),
           message: ((if ($j | type) == "object" then $j.id else null end | gid) // ""),
           thread: ((if ($j | type) == "object" then $j.threadId else null end | gid) // "")}
      elif $hooked == "1" and ($uses | length) > ($results | length) then {state: "unknown"}
      else {state: "unsent"} end
  ' "$work/send-lines.ndjson" > "$work/sent.json" 2>/dev/null || echo '{"state":"unsent"}' > "$work/sent.json"
  metric send "$(jq '.state == "sent"' "$work/sent.json")" 0 "$work/send-result.json"
}

send_all() {
  mkdir -p "$SENT" || exit 1
  flush
  # Ordenes por enviar: nombre valido y sin marca, o con la de una pasada que se corto a medias.
  ls -1 "$OUTBOX" 2>/dev/null | grep -E '^[0-9A-HJKMNP-TV-Z]{26}\.json$' | sort > "$work/orders" || true
  : > "$work/todo"
  while IFS= read -r f <&3; do
    m="$SENT/${f%.json}"
    if [ ! -e "$m" ] || [ "$(head -n 1 "$m")" = sending ]; then printf '%s\n' "$f" >> "$work/todo"; fi
  done 3< "$work/orders"
  find "$SENT" -type f -mtime +30 -exec rm -f {} + 2>/dev/null
  [ -s "$work/todo" ] || exit 0
  [ -s "$STATE/mail-out-tries.json" ] || echo '{}' > "$STATE/mail-out-tries.json"
  discover
  ready=1
  if [ ! -s "$work/gmail" ]; then
    set_status error "la sesion de la oficina no tiene conectores de Gmail (haz /login y conectalos en claude.ai)"; ready=
  elif ! accounts; then
    ready=
  fi
  now=$(date +%s); done_n=0; failed_n=0; tried=0; refreshed=; warn=
  while IFS= read -r f <&3; do
    name=${f%.json}; m="$SENT/$name"
    jq -c --arg name "$name" --arg re "$EMAIL_RE" '
      def ulid: strings | select(test("^[0-9A-HJKMNP-TV-Z]{26}$"));
      def gid: strings | select(test("^[A-Za-z0-9_-]{6,128}$"));
      select(type == "object" and .v == 1 and .order == $name)
      | {order, task: (.task | ulid), draft: (.draft | ulid),
         account: (.account | strings | ascii_downcase | select(test($re))), message: (.message | gid),
         thread: ((.thread | gid) // ""),
         text: (.text | strings | select((gsub("[[:space:]]"; "") | length) > 0 and length <= 4000)),
         at: (.at | strings | select(test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) | fromdateiso8601)}
    ' "$OUTBOX/$f" > "$work/order.json" 2>/dev/null
    if [ ! -s "$work/order.json" ]; then printf 'invalid\n' > "$m"; continue; fi
    task=$(jq -r .task "$work/order.json")
    base=$(jq -c '{channel: "gmail", draft, order}' "$work/order.json")
    if [ -e "$m" ]; then
      # Una pasada anterior se corto con la llamada en marcha: no se sabe si salio.
      printf 'unknown\n' > "$m"
      record reply.failed "$task" "$(printf '%s' "$base" | jq -c '. + {reason: "unknown"}')"
      failed_n=$((failed_n + 1)); continue
    fi
    if [ $((now - $(jq -r .at "$work/order.json"))) -gt $((SEND_HOURS * 3600)) ]; then
      printf 'expired\n' > "$m"
      record reply.failed "$task" "$(printf '%s' "$base" | jq -c '. + {reason: "expired"}')"
      failed_n=$((failed_n + 1)); continue
    fi
    [ -n "$ready" ] && [ "$tried" -lt "$SEND_MAX" ] || continue
    tried=$((tried + 1))
    account=$(jq -r .account "$work/order.json")
    prefix=$(jq -r --arg a "$account" 'to_entries | map(select(.value == $a)) | .[0].key // empty' "$STATE/gmail-accounts.json")
    if [ -z "$prefix" ] && [ -z "$refreshed" ]; then
      refreshed=1
      accounts --refresh
      prefix=$(jq -r --arg a "$account" 'to_entries | map(select(.value == $a)) | .[0].key // empty' "$STATE/gmail-accounts.json")
    fi
    if [ -z "$prefix" ]; then
      why=mailbox
    else
      ( set -C; printf 'sending\n' > "$m" ) 2>/dev/null || continue
      send_one "$prefix"
      why=$(jq -r .state "$work/sent.json")
    fi
    case $why in
      sent)
        printf 'sent %s\n' "$(jq -r .message "$work/sent.json")" > "$m"
        record reply.sent "$task" "$(jq -c --slurpfile s "$work/sent.json" '
          {channel: "gmail", draft, order, text} + ($s[0] | with_entries(select(.key | IN("message", "thread")) | select(.value != "")))
        ' "$work/order.json")"
        [ "$(jq -r .hooked "$work/sent.json")" = true ] || warn="salio una respuesta sin pasar por el hook (orden $name)"
        done_n=$((done_n + 1)) ;;
      unknown)
        printf 'unknown\n' > "$m"
        record reply.failed "$task" "$(printf '%s' "$base" | jq -c '. + {reason: "unknown"}')"
        failed_n=$((failed_n + 1)) ;;
      *)
        [ "$why" = unsent ] && why=$(reason_of)
        rm -f "$m"
        n=$(jq -r --arg o "$name" '(.[$o] // 0) + 1' "$STATE/mail-out-tries.json")
        jq --arg o "$name" --argjson n "$n" '.[$o] = $n | to_entries | .[-200:] | from_entries' \
          "$STATE/mail-out-tries.json" > "$work/tries.json" && mv -f "$work/tries.json" "$STATE/mail-out-tries.json"
        if [ "$n" -ge "$SEND_TRIES" ]; then
          printf 'failed %s\n' "$why" > "$m"
          record reply.failed "$task" "$(printf '%s' "$base" | jq -c --arg r "$why" '. + {reason: $r}')"
          failed_n=$((failed_n + 1))
        fi ;;
    esac
  done 3< "$work/todo"
  flush
  if [ -n "$warn" ]; then set_status error "$warn"
  elif [ -n "$ready" ]; then set_status ok "$done_n respuestas enviadas, $failed_n fallidas"; fi
  echo "ARGOS_OFFICE_GMAIL_SENT $done_n $failed_n"
  exit 0
}
[ "$MODE" = send ] && send_all

DRY=
[ "${1:-}" = dry-run ] && DRY=1
if [ "${1:-}" = accounts ]; then
  [ -s "$work/gmail" ] || { echo 'argos-office-gmail: la sesion no tiene conectores de Gmail' >&2; exit 1; }
  accounts --refresh || exit 1
  cat "$STATE/gmail-accounts.json"
  exit 0
fi

# Proyectos con correo (validado otra vez: va dentro de una busqueda de Gmail).
jq -c '
  def sender: strings | ascii_downcase | select(test("^([a-z0-9._%+-]+)?@[a-z0-9-]+(\\.[a-z0-9-]+)*\\.[a-z]{2,}$"));
  def tag: strings | select(length > 0 and length <= 100 and (test("[\\x00-\\x1f\\x7f\"\\\\]") | not));
  (.projects // {}) | to_entries
  | map(select(.key | test("^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$")) | select(.value | type == "object")
        | {id: (.key | ascii_upcase), name: (.value.name // "" | tostring | .[:120]), node: (.value.node // "" | tostring | .[:64]),
           about: (.value.about // "" | tostring | .[:2000]),
           senders: ([.value.mail.senders[]? | sender] | unique | .[:50]),
           labels: ([.value.mail.labels[]? | tag] | unique | .[:20])}
        | select(.name != "" and ((.senders | length) + (.labels | length)) > 0))
' "$SOURCES" > "$work/projects.json" 2>/dev/null || echo '[]' > "$work/projects.json"
if [ "$(jq length "$work/projects.json")" -eq 0 ]; then
  set_status idle "ningun proyecto tiene correo en sus fuentes"
  exit 0
fi
if [ ! -s "$work/gmail" ]; then
  set_status error "la sesion de la oficina no tiene conectores de Gmail (haz /login y conectalos en claude.ai)"
  exit 1
fi
started=$(date +%s)
last=$(cat "$STATE/gmail-last" 2>/dev/null || echo 0)
case $last in ''|*[!0-9]*) last=0 ;; esac
[ -n "$DRY" ] || [ $((started - last)) -ge $((EVERY * 60 - 60)) ] || exit 0

accounts || exit 1
if [ "$(jq length "$STATE/gmail-accounts.json" 2>/dev/null || echo 0)" -eq 0 ]; then
  set_status error "no se sabe la direccion de ningun buzon (prueba: argos-office-gmail accounts)"
  exit 1
fi

cursor=$(cat "$STATE/gmail-cursor" 2>/dev/null || echo 0)
case $cursor in ''|*[!0-9]*) cursor=0 ;; esac
[ "$cursor" -gt 0 ] || cursor=$((started - BACKFILL_HOURS * 3600))
after=$((cursor - 600))

# Una busqueda por proyecto: de, para o en copia de sus remitentes, o con sus etiquetas.
jq -c --argjson after "$after" '
  map(. as $p
      | ([if ($p.senders | length) > 0 then ($p.senders | join(" OR ")) as $s | "from:(\($s))", "to:(\($s))", "cc:(\($s))" else empty end]
         + [$p.labels[] | "label:" + (ascii_downcase | gsub("[^[:alnum:]_.-]"; "-"))]) as $parts
      | {proyecto: $p.id, nombre: $p.name, consulta: "(\($parts | join(" OR "))) after:\($after)"})
' "$work/projects.json" > "$work/searches.json"
jq -c 'to_entries | map({prefijo: .key, direccion: .value})' "$STATE/gmail-accounts.json" > "$work/accounts-list.json"
{
  printf 'Lectura de Gmail. Ahora: %s (hora de Colombia). Desde: %s (UTC).\n\n' "$(date '+%Y-%m-%d %H:%M')" "$(date -u -d "@$after" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -r "$after" '+%Y-%m-%dT%H:%M:%SZ')"
  jq -n --slurpfile a "$work/accounts-list.json" --slurpfile s "$work/searches.json" --argjson max "$MAX_THREADS" \
    '{cuentas: $a[0], busquedas: $s[0], max_hilos_por_busqueda: $max}'
} > "$work/prompt.txt"

allow=
for p in $(jq -r 'keys[]' "$STATE/gmail-accounts.json"); do allow="$allow ${p}__search_threads ${p}__get_thread"; done
ENABLE_TOOL_SEARCH=false limited 900 "$CLAUDE" -p --model "$MODEL" --tools "" \
  --no-session-persistence --permission-mode dontAsk --max-budget-usd "$BUDGET" \
  --system-prompt-file "$OFFICE/prompts/gmail.md" \
  --json-schema "$(cat "$OFFICE/schemas/gmail.json")" --output-format json \
  --allowedTools $allow --disallowedTools $(cat "$work/deny") \
  < "$work/prompt.txt" > "$work/out.json" 2> "$work/err.txt"
rc=$?
[ -n "$DRY" ] || cp "$work/out.json" "$OFFICE/log/gmail/g-$(date -u +%Y%m%dT%H%M%SZ).json" 2>/dev/null
so=$(jq -c 'if (.structured_output | type) == "object" then .structured_output
            else (.result // "" | fromjson? // empty) end' "$work/out.json" 2>/dev/null)
if [ "$rc" -ne 0 ] || [ -z "$so" ] || ! printf '%s' "$so" | jq -e '.messages | type == "array"' > /dev/null 2>&1; then
  cat "$work/out.json" >> "$work/err.txt" 2>/dev/null
  metric fetch false 0 "$work/out.json"
  failed "$work/err.txt" "la lectura de Gmail fallo (codigo $rc)"
  exit 1
fi
printf '%s' "$so" > "$work/so.json"

# Solo mensajes de buzones y proyectos conocidos, con id, fecha y texto validos, y no vistos.
touch "$STATE/gmail-seen"
jq -c --slurpfile p "$work/projects.json" --slurpfile acc "$STATE/gmail-accounts.json" \
  --rawfile seen "$STATE/gmail-seen" --argjson after "$after" --argjson now "$started" '
  def line($n): tostring | gsub("[[:cntrl:]]"; " ") | .[:$n];
  def text($n): tostring | gsub("[\\x00-\\x08\\x0b-\\x1f\\x7f]"; " ") | .[:$n];
  ($p[0] | INDEX(.id)) as $projects
  | $acc[0] as $accounts
  | ([$accounts[]] | unique) as $mine
  | ($seen | split("\n") | map(select(length > 0)) | INDEX(.)) as $s
  | [(.messages // [])[]? | objects
     | select((.account | type) == "string" and $accounts[.account] != null)
     | select((.project | type) == "string" and $projects[.project | ascii_upcase] != null)
     | select((.message_id | type) == "string" and (.message_id | test("^[A-Za-z0-9_-]{6,128}$")))
     | select((.date | type) == "string" and (.date | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")))
     | (.date | fromdateiso8601) as $ts
     | select($ts >= $after and $ts <= $now + 300)
     | select((.text | type) == "string" and (.text | gsub("[[:space:]]"; "") | length) > 0)
     | ("gm:" + .message_id) as $id
     | select($s[$id] | not)
     | (.from // "" | line(200)) as $from
     | ($from | ascii_downcase | ((capture("<(?<a>[^>]+)>") | .a) // .) | gsub("[[:space:]\"]"; "")) as $address
     | ($mine | index($address) != null) as $me
     | {id: $id, ts: $ts, time: ($ts | todate),
        chat_id: ("gm:" + ((.thread_id | strings | select(test("^[A-Za-z0-9_-]{6,128}$"))) // .message_id)),
        chat: (.subject // "(sin asunto)" | line(200)), project: (.project | ascii_upcase), from_me: $me,
        sender: (if $me then "yo" else ($from | sub("\\s*<[^>]*>\\s*$"; "") | gsub("^\"|\"$"; "") | if . == "" then $from else . end) end),
        text: (.text | text(4000)), account: $accounts[.account]}]
  # Un correo de varios proyectos llega una vez por proyecto: va una vez, con todos (el primero
  # es el principal) y la Recepcion elige el de cada propuesta.
  | group_by(.id)
  | map(.[0] + {projects: (reduce (.[] | .project) as $x ([]; if index($x) == null then . + [$x] else . end))})
  | sort_by(.ts, .id)
' "$work/so.json" > "$work/messages.json" 2> "$work/jq-err.txt" || {
  set_status error "no se pudieron validar los correos: $(head -c 300 "$work/jq-err.txt" | tr '\n' ' ')"
  exit 1
}
count=$(jq length "$work/messages.json")
dropped=$(( $(jq '.messages | length' "$work/so.json") - count ))
if [ -n "$DRY" ]; then
  metric dry-run true "$count" "$work/out.json"
  jq -r --argjson dropped "$dropped" \
    '"ARGOS_OFFICE_GMAIL_DRY \(length) \($dropped)", (group_by(.project)[] | "\(.[0].project) \(length)")' "$work/messages.json"
  exit 0
fi
batch=
if [ "$count" -gt 0 ]; then
  batch=gm-$(date -u +%Y%m%dT%H%M%SZ).json
  jq -c --slurpfile p "$work/projects.json" '
    (map(.projects[]) | unique) as $used
    | {source: "gmail", fetched_at: (now | todate),
       projects: ($p[0] | map(select(.id as $i | $used | index($i))) | map({key: .id, value: {name, node, about}}) | from_entries),
       messages: .}
  ' "$work/messages.json" > "$MAILBOX/.$batch" && mv -f "$MAILBOX/.$batch" "$MAILBOX/$batch" || {
    set_status error "no se pudo escribir el lote"
    exit 1
  }
  chmod 600 "$MAILBOX/$batch"
  jq -r '.[].id' "$work/messages.json" >> "$STATE/gmail-seen"
  tail -n 20000 "$STATE/gmail-seen" > "$STATE/gmail-seen.tmp" && mv -f "$STATE/gmail-seen.tmp" "$STATE/gmail-seen"
fi
printf '%s\n' "$started" > "$STATE/gmail-cursor"
printf '%s\n' "$started" > "$STATE/gmail-last"
metric fetch true "$count" "$work/out.json"
set_status ok "$count correos nuevos de $(jq length "$STATE/gmail-accounts.json") buzones${batch:+ ($batch)}$([ "$dropped" -gt 0 ] && echo "; $dropped descartados")"
find "$MAILBOX" -name 'gm-*.json' -mtime +7 -exec rm -f {} + 2>/dev/null
find "$OFFICE/log/gmail" -name 'g-*.json' -mtime +14 -exec rm -f {} + 2>/dev/null
exit 0

"""#
}
