//
//  WorkScript.swift
//  ArgosCore
//
//  Script `argos-work` que Argos instala en cada servidor: guarda el log de trabajo de Argos
//  3.0 (un archivo por evento en `~/.config/argos/work/events/`), lo lista para las apps y lo
//  sincroniza con el central (`argos-hub`) por SSH con la clave propia del nodo. Las apps
//  leen y escriben el log de CUALQUIER servidor suyo: todos convergen a través del central.
//  Solo `/bin/sh`, `awk` y `ssh`: sin jq ni python. Las líneas se validan aquí (forma y
//  tamaño) y otra vez en la app (`WorkEvent.decode`) al leerlas.
//

import Foundation

enum WorkScript {

    /// Súbela con CADA cambio de `source`: `installCommand` no reinstala la misma versión.
    static let version = "argos-work 1"
    /// Ruta del script en el servidor, relativa a `$HOME`.
    static let installedRelativePath = ".config/argos/bin/argos-work"
    private static let path = "$HOME/\(installedRelativePath)"

    /// Instala el script si falta o es de otra versión (idempotente).
    static var installCommand: String {
        let q = ShellQuoting.singleQuoted(version)
        return ShellQuoting.posixShell(
            "f=\"\(path)\"; grep -qs \(q) \"$f\" && exit 0\n"
            + "mkdir -p \"${f%/*}\" || exit 1\n"
            + "cat > \"$f.tmp\" <<'ARGOS_WORK_SCRIPT'\n\(source)ARGOS_WORK_SCRIPT\n"
            + "chmod 700 \"$f.tmp\" && mv -f \"$f.tmp\" \"$f\"\n"
        )
    }

    /// Eventos por stdin (`appendLine`, uno por línea). No sincroniza: la app lanza `sync`
    /// aparte para no esperar al central.
    static var appendCommand: String { "sh \"\(path)\" append" }

    static func listCommand(cursor: Int, max: Int = 2000) -> String {
        "sh \"\(path)\" list \(Swift.max(0, cursor)) \(Swift.max(1, max))"
    }

    static var syncCommand: String { "sh \"\(path)\" sync" }
    static var statusCommand: String { "sh \"\(path)\" status" }

    /// Sección `work` del sondeo (cada pocos segundos): solo lee el estado y, si toca, lanza
    /// una sincronización en segundo plano. Sin el script instalado no imprime nada. Además
    /// dice si este servidor tiene la oficina (`ARGOS_OFFICE_HERE`, ver `OfficeReception`).
    static var pollCommand: String {
        "f=\"\(path)\"; if [ -f \"$f\" ]; then sh \"$f\" poll; fi; "
            + "if [ -f \"$HOME/\(OfficeFetchScript.installedRelativePath)\" ]; then echo ARGOS_OFFICE_HERE; fi"
    }
    static var hubKeyCommand: String { "sh \"\(path)\" hub-key" }

    /// Configura el central. La host key del central (`tipo base64`) va por stdin: la app la
    /// conoce ya verificada (TOFU), así que el nodo nunca confía a ciegas.
    static func hubSetCommand(host: String, port: Int, user: String) -> String {
        "sh \"\(path)\" hub-set \(ShellQuoting.singleQuoted(host)) \(port) \(ShellQuoting.singleQuoted(user))"
    }

    /// Línea de stdin para `append`.
    static func appendLine(_ event: WorkEvent) throws -> String {
        "\(event.relativePath) \(try event.encodedLine())"
    }

    static let source = #"""
#!/bin/sh
# argos-work 1
# Log de trabajo de Argos 3.0 en este servidor. Lo instala y reescribe Argos: no lo edites.
# Evento = una linea "<aaaa-mm>/<ulid> <json>"; un archivo por evento, nunca se reescribe.
#   argos-work append               eventos por stdin; los nuevos quedan tambien por subir
#   argos-work list <cursor> [max]  "E <seq> <ruta> <json>" por evento y ARGOS_WORK_CURSOR <seq> <epoca>
#   argos-work sync                 sube lo pendiente al central y baja lo nuevo
#   argos-work status               ARGOS_WORK_STATUS <eventos> <por-subir> <central 0|1> <ultimo-sync> <epoca>
# La epoca identifica este log: si se borra y se rehace, cambia y la app lo relee entero.
#   argos-work poll                 status y, si toca, sync en segundo plano
#   argos-work hub-key              crea la clave de este nodo si falta e imprime la publica
#   argos-work hub-set HOST PUERTO USUARIO   (stdin: "tipo clave" de la host key del central)
#     y programa "sync" cada 2 minutos en el crontab (linea "# argos-work-sync"; el resto no se toca)
set -u
set -f
umask 077
LC_ALL=C
export LC_ALL

W=$HOME/.config/argos/work
EV=$W/events
OUT=$W/outbox
HB=$W/hub
MAX_LINE=65536
MAX_PUSH=1048576
MAX_PULL=500
TAB=$(printf '\t')
tmp=
held_log=
held_sync=

cleanup() {
  [ -n "$tmp" ] && rm -f -- "$tmp" "$tmp".*
  [ -n "$held_log" ] && rmdir "$W/lock" 2>/dev/null
  [ -n "$held_sync" ] && rmdir "$W/sync-lock" 2>/dev/null
  return 0
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

fail() { code=$1; shift; printf 'argos-work: %s\n' "$*" >&2; exit "$code"; }

mkdir -p "$EV" "$OUT" "$HB" || fail 1 'no se pudo crear la carpeta del log'
[ -f "$W/v" ] || printf '1\n' > "$W/v"
[ -f "$W/index" ] || : > "$W/index"
if [ ! -s "$W/epoch" ]; then
  { date +%s; od -An -N8 -tx1 /dev/urandom 2>/dev/null; } | tr -cd '0-9a-f' | head -c 32 > "$W/epoch"
fi
epoch_here=$(tr -cd '0-9a-f' < "$W/epoch")

# Cerrojo entre procesos con mkdir (atomico). Uno de hace mas de 10 minutos se da por muerto.
# take <carpeta> <intentos>: 1 si sigue ocupado tras los intentos.
take() {
  n=0
  until mkdir "$1" 2>/dev/null; do
    if [ -n "$(find "$1" -prune -mmin +10 2>/dev/null)" ]; then rmdir "$1" 2>/dev/null; continue; fi
    n=$((n + 1))
    [ "$n" -lt "$2" ] || return 1
    sleep 1
  done
}
# El del log se toma solo para escribir o leer el indice, nunca durante la red.
lock_log() { take "$W/lock" 30 || fail 75 'el log esta ocupado'; held_log=1; }
unlock_log() { rmdir "$W/lock" 2>/dev/null; held_log=; }

last_seq() { cat "$W/seq" 2>/dev/null || awk 'END { print NR }' "$W/index"; }
stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
newtmp() {
  [ -n "$tmp" ] && rm -f -- "$tmp" "$tmp".*
  tmp=$(mktemp "$W/tmp.XXXXXX") || fail 1 'no se pudo crear un archivo temporal'
}

# 0 si la linea tiene la forma de un evento: ruta segura, una linea y tamano acotado.
valid() {
  v_path=${1%% *}
  v_json=${1#* }
  v_id=${v_path#*/}
  [ "$v_path" != "$1" ] && [ "${#1}" -le "$MAX_LINE" ] || return 1
  case $v_path in [0-9][0-9][0-9][0-9]-[01][0-9]/*) ;; *) return 1 ;; esac
  case $v_id in ''|*[!0-9A-HJKMNP-TV-Z]*) return 1 ;; esac
  [ "${#v_id}" -eq 26 ] || return 1
  case $v_json in '{'*'}') ;; *) return 1 ;; esac
  case $v_json in *"$TAB"*) return 1 ;; esac
  ! printf '%s' "$v_json" | grep -q '[[:cntrl:]]'
}

# Guarda una linea valida (con el cerrojo del log). 0 = nueva, 1 = ya estaba.
store() {
  s_path=${1%% *}
  s_file=$EV/$s_path.json
  [ -e "$s_file" ] && return 1
  mkdir -p "${s_file%/*}" && printf '%s\n' "${1#* }" > "$s_file.tmp" && mv -f "$s_file.tmp" "$s_file" \
    || fail 1 'no se pudo escribir el evento'
  seq=$((seq + 1))
  printf '%s\t%s\t%s\t%s\n' "$seq" "$s_path" "$2" "$now" >> "$W/index"
  printf '%s\n' "$seq" > "$W/seq"
  return 0
}

cmd_append() {
  [ $# -eq 0 ] || fail 64 'append no lleva argumentos'
  newtmp
  head -c "$((MAX_PUSH + 1))" > "$tmp"
  [ "$(wc -c < "$tmp")" -le "$MAX_PUSH" ] || fail 65 "mas de $MAX_PUSH bytes de una vez"
  lock_log
  seq=$(last_seq)
  now=$(stamp)
  new=0 dup=0 bad=0
  while IFS= read -r line || [ -n "$line" ]; do
    valid "$line" || { bad=$((bad + 1)); continue; }
    if store "$line" local; then
      o=${line%% *}
      printf '%s\n' "$line" > "$OUT/${o#*/}"
      new=$((new + 1))
    else
      dup=$((dup + 1))
    fi
  done < "$tmp"
  printf 'ARGOS_WORK_APPENDED %s %s %s\n' "$new" "$dup" "$bad"
}

cmd_list() {
  [ $# -ge 1 ] && [ $# -le 2 ] || fail 64 'uso: list <cursor> [max]'
  cur=$1
  max=${2:-2000}
  case $cur in ''|*[!0-9]*) fail 64 'cursor no valido' ;; esac
  case $max in ''|*[!0-9]*) fail 64 'max no valido' ;; esac
  { [ "$max" -ge 1 ] && [ "$max" -le 5000 ]; } || max=5000
  lock_log
  total=$(last_seq)
  if [ "$cur" -gt "$total" ]; then printf 'ARGOS_WORK_RESET %s\n' "$total"; return 0; fi
  awk -F '\t' -v c="$cur" -v m="$max" -v ev="$EV" -v ep="$epoch_here" '
    $1 + 0 > c + 0 {
      f = ev "/" $2 ".json"
      if ((getline line < f) > 0) print "E " $1 " " $2 " " line
      close(f)
      last = $1
      if (++n >= m) exit
    }
    END { print "ARGOS_WORK_CURSOR " (last == "" ? c : last) " " ep }' "$W/index"
}

# Configuracion del central: solo valores con caracteres seguros (el archivo no se ejecuta).
read_conf() {
  [ -f "$HB/conf" ] && [ -f "$HB/id_ed25519" ] && [ -f "$HB/known_hosts" ] || return 1
  h_host=$(sed -n 's/^host=//p' "$HB/conf" | head -n 1)
  h_port=$(sed -n 's/^port=//p' "$HB/conf" | head -n 1)
  h_user=$(sed -n 's/^user=//p' "$HB/conf" | head -n 1)
  case $h_host in ''|-*|*[!A-Za-z0-9.:_-]*) return 1 ;; esac
  case $h_port in ''|*[!0-9]*) return 1 ;; esac
  case $h_user in ''|-*|*[!A-Za-z0-9._-]*) return 1 ;; esac
  return 0
}

hub_in=/dev/null
hub() {
  if [ -n "${ARGOS_WORK_HUB_EXEC:-}" ]; then "$ARGOS_WORK_HUB_EXEC" "$@" < "$hub_in"; return; fi
  to=
  command -v timeout > /dev/null 2>&1 && to='timeout 120'
  $to ssh -i "$HB/id_ed25519" -o IdentitiesOnly=yes -o UserKnownHostsFile="$HB/known_hosts" \
    -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 \
    -p "$h_port" "$h_user@$h_host" "$@" < "$hub_in"
}

# Sube la bandeja de salida por tandas. Solo borra lo que el central confirmo.
push_outbox() {
  pushed=0
  while :; do
    newtmp
    ls -1 "$OUT" 2>/dev/null | head -n 1000 > "$tmp.names"
    [ -s "$tmp.names" ] || return 0
    : > "$tmp.batch"
    : > "$tmp.sent"
    while IFS= read -r o; do
      [ "$(wc -c < "$tmp.batch")" -lt "$((MAX_PUSH - MAX_LINE - 1))" ] || break
      cat "$OUT/$o" >> "$tmp.batch" && printf '%s\n' "$o" >> "$tmp.sent"
    done < "$tmp.names"
    hub_in=$tmp.batch
    out=$(hub push 2>&1)
    hub_in=/dev/null
    case $out in "ARGOS_HUB_PUSHED "*) ;; *) sync_fail "el central no acepto el envio: $out" ;; esac
    while IFS= read -r o; do rm -f -- "$OUT/$o"; done < "$tmp.sent"
    pushed=$((pushed + $(wc -l < "$tmp.sent")))
  done
}

# Baja lo nuevo del central. 0 = al dia; 2 = el central es otro o se vacio (otra epoca).
# El cursor se guarda como "<seq> <epoca del central>".
pull_hub() {
  cur= epoch=
  if [ -f "$HB/cursor" ]; then read -r cur epoch < "$HB/cursor" || true; fi
  case $cur in ''|*[!0-9]*) cur=0 ;; esac
  case $epoch in *[!0-9a-f]*) epoch= ;; esac
  while :; do
    newtmp
    hub pull "$cur" "$MAX_PULL" > "$tmp" 2>&1 || sync_fail "el central no responde: $(head -c 300 "$tmp")"
    if grep -q '^ARGOS_HUB_RESET ' "$tmp"; then return 2; fi
    reply=$(sed -n 's/^ARGOS_HUB_CURSOR \([0-9][0-9]*\) \([0-9a-f][0-9a-f]*\)$/\1 \2/p' "$tmp" | tail -n 1)
    [ -n "$reply" ] || sync_fail "respuesta inesperada del central: $(head -c 300 "$tmp")"
    last=${reply% *}
    their=${reply#* }
    if [ -n "$epoch" ] && [ "$their" != "$epoch" ]; then return 2; fi
    epoch=$their
    lock_log
    seq=$(last_seq)
    now=$(stamp)
    n=0
    while IFS= read -r l; do
      case $l in "E "*) ;; *) continue ;; esac
      n=$((n + 1))
      rest=${l#E }
      rest=${rest#* }
      valid "$rest" || continue
      store "$rest" hub && got=$((got + 1))
    done < "$tmp"
    unlock_log
    cur=$last
    printf '%s %s\n' "$cur" "$epoch" > "$HB/cursor"
    [ "$n" -ge "$MAX_PULL" ] || return 0
  done
}

# Tras un central nuevo o vaciado: todo lo local vuelve a la bandeja de salida.
requeue_all() {
  awk -F '\t' '{ print $2 }' "$W/index" | while IFS= read -r p; do
    [ -f "$EV/$p.json" ] && printf '%s %s\n' "$p" "$(cat "$EV/$p.json")" > "$OUT/${p#*/}"
  done
  rm -f "$HB/cursor"
}

# Anota el fallo (lo muestra la app) y termina.
sync_fail() {
  printf '%s\n' "$*" | head -n 1 | tr -d '\r' | head -c 300 > "$HB/last-error"
  fail 69 "$*"
}

cmd_sync() {
  [ $# -eq 0 ] || fail 64 'sync no lleva argumentos'
  read_conf || { echo ARGOS_WORK_NO_HUB; return 0; }
  take "$W/sync-lock" 1 || { echo ARGOS_WORK_SYNC_BUSY; return 0; }
  held_sync=1
  date +%s > "$HB/last-attempt"
  got=0
  push_outbox
  total=$pushed
  if ! pull_hub; then
    requeue_all
    push_outbox
    total=$((total + pushed))
    pull_hub || sync_fail 'el central sigue pidiendo reiniciar'
  fi
  rm -f "$HB/last-error"
  date +%s > "$HB/last-sync"
  printf 'ARGOS_WORK_SYNCED %s %s %s\n' "$total" "$got" "$cur"
}

cmd_status() {
  hubset=0
  read_conf && hubset=1
  done_at=$(cat "$HB/last-sync" 2>/dev/null)
  case $done_at in ''|*[!0-9]*) done_at=0 ;; esac
  printf 'ARGOS_WORK_STATUS %s %s %s %s %s\n' "$(last_seq)" "$(ls -1 "$OUT" 2>/dev/null | wc -l | tr -d ' ')" "$hubset" "$done_at" "$epoch_here"
  if [ -s "$HB/last-error" ]; then printf 'ARGOS_WORK_SYNC_ERROR %s\n' "$(cat "$HB/last-error")"; fi
}

# Para el sondeo de la app: barato. Lanza un sync en segundo plano si hace mas de un minuto
# del ultimo intento, o 5 s si hay algo por subir.
cmd_poll() {
  cmd_status
  [ "$hubset" = 1 ] || return 0
  la=$(cat "$HB/last-attempt" 2>/dev/null)
  case $la in ''|*[!0-9]*) la=0 ;; esac
  age=$(( $(date +%s) - la ))
  wait=60
  [ -n "$(ls -A "$OUT" 2>/dev/null)" ] && wait=5
  [ "$age" -ge "$wait" ] || return 0
  nohup sh "$0" sync < /dev/null > /dev/null 2>&1 &
}

cmd_hub_key() {
  k=$HB/id_ed25519
  if [ ! -f "$k" ]; then
    ssh-keygen -q -t ed25519 -N '' -C "argos-node:$(hostname 2>/dev/null | tr -cd 'A-Za-z0-9._-')" -f "$k" > /dev/null \
      || fail 1 'no se pudo crear la clave del nodo'
  fi
  cat "$k.pub"
}

# Sync periodico con cron para que el log baje aunque no haya ninguna app abierta. Solo
# escribe si "crontab -l" funciona o dice que no hay crontab, y conserva las demas lineas.
schedule_sync() {
  ct=${ARGOS_WORK_CRONTAB:-}
  if [ -z "$ct" ]; then
    [ -z "${ARGOS_WORK_HUB_EXEC:-}" ] || return 0
    command -v crontab > /dev/null 2>&1 || return 1
    ct=crontab
  fi
  cur=$("$ct" -l 2> "$HB/cron.err")
  if [ $? -ne 0 ]; then
    grep -qi 'no crontab' "$HB/cron.err" || return 1
    cur=
  fi
  rm -f "$HB/cron.err"
  case $cur in *'# argos-work-sync'*) return 0 ;; esac
  { [ -n "$cur" ] && printf '%s\n' "$cur"
    printf '%s\n' '*/2 * * * * sh "$HOME/.config/argos/bin/argos-work" sync > /dev/null 2>&1 # argos-work-sync'
  } | "$ct" - 2> /dev/null
}

cmd_hub_set() {
  [ $# -eq 3 ] || fail 64 'uso: hub-set HOST PUERTO USUARIO'
  case $1 in ''|-*|*[!A-Za-z0-9.:_-]*) fail 64 'host no valido' ;; esac
  case $2 in ''|*[!0-9]*) fail 64 'puerto no valido' ;; esac
  case $3 in ''|-*|*[!A-Za-z0-9._-]*) fail 64 'usuario no valido' ;; esac
  IFS=' ' read -r ktype kdata krest || true
  case ${ktype:-} in ssh-ed25519|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|ssh-rsa) ;; *) fail 64 'host key no valida' ;; esac
  case ${kdata:-} in ''|*[!A-Za-z0-9+/=]*) fail 64 'host key no valida' ;; esac
  [ -z "${krest:-}" ] || fail 64 'host key no valida'
  if [ "$2" = 22 ]; then hk=$1; else hk="[$1]:$2"; fi
  printf '%s %s %s\n' "$hk" "$ktype" "$kdata" > "$HB/known_hosts.tmp" && mv -f "$HB/known_hosts.tmp" "$HB/known_hosts" \
    && printf 'host=%s\nport=%s\nuser=%s\n' "$1" "$2" "$3" > "$HB/conf.tmp" && mv -f "$HB/conf.tmp" "$HB/conf" \
    || fail 1 'no se pudo guardar la configuracion del central'
  rm -f "$HB/cursor" "$HB/last-sync" "$HB/last-attempt" "$HB/last-error"
  if schedule_sync; then echo ARGOS_WORK_HUB_SET; else echo 'ARGOS_WORK_HUB_SET nocron'; fi
}

verb=${1:-}
[ $# -gt 0 ] && shift
case $verb in
  append) cmd_append "$@" ;;
  list) cmd_list "$@" ;;
  sync) cmd_sync "$@" ;;
  status) cmd_status "$@" ;;
  poll) cmd_poll "$@" ;;
  hub-key) cmd_hub_key "$@" ;;
  hub-set) cmd_hub_set "$@" ;;
  *) fail 64 'uso: argos-work append|list|sync|status|poll|hub-key|hub-set' ;;
esac

"""#
}
