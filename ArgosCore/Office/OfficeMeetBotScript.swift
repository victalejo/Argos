//
//  OfficeMeetBotScript.swift
//  ArgosCore
//
//  `argos-office-meetbot`: el bot de reuniones de la oficina (Argos 3.0, fase 7b), con el usuario
//  de la oficina y sin Claude. Cada minuto mira las reuniones que van a empezar de los proyectos
//  con el bot activado (las deja `argos-office-meet` en `state/meet-upcoming.json` al listar), manda
//  el bot a la que empieza y sigue las que tiene hasta que acaban; entonces deja su transcripción en
//  `state/meetbot/done/` para que `argos-office-meet` saque de ella los próximos pasos. El bot es
//  un Vexa autoalojado en otro servidor, al que se llega por SSH con una clave cuyo comando forzado
//  es `argos-vexa-gate` (ver `OfficeMeetBotGate`): la oficina no tiene la clave del API de Vexa.
//
//  Un bot a la vez (Vexa no deja dos con la misma cuenta de Google): si dos reuniones se solapan,
//  entra a la primera. Si no lo admiten o falla, la reunión queda en `failed/` y su lectura vuelve a
//  ser la de las notas de Gemini. Sin `OFFICE_MEETBOT_HOST` no hace nada.
//

import Foundation

enum OfficeMeetBotScript {

    /// Súbela con CADA cambio de `source`.
    static let version = "argos-office-meetbot 1"
    static let installedRelativePath = ".config/argos/office/bin/argos-office-meetbot"
    /// Marcador de su línea de cron: no puede contener «# argos-office-meet» (el instalador busca
    /// los marcadores como texto y confundiría las dos líneas).
    static let cronMarker = "argos-office-bot"

    /// Script y su línea de cron: cada minuto.
    static var installCommand: String {
        OfficeReception.install(
            files: [(installedRelativePath, source, "700")],
            version: version,
            cron: "* * * * * sh \"$HOME/\(installedRelativePath)\" > /dev/null 2>&1",
            marker: cronMarker
        )
    }

    static let source: String = #"""
#!/bin/sh
# argos-office-meetbot 1
# Argos 3.0 (fase 7b): el bot de reuniones de la oficina (cron cada minuto; no llama a Claude).
#   argos-office-meetbot          una pasada: manda el bot a la reunion que empieza y sigue las suyas
#   argos-office-meetbot check    comprueba que llega a Vexa y lo dice
# Las reuniones que van a empezar las deja argos-office-meet (state/meet-upcoming.json); el bot es
# un Vexa en otro servidor, por SSH con una clave cuyo comando forzado es argos-vexa-gate. Al acabar
# una reunion deja su transcripcion en state/meetbot/done/ para argos-office-meet.
set -u
umask 077
export TZ=America/Bogota
OFFICE=${ARGOS_OFFICE_HOME:-$HOME/.config/argos/office}
[ -f "$OFFICE/office.env" ] && . "$OFFICE/office.env"
INBOX=${ARGOS_OFFICE_INBOX:-/srv/argos-office/inbox}
STATE=$OFFICE/state
BOT=$STATE/meetbot
HOST=${OFFICE_MEETBOT_HOST:-}
SSH=${OFFICE_MEETBOT_SSH:-ssh}
KEY=${OFFICE_MEETBOT_KEY:-$OFFICE/meetbot/id_ed25519}
KNOWN=${OFFICE_MEETBOT_KNOWN_HOSTS:-$OFFICE/meetbot/known_hosts}
LEAD=${OFFICE_MEETBOT_LEAD_MINUTES:-1}
LATE=${OFFICE_MEETBOT_LATE_MINUTES:-15}
OVERTIME=${OFFICE_MEETBOT_OVERTIME_MINUTES:-30}
GIVEUP=${OFFICE_MEETBOT_GIVEUP_HOURS:-6}
JOIN_TRIES=3
for v in "$LEAD" "$LATE" "$OVERTIME" "$GIVEUP"; do
  case $v in ''|*[!0-9]*) echo 'argos-office-meetbot: ajuste no numerico' >&2; exit 64 ;; esac
done
# Sin servidor del bot no hay nada que hacer (ni estado que publicar).
[ -n "$HOST" ] || { [ "${1:-}" = check ] && echo 'argos-office-meetbot: falta OFFICE_MEETBOT_HOST' >&2; exit 0; }
mkdir -p "$BOT/sent" "$BOT/done" "$BOT/failed" || exit 1
\#(OfficeStatusShell.functions)
find "$STATE" -maxdepth 1 -name 'meetbot.lock' -type d -mmin +30 -exec rmdir {} \; 2>/dev/null
mkdir "$STATE/meetbot.lock" 2>/dev/null || exit 0
work=
cleanup() { [ -n "$work" ] && rm -rf "$work"; rmdir "$STATE/meetbot.lock" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
work=$(mktemp -d "$STATE/meetbot.XXXXXX") || exit 1

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
limited() { if command -v timeout > /dev/null 2>&1; then timeout "$@"; else shift; "$@"; fi; }
hhmm() { date -d "@$1" '+%H:%M' 2>/dev/null || date -r "$1" '+%H:%M'; }
set_status() {
  jq -n --arg at "$(now_utc)" --arg state "$1" --arg message "$2" \
    '{at: $at, state: $state, message: $message}' > "$STATE/meetbot-status.tmp" \
    && mv -f "$STATE/meetbot-status.tmp" "$STATE/meetbot-status.json" && publish_status meetbot
}
# Una peticion a la puerta: deja el codigo HTTP en $code y el JSON en $work/gate.json.
gate() {
  code=
  limited 90 "$SSH" -i "$KEY" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
    -o UserKnownHostsFile="$KNOWN" -o ConnectTimeout=20 -o ServerAliveInterval=15 "$HOST" "$@" \
    > "$work/gate.out" 2> "$work/gate.err"
  code=$(head -n 1 "$work/gate.out" | sed -n 's/^ARGOS_VEXA \([0-9][0-9][0-9]\)$/\1/p')
  sed 1d "$work/gate.out" | head -c 8000000 > "$work/gate.json"
  [ -n "$code" ] && [ "$code" != 000 ]
}
gate_error() { printf '%s' "$(cat "$work/gate.err" "$work/gate.json" 2> /dev/null | head -c 200 | tr '\n' ' ')"; }

if [ "${1:-}" = check ]; then
  if gate health && [ "$code" = 200 ]; then echo 'argos-office-meetbot: Vexa responde'; exit 0; fi
  echo "argos-office-meetbot: no llega a Vexa (${code:-sin respuesta}): $(gate_error)" >&2
  exit 1
fi

now=$(date +%s)
problem=
# --- 1. Las reuniones con el bot: hasta que acaban (o se dan por perdidas) ---
for f in "$BOT"/sent/*.json; do
  [ -f "$f" ] || continue
  name=$(basename "$f" .json)
  id=$(jq -r '.meeting_id // empty' "$f" 2> /dev/null)
  end=$(jq -r '.end // 0' "$f" 2> /dev/null)
  meet=$(jq -r '.meet // empty' "$f" 2> /dev/null)
  case $id in ''|*[!0-9]*) mv -f "$f" "$BOT/failed/$name.json"; continue ;; esac
  case $end in ''|*[!0-9]*) end=$now ;; esac
  if gate meeting "$id" && [ "$code" = 200 ]; then
    status=$(jq -r '.status // ""' "$work/gate.json")
    case $status in
      completed)
        if [ "$(jq '.segments | length' "$work/gate.json" 2> /dev/null || echo 0)" -gt 0 ]; then
          jq -c --slurpfile m "$f" '{meta: $m[0], reason: .reason, segments: .segments}' "$work/gate.json" \
            > "$BOT/done/.$name.json" && mv -f "$BOT/done/.$name.json" "$BOT/done/$name.json" && rm -f "$f"
        else
          jq -c --arg at "$(now_utc)" '. + {failed_at: $at, reason: "sin transcripcion"}' "$f" > "$BOT/failed/$name.json" && rm -f "$f"
        fi ;;
      failed)
        jq -c --arg at "$(now_utc)" --slurpfile g "$work/gate.json" \
          '. + {failed_at: $at, reason: ($g[0].reason // "fallo"), stage: ($g[0].stage // null)}' "$f" \
          > "$BOT/failed/$name.json" && rm -f "$f" ;;
      *)
        # Sigue dentro: pasada la hora (y el margen), se le pide que salga una vez.
        if [ "$now" -gt $((end + OVERTIME * 60)) ] && [ "$(jq -r '.left // false' "$f")" != true ] && [ -n "$meet" ]; then
          gate leave "$meet" && jq -c '.left = true' "$f" > "$f.tmp" && mv -f "$f.tmp" "$f"
        fi ;;
    esac
  else
    [ "$code" = 404 ] && { jq -c '. + {reason: "Vexa no conoce la reunion"}' "$f" > "$BOT/failed/$name.json"; rm -f "$f"; continue; }
    problem="no llega a Vexa (${code:-sin respuesta}): $(gate_error)"
    if [ "$now" -gt $((end + GIVEUP * 3600)) ]; then
      jq -c '. + {reason: "sin respuesta de Vexa"}' "$f" > "$BOT/failed/$name.json" && rm -f "$f"
    fi
  fi
done

# --- 2. Mandar el bot a la reunion que empieza (uno a la vez) ---
live=$(ls "$BOT"/sent/*.json 2> /dev/null | wc -l | tr -d ' ')
next=
if [ "$live" -eq 0 ] && ! paused && [ -s "$STATE/meet-upcoming.json" ]; then
  ls "$BOT/sent" "$BOT/done" "$BOT/failed" 2> /dev/null | sed -n 's/\.json$//p' > "$work/known"
  touch "$STATE/meet-seen"
  jq -c --rawfile known "$work/known" --rawfile seen "$STATE/meet-seen" \
    --argjson now "$now" --argjson lead "$LEAD" --argjson late "$LATE" '
    ($known | split("\n") | map(select(length > 0)) | INDEX(.)) as $k
    | ($seen | split("\n") | map(select(length > 0)) | INDEX(.)) as $s
    | [.[]? | objects
       | select((.name | type) == "string" and (.name | test("^[A-Za-z0-9_]{5,200}$")))
       | select((.meet | type) == "string" and (.meet | test("^[a-z]{3}-[a-z]{4}-[a-z]{3}$")))
       | select((.start | type) == "number" and (.end | type) == "number")
       | select(($k[.name] | not) and ($s[.key // ""] | not))
       | select(.start - $lead * 60 <= $now and $now <= .start + $late * 60 and $now < .end)]
    | sort_by(.start, .name) | .[0] // empty
  ' "$STATE/meet-upcoming.json" > "$work/next.json" 2> /dev/null
  if [ -s "$work/next.json" ]; then
    name=$(jq -r '.name' "$work/next.json")
    meet=$(jq -r '.meet' "$work/next.json")
    title=$(jq -r '.title // ""' "$work/next.json")
    if gate join "$meet" && { [ "$code" = 201 ] || [ "$code" = 200 ]; }; then
      id=$(jq -r '.id // empty' "$work/gate.json")
      case $id in
        ''|*[!0-9]*) problem="Vexa no dio el id de la reunion «$title»" ;;
        *) jq -c --argjson id "$id" --arg at "$(now_utc)" '. + {meeting_id: $id, sent_at: $at}' "$work/next.json" \
             > "$BOT/sent/$name.json"
           rm -f "$BOT/tries-$name"
           live=1 ;;
      esac
    else
      case $code in
        429|403) problem="Vexa no deja mas bots ahora: se reintenta" ;;
        503) problem="Vexa no puede mandar el bot: $(jq -r '.detail // ""' "$work/gate.json" 2> /dev/null | head -c 200)" ;;
        *)
          tries=$(( $(cat "$BOT/tries-$name" 2> /dev/null || echo 0) + 1 ))
          echo "$tries" > "$BOT/tries-$name"
          problem="no se pudo mandar el bot a «$title» (${code:-sin respuesta}): $(gate_error)"
          if [ "$tries" -ge "$JOIN_TRIES" ]; then
            jq -c --arg r "$problem" '. + {reason: $r}' "$work/next.json" > "$BOT/failed/$name.json"
            rm -f "$BOT/tries-$name"
          fi ;;
      esac
    fi
  fi
fi

# Limpieza: transcripciones sin leer y fallos de hace mas de una semana.
find "$BOT/done" "$BOT/failed" -name '*.json' -mtime +7 -exec rm -f {} + 2> /dev/null
find "$BOT" -maxdepth 1 -name 'tries-*' -mtime +1 -exec rm -f {} + 2> /dev/null

if [ -n "$problem" ]; then
  set_status error "$problem"
elif paused; then
  set_status paused "en pausa: no entra a reuniones nuevas"
elif [ "$live" -gt 0 ]; then
  set_status ok "bot en $(jq -r '"«" + (.title // "") + "»"' "$BOT"/sent/*.json 2> /dev/null | head -n 1)"
else
  upcoming=$(jq -r --argjson now "$now" '[.[]? | objects | select((.start | type) == "number" and .start > $now)]
    | sort_by(.start) | .[0] // empty | "\(.start) \(.title // "" | gsub("[[:cntrl:]]"; " "))"' "$STATE/meet-upcoming.json" 2> /dev/null)
  if [ -n "$upcoming" ]; then
    set_status ok "listo; proxima: «${upcoming#* }» a las $(hhmm "${upcoming%% *}")"
  else
    set_status idle "listo; sin reuniones con bot a la vista"
  fi
fi
exit 0

"""#
}
