//
//  OfficeMeetBotGate.swift
//  ArgosCore
//
//  `argos-vexa-gate`: la puerta del bot de reuniones (Argos 3.0, fase 7b) en el servidor donde
//  corre Vexa (autoalojado, en loopback). La oficina no habla con el API de Vexa: entra por SSH
//  con una clave cuyo comando forzado es esta puerta (`restrict,command=…` en `authorized_keys`),
//  que solo deja mandar el bot a una reunión de Meet, ver una reunión del bot (estado y
//  transcripción), sacarlo y comprobar que Vexa responde. La clave del API de Vexa nunca sale de
//  ese servidor (`~/.config/argos/vexa/api-key`, 0600) y no va en la línea de comandos de `curl`.
//  El nombre del bot y el idioma de la transcripción los fija este servidor (`gate.env`), no la
//  oficina.
//
//  Salida: una primera línea `ARGOS_VEXA <código HTTP>` y, debajo, el JSON recortado.
//

import Foundation

enum OfficeMeetBotGate {

    /// Súbela con CADA cambio de `source`.
    static let version = "argos-vexa-gate 1"
    static let installedRelativePath = ".config/argos/vexa/argos-vexa-gate"

    /// La línea de `authorized_keys` del servidor de Vexa para la clave de la oficina: sin
    /// terminal, reenvíos ni agente, y siempre la puerta, pida lo que pida.
    static func authorizedKeysLine(publicKey: String) -> String {
        "restrict,command=\"sh $HOME/\(installedRelativePath)\" \(publicKey.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    /// Deja la puerta en el servidor de Vexa (sin cron: la llama `sshd`). No reinstala la misma versión.
    static var installCommand: String {
        [
            "set -u",
            "umask 077",
            "f=\"$HOME/\(installedRelativePath)\"",
            "mkdir -p \"${f%/*}\" || exit 1",
            "if ! grep -qs \(ShellQuoting.singleQuoted(version)) \"$f\"; then",
            "  cat > \"$f.tmp\" <<'ARGOS_VEXA_GATE' || exit 1",
            source + "ARGOS_VEXA_GATE",
            "  chmod 700 \"$f.tmp\" && mv -f \"$f.tmp\" \"$f\" || exit 1",
            "fi",
            "echo ARGOS_VEXA_GATE_INSTALLED",
        ].joined(separator: "\n")
    }

    static let source: String = #"""
#!/bin/sh
# argos-vexa-gate 1
# Argos 3.0 (fase 7b): la puerta del bot de reuniones en el servidor de Vexa. La oficina entra por
# SSH con una clave cuyo comando forzado es este script; lo que pide llega en SSH_ORIGINAL_COMMAND:
#   health            Vexa responde
#   join <codigo>     manda el bot a la reunion de Meet <codigo> (abc-defg-hij)
#   meeting <id>      estado y transcripcion de una reunion del bot (el id que dio join)
#   leave <codigo>    saca el bot de esa reunion
# Primera linea: ARGOS_VEXA <codigo HTTP>; debajo, el JSON recortado.
set -u
set -f
umask 077
CONF=${ARGOS_VEXA_HOME:-$HOME/.config/argos/vexa}
[ -f "$CONF/gate.env" ] && . "$CONF/gate.env"
API=${VEXA_API_URL:-http://127.0.0.1:18056}
BOT_NAME=${VEXA_BOT_NAME:-Argos}
LANGUAGE=${VEXA_LANGUAGE:-es}
CURL=${VEXA_CURL:-curl}

set -- ${SSH_ORIGINAL_COMMAND:-}
[ $# -ge 1 ] && [ $# -le 2 ] || { echo 'ARGOS_VEXA_REFUSED' >&2; exit 64; }
verb=$1
arg=${2:-}
code_ok() { printf '%s' "$arg" | grep -Eq '^[a-z]{3}-[a-z]{4}-[a-z]{3}$'; }
id_ok() { printf '%s' "$arg" | grep -Eq '^[1-9][0-9]{0,15}$'; }
case $verb in
  health) [ -z "$arg" ] ;;
  join|leave) code_ok ;;
  meeting) id_ok ;;
  *) false ;;
esac || { echo 'ARGOS_VEXA_REFUSED' >&2; exit 64; }
[ -s "$CONF/api-key" ] || { echo 'ARGOS_VEXA_NO_KEY' >&2; exit 78; }

work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
trap 'exit 1' INT TERM HUP
# La clave va en un archivo de cabeceras (curl -H @archivo): nunca en los argumentos (ps).
printf 'X-API-Key: %s\n' "$(head -n 1 "$CONF/api-key" | tr -d '\r\n')" > "$work/headers"
call() {
  "$CURL" -sS -m 40 -o "$work/body" -w '%{http_code}' -H @"$work/headers" "$@" 2> "$work/err"
}

case $verb in
  health)
    status=$(call "$API/health") ;;
  join)
    jq -n --arg code "$arg" --arg name "$BOT_NAME" --arg lang "$LANGUAGE" '
      {platform: "google_meet", native_meeting_id: $code, bot_name: $name, recording_enabled: false}
      + (if $lang == "" or $lang == "auto" then {} else {language: $lang} end)' > "$work/request"
    status=$(call -X POST -H 'Content-Type: application/json' --data-binary @"$work/request" "$API/bots") ;;
  meeting)
    status=$(call "$API/transcripts/by-id/$arg") ;;
  leave)
    status=$(call -X DELETE "$API/bots/google_meet/$arg") ;;
esac
case $status in [0-9][0-9][0-9]) ;; *) status=000 ;; esac
echo "ARGOS_VEXA $status"
# Solo lo que la oficina usa: ni registros del bot, ni datos de la sesion, ni palabras sueltas.
if [ "$verb" = meeting ] && [ "$status" = 200 ]; then
  jq -c '{id, status: (.status // ""),
          reason: (.completion_reason // .data.completion_reason // null),
          stage: (.failure_stage // .data.failure_stage // null),
          segments: [(.segments // [])[]? | objects | select(.completed != false) | select((.text | type) == "string")
                     | {speaker: (.speaker // "" | tostring | .[:80]), at: (.absolute_start_time // null | strings? // null),
                       text: (.text | .[:4000])}]}' \
    "$work/body" 2> /dev/null || echo '{}'
else
  jq -c '{id: (.id // .meeting_id // null), status: (.status // null), reason: (.completion_reason // null),
          detail: (.detail // null | if type == "string" then .[:300] elif . == null then null else tostring | .[:300] end)}' \
    "$work/body" 2> /dev/null || printf '{"detail": %s}\n' "$(cat "$work/err" "$work/body" 2> /dev/null | head -c 300 | jq -Rs .)"
fi
[ "$status" != 000 ]

"""#
}
