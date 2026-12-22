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
    static let version = "argos-work 9"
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
# argos-work 9
# Log de trabajo de Argos 3.0 en este servidor. Lo instala y reescribe Argos: no lo edites.
# Incluye todo lo de argos-work 1, argos-work 2, argos-work 3, argos-work 4, argos-work 5,
# argos-work 6, argos-work 7 y argos-work 8: una app que instala una de esas versiones la da
# por instalada y no la pisa.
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
#   argos-work runs                 cuenta en el log lo que hicieron los encargos lanzados desde una
#     tarea (meta work_task/work_run): run.started (con el motor que arranco), run.finished y el
#     estado de la tarea; si la da
#     por hecha y es recurrente, crea la siguiente repeticion. Lo llaman sync y, sin central, poll
#     (como mucho una vez por minuto). Necesita python3; sin el, nada.
#   argos-work launch               lanza las ordenes firmadas (run.requested con "order" y "sig") de
#     los proyectos con plantilla aqui (work/launch/<proyecto>/<variante>/, la deja la app): verifica
#     la firma con openssl contra las claves de work/keys/ (las deja cada dispositivo por SSH, nunca
#     el central), que no caduco y que la plantilla es la firmada, y crea el encargo con el
#     despachador. Si no cuadra, run.finished "rejected" y la tarea bloqueada con el motivo. Lanza
#     tambien, a su hora, las repeticiones de las tareas de confianza (policy.set "trust.task",
#     firmada igual; policy.removed la quita): siempre el texto firmado. Y acepta y lanza las
#     propuestas de trabajo nuevas de un chat de confianza (policy.set "trust.source": chat por su
#     id, proyecto y plantilla firmados; el texto sale de la propuesta). Lo llaman sync (tras bajar
#     lo nuevo) y, sin central, poll. Necesita python3 y openssl. Una plantilla puede traer otros
#     motores (codex, opencode o muse: <motor>.launch.tpl, .meta.tpl y .send.tpl): van al encargo
#     como <motor>.launch.sh y <motor>.send.sh y el despachador elige al lanzar.
#   argos-work vault                anota en el log cada secreto que un agente pidio aqui y espera
#     aprobacion (vault.requested: nombre, accion, id de la peticion y el proyecto de la carpeta,
#     nunca el valor), una vez por peticion mientras siga pendiente; el central avisa al dueno.
#     Lo llaman sync y, sin central, poll (como mucho cada 30 s). Necesita python3.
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
held_runs=
held_launch=
held_vault=
TASKS=$HOME/.config/argos/tasks
VREQ=$HOME/.config/argos/vault/requests

# Con set -f no hay comodines: los temporales derivados se nombran uno a uno.
rmtmp() {
  [ -n "$tmp" ] && rm -f -- "$tmp" "$tmp.names" "$tmp.batch" "$tmp.sent"
  return 0
}

cleanup() {
  rmtmp
  [ -n "$held_log" ] && rmdir "$W/lock" 2>/dev/null
  [ -n "$held_sync" ] && rmdir "$W/sync-lock" 2>/dev/null
  [ -n "$held_runs" ] && rmdir "$W/runs-lock" 2>/dev/null
  [ -n "$held_launch" ] && rmdir "$W/launch-lock" 2>/dev/null
  [ -n "$held_vault" ] && rmdir "$W/vault-lock" 2>/dev/null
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
  rmtmp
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
  # Temporales de mas de un dia: los que dejaban sin borrar argos-work 1 a 5.
  find "$W/." ! -name . -prune -type f -name 'tmp.*' -mtime +0 -exec rm -f -- {} + 2>/dev/null || true
  got=0
  sh "$0" runs > /dev/null 2>&1 || true
  sh "$0" vault > /dev/null 2>&1 || true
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
  # Ordenes recien bajadas: se lanzan ya y lo que escriban sube en esta misma pasada.
  if [ -d "$W/launch" ]; then
    sh "$0" launch > /dev/null 2>&1 || true
    push_outbox
    total=$((total + pushed))
  fi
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
  if [ "$hubset" != 1 ]; then
    if runs_due || launch_due || vault_due; then
      nohup sh -c 'sh "$1" runs; sh "$1" launch; sh "$1" vault' argos-work "$0" < /dev/null > /dev/null 2>&1 &
    fi
    return 0
  fi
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

# Sin central, el sondeo concilia las ejecuciones como mucho una vez por minuto.
runs_due() {
  [ -d "$TASKS" ] || return 1
  ra=$(cat "$W/runs/last-attempt" 2>/dev/null)
  case $ra in ''|*[!0-9]*) ra=0 ;; esac
  [ $(( $(date +%s) - ra )) -ge 60 ]
}

# Sin central, el sondeo mira las ordenes como mucho cada 30 s (si hay alguna plantilla).
launch_due() {
  [ -d "$W/launch" ] || return 1
  la=$(cat "$W/launch/last-attempt" 2>/dev/null)
  case $la in ''|*[!0-9]*) la=0 ;; esac
  [ $(( $(date +%s) - la )) -ge 30 ]
}

# Sin central, el sondeo mira las peticiones de secretos como mucho cada 30 s.
vault_due() {
  [ -d "$VREQ" ] || return 1
  va=$(cat "$W/vault/last-attempt" 2>/dev/null)
  case $va in ''|*[!0-9]*) va=0 ;; esac
  [ $(( $(date +%s) - va )) -ge 30 ]
}

# Ejecuciones de tareas (Argos 3.0, fase 3). El despachador de encargos de la 2.x no se toca
# (lo reinstalan versiones publicadas): aqui se leen sus archivos (state, reason, finished,
# review.json) y el ultimo mensaje del agente, y se escribe en el log lo que cambio desde la
# ultima vez (runs/state.json). Un encargo "done" aun puede estar haciendo commit, pasando el
# revisor o subiendo: se espera a que acabe (con plazo). La tarea pasa a hecha solo si el agente
# dice que esta completa y, si se pidio subir, se subio (o no habia nada que subir); si no, a
# "review". Una tarea que el usuario cambio a mano (hecha, descartada...) no se toca. Al darla
# por hecha, si es recurrente, se crea la siguiente repeticion (como hace la app).
cmd_runs() {
  [ $# -eq 0 ] || fail 64 'runs no lleva argumentos'
  [ -d "$TASKS" ] || return 0
  mkdir -p "$W/runs" || return 0
  take "$W/runs-lock" 1 || return 0
  held_runs=1
  date +%s > "$W/runs/last-attempt"
  command -v python3 > /dev/null 2>&1 || return 0
  newtmp
  to=
  command -v timeout > /dev/null 2>&1 && to='timeout 120'
  if ! $to python3 -I - "$TASKS" "$W" "$HOME" > "$tmp" 2> "$W/runs/last-error" <<'ARGOS_WORK_RUNS'
import glob, hashlib, json, os, re, subprocess, sys, time

T, W, HOME = sys.argv[1], sys.argv[2], sys.argv[3]
NOW = time.time()
ULID = re.compile(r'^[0-9A-HJKMNP-TV-Z]{26}$')
ENC = re.compile(r'^[0-9a-z]{6,32}$')
ENGINE = re.compile(r'^[a-z][a-z0-9-]{0,31}$')
AGENT = re.compile(r'^[0-9a-z-]{8,64}$')
B32 = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'
GRACE_COMMIT = int(os.environ.get('ARGOS_WORK_RUNS_GRACE', '90'))
GRACE_PUSH = int(os.environ.get('ARGOS_WORK_RUNS_PUSH_GRACE', '1800'))
SUMMARY_MAX = 6000
TAIL = 4 * 1024 * 1024

\#(WorkScriptPython.recurrence)
\#(WorkScriptPython.fold)


def read(d, name, limit=256):
    try:
        with open(os.path.join(d, name), 'rb') as f:
            return f.read(limit).decode('utf-8', 'replace').strip()
    except OSError:
        return ''


def meta_of(d):
    out = {}
    for line in read(d, 'meta', 16384).splitlines():
        k, sep, v = line.partition('=')
        if sep and k not in out:
            out[k] = v.strip()
    return out


def clean(text):
    text = text.replace('\r\n', '\n').replace('\r', '\n')
    return ''.join(c for c in text if c in '\n\t' or (ord(c) >= 32 and ord(c) != 127)).strip()


# Ultimo mensaje del agente del encargo (el `result` de su stream-json).
def last_result(agent):
    if not AGENT.match(agent or ''):
        return None
    path = os.path.join(HOME, '.config/argos/agents', agent, 'out.ndjson')
    try:
        with open(path, 'rb') as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - TAIL))
            data = f.read().decode('utf-8', 'replace')
    except OSError:
        return None
    for line in reversed(data.splitlines()):
        if '"result"' not in line:
            continue
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        if isinstance(obj, dict) and obj.get('type') == 'result' and isinstance(obj.get('result'), str):
            return obj['result']
    return None


def section(text, title):
    m = re.search(r'(?im)^#{1,3}[ \t]*' + title + r'[ \t]*:?[ \t]*$', text)
    if not m:
        return None
    rest = text[m.end():]
    nxt = re.search(r'(?m)^#{1,3}[ \t]+\S', rest)
    return rest[:nxt.start()] if nxt else rest


def summary_and_verdict(result):
    if not result:
        return None, None
    text = clean(result)
    body = section(text, 'Resumen')
    summary = clean(body) if body is not None else clean(text[-1500:])
    if len(summary) > SUMMARY_MAX:
        summary = summary[:SUMMARY_MAX - 1] + '\u2026'
    verdict = None
    state = section(text, 'Estado')
    if state is not None:
        first = next((l for l in state.splitlines() if l.strip()), '').split()
        word = re.sub(r'[^a-z]', '', first[0].lower()) if first else ''
        if word == 'completa':
            verdict = 'complete'
        elif word == 'dudas':
            verdict = 'doubts'
    return summary or None, verdict


# Sin nada que subir: worktree limpio y su rama sin commits fuera de origin/main.
def no_changes(d):
    if not d or not os.path.isdir(d):
        return False
    try:
        dirty = subprocess.run(['git', '-C', d, 'status', '--porcelain'], stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL, timeout=20)
        ahead = subprocess.run(['git', '-C', d, 'rev-list', '--count', 'origin/main..HEAD'], stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL, timeout=20)
    except (OSError, subprocess.SubprocessError):
        return False
    return dirty.returncode == 0 and not dirty.stdout.strip() and ahead.returncode == 0 and ahead.stdout.strip() == b'0'


def ulid(ms):
    t, x = '', ms
    for _ in range(10):
        t, x = B32[x % 32] + t, x // 32
    r, s = int.from_bytes(os.urandom(10), 'big'), ''
    for _ in range(16):
        s, r = B32[r % 32] + s, r // 32
    return t + s


# Tareas del log local plegadas (estado y lo que copia la siguiente repeticion); se lee una vez.
_folded = None


def folded():
    global _folded
    if _folded is None:
        _folded = fold_tasks(W)
    return _folded


def task_state(task):
    t = folded().get(task)
    return t['state'] if t else None


state_path = os.path.join(W, 'runs', 'state.json')
try:
    with open(state_path) as f:
        reported = json.load(f)
    if not isinstance(reported, dict):
        reported = {}
except (OSError, ValueError):
    reported = {}

clock = [int(NOW * 1000)]
lines, updated, alive = [], {}, set()


def emit(task, kind, data):
    clock[0] += 1
    ms = clock[0]
    sec = ms // 1000
    ts = time.strftime('%Y-%m-%dT%H:%M:%S', time.gmtime(sec)) + '.%03dZ' % (ms % 1000)
    eid = ulid(ms)
    ev = {'v': 1, 'id': eid, 'ts': ts, 'task': task, 'kind': kind,
          'by': {'kind': 'worker', 'id': 'argos-work'}, 'data': data}
    lines.append(time.strftime('%Y-%m', time.gmtime(sec)) + '/' + eid + ' '
                 + json.dumps(ev, ensure_ascii=False, separators=(',', ':')))


def set_task(task, target, allowed):
    current = task_state(task)
    if (current is None or current in allowed) and current != target:
        emit(task, 'task.updated', {'state': target})
        return True
    return False


# Al dar por hecha una recurrente, la siguiente repeticion (como WorkTaskActions.setState).
def repeat(task):
    t = folded().get(task)
    if not t or not t['created'] or not t['title'] or t['recurrence'] is None:
        return
    nxt = next_after(t['recurrence'], NOW)
    if nxt is None:
        return
    rv = recurrence_value(t['recurrence'])
    data = {'title': t['title'].strip(), 'state': 'pending', 'assignee': t['assignee']}
    notes = t['notes'].strip()
    if notes:
        data['notes'] = notes[:20000]
    if t['project']:
        data['project'] = t['project']
    if t['priority']:
        data['priority'] = t['priority']
    data['due'] = {'day': nxt[0], 'tz': rv['tz'], 'time': rv['time']}
    data['recurrence'] = rv
    data['source'] = {'kind': 'recurrence', 'ref': task}
    emit(ulid(clock[0] + 1), 'task.created', data)


for meta_path in sorted(glob.glob(os.path.join(T, '*', '[0-9]*-*', 'meta'))):
    d = os.path.dirname(meta_path)
    meta = meta_of(d)
    task, run = meta.get('work_task', ''), meta.get('work_run', '')
    enc = os.path.basename(d).partition('-')[2]
    if not ULID.match(task) or not ULID.match(run) or not ENC.match(enc):
        continue
    alive.add(run)
    state, reason = read(d, 'state', 32), read(d, 'reason', 64)
    started, finished = read(d, 'started', 16), read(d, 'finished', 16)
    base = {'run': run, 'encargo': enc}
    engine = meta.get('engine') or 'claude'
    if not ENGINE.match(engine):
        engine = 'claude'
    branch = meta.get('branch', '')
    if branch and len(branch) <= 200:
        base['branch'] = branch
    prev = reported.get(run, '')
    if state == 'running':
        sig = 'running:' + started
        if prev != sig:
            emit(task, 'run.started', dict(base, engine=engine))
            set_task(task, 'running', ('review',))
            updated[run] = sig
        continue
    if state not in ('done', 'failed', 'paused', 'cancelled'):
        continue
    wants_push = meta.get('review_push') == '1' or meta.get('push') == '1'
    pushed, changes = False, True
    age = NOW - int(finished) if finished.isdigit() else 10 ** 9
    if state == 'done':
        if reason == 'reviewing':
            continue
        if wants_push:
            if os.path.exists(os.path.join(d, 'pushed_anyway')):
                pushed = True
            elif os.path.exists(os.path.join(d, 'review.json')):
                pushed = reason == ''
            elif reason in ('commit', 'check', 'push'):
                pass
            elif reason == '' and no_changes(meta.get('dir', '')):
                changes = False
            elif age < GRACE_PUSH:
                continue
        elif age < GRACE_COMMIT and reason != 'commit':
            continue
    sig = 'finished:%s:%s:%s:%s:%s' % (state, reason, pushed, changes, finished)
    if prev == sig:
        continue
    if not prev:
        emit(task, 'run.started', dict(base, engine=engine))
    summary, verdict = summary_and_verdict(last_result(meta.get('agent', '')))
    data = dict(base, state=state, pushed=pushed)
    if reason and reason != 'pushing':
        data['reason'] = reason[:120]
    if summary:
        data['summary'] = summary
    if verdict:
        data['verdict'] = verdict
    if not changes:
        data['changes'] = False
    emit(task, 'run.finished', data)
    if state == 'done' and verdict == 'complete' and (not wants_push or pushed or not changes):
        target = 'done'
    elif state == 'cancelled':
        target = 'pending'
    else:
        target = 'review'
    if set_task(task, target, ('running', 'review')) and target == 'done':
        repeat(task)
    updated[run] = sig

fresh = {k: v for k, v in reported.items() if k in alive}
fresh.update(updated)
with open(state_path + '.new', 'w') as f:
    json.dump(fresh, f)
sys.stdout.write(''.join(line + '\n' for line in lines))
ARGOS_WORK_RUNS
  then
    rm -f "$W/runs/state.json.new"
    return 0
  fi
  if [ -s "$tmp" ]; then
    sh "$0" append < "$tmp" | grep -q '^ARGOS_WORK_APPENDED ' || return 0
  fi
  mv -f "$W/runs/state.json.new" "$W/runs/state.json"
  rm -f "$W/runs/last-error"
}

# Ordenes firmadas (Argos 3.0, fase 3): ver la cabecera. Recorre el indice desde su cursor
# (launch/state.json) y guarda las ordenes aun por lanzar; una marca por orden lanzada
# (launch/launched/<run>) evita lanzarla dos veces aunque se pierda el estado.
cmd_launch() {
  [ $# -eq 0 ] || fail 64 'launch no lleva argumentos'
  [ -d "$W/launch" ] || return 0
  take "$W/launch-lock" 1 || return 0
  held_launch=1
  date +%s > "$W/launch/last-attempt"
  command -v python3 > /dev/null 2>&1 || { echo 'falta python3' > "$W/launch/last-error"; return 0; }
  command -v openssl > /dev/null 2>&1 || { echo 'falta openssl' > "$W/launch/last-error"; return 0; }
  newtmp
  to=
  command -v timeout > /dev/null 2>&1 && to='timeout 180'
  if ! $to python3 -I - "$W" "$TASKS" "$epoch_here" > "$tmp" 2> "$W/launch/last-error" <<'ARGOS_WORK_LAUNCH'
import base64, calendar, glob, hashlib, json, os, re, subprocess, sys, tempfile, time, uuid

W, T, EPOCH = sys.argv[1], sys.argv[2], sys.argv[3]
L = os.path.join(W, 'launch')
NOW = time.time()
SENTINEL = '\#(ClaudeScheduleScripts.sentinelAgentID)'
ULID = re.compile(r'^[0-9A-HJKMNP-TV-Z]{26}$')
ENGINE = re.compile(r'^[a-z][a-z0-9-]{0,31}$')
UUIDRE = re.compile(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
KEY = re.compile(r'^[0-9a-f]{16}$')
VARIANT = re.compile(r'^[0-9a-f]{12}$')
PROJ = re.compile(r'^[A-Za-z0-9_-]{1,128}$')
SIG = re.compile(r'^p256:([0-9a-f]{16}):([A-Za-z0-9+/=]{16,400})$')
B32 = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'
MAX_PROMPT = 12 * 1024
TEMPLATES = ('launch.tpl', 'meta.tpl', 'send.tpl', 'task.tpl')
# Otros motores de la plantilla, en este orden; cada uno con lanzador, meta y entrega.
OTHER_ENGINES = ('codex', 'opencode', 'muse')
ENGINE_TEMPLATES = ('launch.tpl', 'meta.tpl', 'send.tpl')
HEX64 = re.compile(r'^[0-9a-f]{64}$')
LATE = 12 * 3600
SOURCE_KINDS = ('whatsapp',)

\#(WorkScriptPython.recurrence)
\#(WorkScriptPython.fold)
\#(WorkScriptPython.prompt)


def load(path, limit=70000):
    try:
        with open(path, 'rb') as f:
            return json.loads(f.read(limit).decode('utf-8'))
    except (OSError, ValueError):
        return None


def iso(text):
    try:
        return calendar.timegm(time.strptime(text, '%Y-%m-%dT%H:%M:%SZ'))
    except (TypeError, ValueError):
        return None


def ulid(ms):
    t, x = '', ms
    for _ in range(10):
        t, x = B32[x % 32] + t, x // 32
    r, s = int.from_bytes(os.urandom(10), 'big'), ''
    for _ in range(16):
        s, r = B32[r % 32] + s, r // 32
    return t + s


def ts_epoch(ts):
    m = re.match(r'^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(\.\d{1,3})?Z$', str(ts))
    try:
        return calendar.timegm(time.strptime(m.group(1), '%Y-%m-%dT%H:%M:%S')) + float(m.group(2) or 0) if m else None
    except ValueError:
        return None


state = load(os.path.join(L, 'state.json')) or {}
# Sin `offers`: estado de argos-work 3 o 4 (sin politicas o sin chats); se relee el indice entero.
if not isinstance(state, dict) or state.get('epoch') != EPOCH or not isinstance(state.get('offers'), dict):
    state = {}
cursor = state.get('cursor') if isinstance(state.get('cursor'), int) else 0
pending = state.get('pending') if isinstance(state.get('pending'), dict) else {}
closed = state.get('closed') if isinstance(state.get('closed'), list) else []
tasks = state.get('tasks') if isinstance(state.get('tasks'), dict) else {}
policies = state.get('policies') if isinstance(state.get('policies'), dict) else {}
removed = state.get('removed') if isinstance(state.get('removed'), list) else []
watch = state.get('watch') if isinstance(state.get('watch'), list) else []
folded_at = state.get('folded') if isinstance(state.get('folded'), int) else -1
offers = state.get('offers') if isinstance(state.get('offers'), dict) else {}
shut = state.get('shut') if isinstance(state.get('shut'), list) else []
closed_set, removed_set, shut_set = set(closed), set(removed), set(shut)

# Lo nuevo del indice ("seq<TAB>ruta<TAB>origen<TAB>hora"), en orden de llegada.
try:
    with open(os.path.join(W, 'index'), 'rb') as f:
        index = f.read().decode('utf-8', 'replace').split('\n')
except OSError:
    index = []
for line in index:
    parts = line.split('\t')
    if len(parts) < 2 or not parts[0].isdigit():
        continue
    seq, path = int(parts[0]), parts[1]
    if seq <= cursor:
        continue
    if not re.match(r'^\d{4}-\d\d/[0-9A-HJKMNP-TV-Z]{26}$', path):
        cursor = seq
        continue
    ev = load(os.path.join(W, 'events', path + '.json'))
    cursor = seq
    if not isinstance(ev, dict) or not isinstance(ev.get('task'), str):
        continue
    kind, task = ev.get('kind'), ev['task']
    data = ev.get('data') if isinstance(ev.get('data'), dict) else {}
    run = data.get('run') if isinstance(data.get('run'), str) else ''
    if kind in ('task.created', 'task.updated') and isinstance(data.get('state'), str):
        key = [ts_key(ev.get('ts', '')), str(ev.get('id', ''))]
        old = tasks.get(task)
        if not isinstance(old, list) or len(old) != 3 or key > old[:2]:
            tasks[task] = key + [data['state']]
    elif kind in ('run.started', 'run.finished') and ULID.match(run):
        if run not in closed_set:
            closed_set.add(run)
            closed.append(run)
        pending.pop(run, None)
    elif kind == 'run.requested' and ULID.match(run) and isinstance(data.get('order'), str):
        if run not in closed_set:
            pending[run] = path
    elif kind == 'policy.set' and ULID.match(str(data.get('policy', ''))) and isinstance(data.get('body'), str):
        policies[data['policy']] = path
    elif kind == 'policy.removed' and ULID.match(str(data.get('policy', ''))):
        if data['policy'] not in removed_set:
            removed_set.add(data['policy'])
            removed.append(data['policy'])
    elif kind == 'proposal.created' and ULID.match(task) and task not in shut_set:
        src = data.get('source') if isinstance(data.get('source'), dict) else {}
        at = ts_epoch(ev.get('ts'))
        if src.get('kind') in SOURCE_KINDS and isinstance(src.get('chat_id'), str) and at is not None:
            offers.setdefault(task, [path, at])
    elif kind in ('proposal.accepted', 'proposal.rejected', 'proposal.resolved', 'proposal.merged'):
        offers.pop(task, None)
        if task not in shut_set:
            shut_set.add(task)
            shut.append(task)

clock = [int(NOW * 1000)]
lines = []


def emit(task, kind, data):
    clock[0] += 1
    ms = clock[0]
    sec = ms // 1000
    ts = time.strftime('%Y-%m-%dT%H:%M:%S', time.gmtime(sec)) + '.%03dZ' % (ms % 1000)
    eid = ulid(ms)
    ev = {'v': 1, 'id': eid, 'ts': ts, 'task': task, 'kind': kind,
          'by': {'kind': 'worker', 'id': 'argos-work'}, 'data': data}
    lines.append(time.strftime('%Y-%m', time.gmtime(sec)) + '/' + eid + ' '
                 + json.dumps(ev, ensure_ascii=False, separators=(',', ':')))


def task_state(task):
    entry = tasks.get(task)
    return entry[2] if isinstance(entry, list) and len(entry) == 3 else None


def reject(task, run, reason):
    emit(task, 'run.finished', {'run': run, 'state': 'rejected', 'reason': reason})
    if task_state(task) not in ('done', 'dropped', 'running'):
        emit(task, 'task.updated', {'state': 'blocked', 'blocked_reason': 'argos:' + reason})


def verified(payload, key, signature):
    pem = os.path.join(W, 'keys', key + '.pem')
    with tempfile.TemporaryDirectory(dir=L) as d:
        with open(os.path.join(d, 'p'), 'wb') as f:
            f.write(payload)
        with open(os.path.join(d, 's'), 'wb') as f:
            f.write(signature)
        try:
            r = subprocess.run(['openssl', 'dgst', '-sha256', '-verify', pem, '-signature', os.path.join(d, 's'),
                                os.path.join(d, 'p')], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=20)
        except (OSError, subprocess.SubprocessError):
            return False
    return r.returncode == 0 and b'Verified OK' in r.stdout


def clean_line(text, limit):
    text = ''.join(c if ord(c) >= 32 and ord(c) != 127 else ' ' for c in text)
    return ' '.join(text.split())[:limit]


# Lanzador y entrega de un motor con su meta: Codex recibe ademas el texto en base64.
def engine_scripts(meta_tpl, launch_tpl, send_tpl, sub, title, prompt):
    meta = json.loads(sub(meta_tpl))
    if not isinstance(meta, dict):
        raise ValueError('meta.tpl')
    meta['title'] = title
    meta_b64 = base64.b64encode(json.dumps(meta, ensure_ascii=False, separators=(',', ':')).encode()).decode()
    launch = "ARGOS_META_B64='%s'\n" % meta_b64 + sub(launch_tpl)
    msg = {'type': 'user', 'message': {'role': 'user', 'content': prompt}}
    if meta.get('engine') == 'codex':
        msg['argos_b64'] = base64.b64encode(prompt.encode('utf-8')).decode()
    line = json.dumps(msg, ensure_ascii=False, separators=(',', ':'))
    send = sub(send_tpl).replace('@@LINE_B64@@', base64.b64encode((line + '\n').encode()).decode())
    return launch, send


def spawn(vdir, tpl, key, task, run, order):
    enc = os.urandom(6).hex()
    aid = str(uuid.uuid4())
    now = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(NOW))
    title = clean_line(order['title'], 200) or 'Tarea'

    def sub(text):
        return (text.replace('@@RUN@@', enc).replace('@@NOW@@', now).replace(SENTINEL, aid)
                .replace('@@TASK@@', task).replace('@@WRUN@@', run))

    launch, send = engine_scripts(tpl['meta.tpl'], tpl['launch.tpl'], tpl['send.tpl'], sub, title, order['prompt'])
    files = [('launch.sh', launch), ('send.sh', send)]
    for e in OTHER_ENGINES:
        if e + '.launch.tpl' in tpl:
            l, s = engine_scripts(tpl[e + '.meta.tpl'], tpl[e + '.launch.tpl'], tpl[e + '.send.tpl'], sub, title,
                                  order['prompt'])
            files += [(e + '.launch.sh', l), (e + '.send.sh', s)]
    out = []
    for l in sub(tpl['task.tpl']).split('\n'):
        if l == 'title=@@TITLE@@':
            l = 'title=' + title
        elif l == 'review_push=1' and order['push'] is not True:
            continue
        out.append(l)
    inc = os.path.join(T, 'incoming')
    os.makedirs(inc, exist_ok=True)
    for name, content in files + [('prompt', order['prompt']), ('meta', '\n'.join(out))]:
        with open(os.path.join(inc, enc + '.' + name), 'w', encoding='utf-8') as f:
            f.write(content)
    subprocess.run(['sh', os.path.join(T, 'dispatch.sh'), 'enqueue', key, enc], stdin=subprocess.DEVNULL,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
    return enc if glob.glob(os.path.join(T, key, '[0-9]*-' + enc)) else None


# Motor de las plantillas base (el del meta del agente; sin el, Claude).
def template_engine(tpl):
    try:
        meta = json.loads(tpl['meta.tpl'])
    except (KeyError, ValueError):
        return 'claude'
    engine = meta.get('engine') if isinstance(meta, dict) else None
    return engine if isinstance(engine, str) and ENGINE.match(engine) else 'claude'


# Plantillas de una variante del proyecto: (carpeta, plantillas, config) o el motivo del rechazo.
def template(project, variant):
    vdir = os.path.join(L, project, variant)
    tpl = {}
    names = TEMPLATES + tuple(e + '.' + n for e in OTHER_ENGINES for n in ENGINE_TEMPLATES)
    for name in names:
        try:
            with open(os.path.join(vdir, name), 'rb') as f:
                tpl[name] = f.read().decode('utf-8')
        except (OSError, UnicodeDecodeError):
            pass
    conf = {}
    try:
        with open(os.path.join(vdir, 'config'), encoding='utf-8') as f:
            for l in f:
                k, sep, v = l.strip().partition('=')
                if sep and k not in conf:
                    conf[k] = v
    except (OSError, UnicodeDecodeError):
        pass
    parts = list(TEMPLATES)
    for e in OTHER_ENGINES:
        mine = [e + '.' + n for n in ENGINE_TEMPLATES]
        found = [n for n in mine if n in tpl]
        if found and len(found) != len(mine):
            return 'no-template'
        parts += found
    if any(n not in tpl for n in TEMPLATES) or not PROJ.match(conf.get('key', '')):
        return 'no-template'
    digest = hashlib.sha256(b'\0'.join(tpl[n].encode('utf-8') for n in parts)).hexdigest()[:12]
    if digest != variant:
        return 'template-changed'
    return vdir, tpl, conf


os.makedirs(os.path.join(L, 'launched'), exist_ok=True)
for run in sorted(pending):
    path = pending[run]
    ev = load(os.path.join(W, 'events', str(path) + '.json'))
    if not isinstance(ev, dict) or not isinstance(ev.get('task'), str) or run in closed_set:
        pending.pop(run)
        continue
    task = ev['task']
    if task_state(task) in ('done', 'dropped') or os.path.exists(os.path.join(L, 'launched', run)):
        pending.pop(run)
        continue
    data = ev.get('data') if isinstance(ev.get('data'), dict) else {}
    try:
        raw = base64.b64decode(data.get('order', ''), validate=True)
        order = json.loads(raw.decode('utf-8')) if len(raw) <= 49152 else None
    except (ValueError, UnicodeDecodeError):
        order = None
    project = order.get('project') if isinstance(order, dict) else None
    if not isinstance(project, str) or not UUIDRE.match(project) or not os.path.isdir(os.path.join(L, project)):
        pending.pop(run)
        continue
    # De un proyecto de este nodo: desde aqui, o se lanza o se dice por que no.
    m = SIG.match(ev.get('sig') if isinstance(ev.get('sig'), str) else '')
    if not m:
        reject(task, run, 'unsigned')
        pending.pop(run)
        continue
    key = m.group(1)
    if not os.path.isfile(os.path.join(W, 'keys', key + '.pem')):
        reject(task, run, 'unknown-key')
        pending.pop(run)
        continue
    try:
        signature = base64.b64decode(m.group(2), validate=True)
    except ValueError:
        signature = b''
    if not signature or not verified(raw, key, signature):
        reject(task, run, 'unsigned')
        pending.pop(run)
        continue
    launch = order.get('launch') if isinstance(order.get('launch'), str) else ''
    at = iso(launch[3:]) if launch.startswith('at:') else (NOW if launch == 'auto' else None)
    expires = iso(order.get('expires'))
    prompt = order.get('prompt')
    if (order.get('v') != 1 or order.get('type') != 'run' or order.get('task') != task or order.get('run') != run
            or order.get('key') != key or at is None or expires is None or not isinstance(order.get('push'), bool)
            or not isinstance(order.get('title'), str) or not isinstance(prompt, str) or not prompt.strip()
            or len(prompt.encode('utf-8')) > MAX_PROMPT or not VARIANT.match(str(order.get('variant', '')))):
        reject(task, run, 'bad-order')
        pending.pop(run)
        continue
    if expires <= NOW:
        reject(task, run, 'expired')
        pending.pop(run)
        continue
    if at > NOW:
        continue
    found = template(project, order['variant'])
    if isinstance(found, str):
        reject(task, run, found)
        pending.pop(run)
        continue
    vdir, tpl, conf = found
    with open(os.path.join(L, 'launched', run), 'w') as f:
        f.write(str(int(NOW)))
    try:
        ok = spawn(vdir, tpl, conf['key'], task, run, order)
    except (OSError, ValueError, subprocess.SubprocessError) as err:
        sys.stderr.write('%s: %s\n' % (run, err))
        ok = False
    if not ok:
        reject(task, run, 'launch-failed')
    elif task_state(task) not in ('running', 'done', 'dropped'):
        emit(task, 'task.updated', {'state': 'running'})
    pending.pop(run)

# Repeticiones de confianza (`trust.task`): la politica firmada nombra la tarea de la que sale
# la serie y el texto exacto del encargo. Cada repeticion pendiente que salga de esa tarea (por
# `source` recurrence) se lanza a su hora, una vez por politica y dia, con ese texto. Si el
# titulo o las notas ya no son los firmados, no se lanza: queda bloqueada con el motivo.
trust, sources = {}, {}
for pid in list(policies):
    if pid in removed_set:
        policies.pop(pid)
        continue
    ev = load(os.path.join(W, 'events', str(policies[pid]) + '.json'))
    data = ev.get('data') if isinstance(ev, dict) and isinstance(ev.get('data'), dict) else {}
    try:
        raw = base64.b64decode(data.get('body', ''), validate=True)
        body = json.loads(raw.decode('utf-8')) if len(raw) <= 49152 else None
    except (ValueError, UnicodeDecodeError):
        body = None
    if (not isinstance(body, dict) or not UUIDRE.match(str(body.get('project', '')))
            or not os.path.isdir(os.path.join(L, body['project']))):
        continue
    created = iso(body.get('created'))
    common = (body.get('v') != 1 or body.get('policy') != pid or created is None or not isinstance(body.get('push'), bool)
              or not VARIANT.match(str(body.get('variant', ''))) or not KEY.match(str(body.get('key', '')))
              or not is_line(body.get('node'), 64))
    if body.get('type') == 'trust.task' and ULID.match(str(body.get('task', ''))):
        rec = parse_recurrence({'rule': body.get('rule'), 'time': body.get('time'), 'tz': body.get('tz')})
        prompt = body.get('prompt')
        bad = (common or rec is None or not isinstance(body.get('title'), str)
               or not isinstance(prompt, str) or not prompt.strip() or len(prompt.encode('utf-8')) > MAX_PROMPT
               or not HEX64.match(str(body.get('content', ''))))
        trust[pid] = {'ev': ev, 'raw': raw, 'body': body, 'rec': rec, 'created': created or 0, 'bad': bad}
    elif body.get('type') == 'trust.source':
        bad = common or body.get('source') not in SOURCE_KINDS or not is_line(body.get('chat'), 256)
        sources[pid] = {'ev': ev, 'raw': raw, 'body': body, 'created': created or 0, 'bad': bad}
    else:
        continue
    if not bad and os.path.isdir(os.path.join(L, body['project'], body['variant'])):
        # Que la limpieza de plantillas viejas no se lleve la de una politica activa.
        os.utime(os.path.join(L, body['project'], body['variant']))


def covering(tid, full, roots):
    seen, cur = set(), tid
    while isinstance(cur, str) and cur not in seen and len(seen) < 400:
        seen.add(cur)
        if cur in roots:
            return max(roots[cur], key=lambda pid: (trust[pid]['created'], pid))
        src = (full.get(cur) or {}).get('source')
        cur = src.get('ref') if isinstance(src, dict) and src.get('kind') == 'recurrence' else None
    return None


def policy_problem(p):
    if p['bad']:
        return 'bad-order'
    m = SIG.match(p['ev'].get('sig') if isinstance(p['ev'].get('sig'), str) else '')
    if not m or m.group(1) != p['body']['key']:
        return 'unsigned'
    if not os.path.isfile(os.path.join(W, 'keys', m.group(1) + '.pem')):
        return 'unknown-key'
    try:
        signature = base64.b64decode(m.group(2), validate=True)
    except ValueError:
        signature = b''
    if not signature or not verified(p['raw'], m.group(1), signature):
        return 'unsigned'
    return None


def fire(tid, pid, day, full):
    p, body = trust[pid], trust[pid]['body']
    with open(os.path.join(L, 'launched', 'p-%s-%s' % (pid, day)), 'w') as f:
        f.write(str(int(NOW)))
    run = ulid(clock[0] + 1)
    asked = {'run': run, 'node': body.get('node') if is_line(body.get('node'), 64) else 'argos-work',
             'push': body.get('push') is True, 'engine': 'claude', 'launch': 'auto', 'policy': pid}
    t = full.get(tid) or {}
    problem = policy_problem(p)
    if problem is None and (content_of(t) != body['content'] or not t.get('project')
                            or t['project']['id'].lower() != body['project']):
        problem = 'policy-changed'
    found = template(body['project'], body['variant']) if problem is None else problem
    enc = None
    if not isinstance(found, str):
        vdir, tpl, conf = found
        asked['engine'] = template_engine(tpl)
        try:
            enc = spawn(vdir, tpl, conf['key'], tid, run, body)
        except (OSError, ValueError, subprocess.SubprocessError) as err:
            sys.stderr.write('%s: %s\n' % (run, err))
        found = None if enc else 'launch-failed'
    if found:
        emit(tid, 'run.requested', asked)
        reject(tid, run, found)
        return
    emit(tid, 'run.requested', dict(asked, encargo=enc))
    emit(tid, 'task.updated', {'state': 'running', 'assignee': 'agent'})


if not trust:
    watch = []
elif cursor != folded_at or any(isinstance(w, list) and len(w) == 4 and w[2] <= NOW for w in watch):
    full = fold_tasks(W)
    roots = {}
    for pid in trust:
        roots.setdefault(trust[pid]['body']['task'], []).append(pid)
    watch = []
    for tid in sorted(full):
        t = full[tid]
        if not t['created'] or t['state'] != 'pending' or not t['due'] or not t['due'].get('time'):
            continue
        pid = covering(tid, full, roots)
        if pid is None:
            continue
        slot, rec = slot_epoch(t['due']), trust[pid]['rec']
        if slot is None or slot < trust[pid]['created'] or slot + LATE < NOW:
            continue
        if rec is not None and (t['due']['tz'] != rec[4] or parse_clock(t['due']['time']) != (rec[2], rec[3])
                                or not day_matches(rec, _date.fromisoformat(t['due']['day']))):
            continue
        if os.path.exists(os.path.join(L, 'launched', 'p-%s-%s' % (pid, t['due']['day']))):
            continue
        watch.append([tid, pid, slot, t['due']['day']])
    folded_at = cursor
    for w in [w for w in watch if w[2] <= NOW]:
        fire(w[0], w[1], w[3], full)
    watch = [w for w in watch if w[2] > NOW]

# Chats de confianza (`trust.source`): una propuesta de trabajo nueva (ni pregunta ni seguimiento)
# de ese chat (por su id) para ese proyecto, creada despues de la politica y hace menos de LATE,
# se acepta como tarea con el mismo id y se lanza con la plantilla firmada. El texto sale de la
# propuesta: sin firma (riesgo aceptado al confiar). Con una politica sin firma valida, nada: la
# propuesta sigue en la Bandeja. Una marca por propuesta (launched/s-<id>) evita repetirla.
verdicts = {}


def source_ok(spid):
    if spid not in verdicts:
        verdicts[spid] = policy_problem(sources[spid]) is None
    return verdicts[spid]


# Propuesta valida para aceptarla sola (como WorkProposalFold), o None.
def proposal_of(ev, oid):
    d = ev.get('data') if isinstance(ev, dict) and isinstance(ev.get('data'), dict) else None
    if d is None or ev.get('task') != oid or not is_line(d.get('title'), 300) or d.get('followup_of') is not None:
        return None
    if d.get('kind', 'task') not in ('task', 'followup'):
        return None
    project, src = fold_project(d.get('project')), fold_source(d.get('source'))
    if project is None or src is None or src['kind'] not in SOURCE_KINDS or not src.get('chat_id'):
        return None
    return {'title': d['title'], 'detail': d['detail'] if is_text(d.get('detail'), 20000) else '', 'project': project,
            'priority': d.get('priority') if d.get('priority') in PRIORITIES else None,
            'due': fold_due(d['due']) if d.get('due') is not None else None, 'source': src}


# Lo que escribe aceptarla en la app (WorkInbox.accept con WorkInbox.draft): la misma tarea.
def accepted_task(p):
    data = {'title': p['title'].strip(), 'state': 'pending', 'assignee': 'me'}
    notes = p['detail'].strip()
    if notes:
        data['notes'] = notes[:20000]
    data['project'] = p['project']
    if p['priority']:
        data['priority'] = p['priority']
    if p['due']:
        data['due'] = {k: v for k, v in p['due'].items() if v is not None}
    data['source'] = p['source']
    return data


def adopt(oid, p, spid):
    body = sources[spid]['body']
    with open(os.path.join(L, 'launched', 's-' + oid), 'w') as f:
        f.write(str(int(NOW)))
    data = accepted_task(p)
    emit(oid, 'task.created', data)
    emit(oid, 'proposal.accepted', {'as': 'task', 'into': oid})
    run = ulid(clock[0] + 1)
    asked = {'run': run, 'node': body['node'], 'push': body['push'] is True, 'engine': 'claude', 'launch': 'auto',
             'policy': spid}
    order = {'title': agent_title(data['title']), 'push': body['push'] is True,
             'prompt': task_prompt(data['title'], data.get('notes', ''), data['source'])}
    found = template(body['project'], body['variant'])
    enc = None
    if not isinstance(found, str):
        vdir, tpl, conf = found
        asked['engine'] = template_engine(tpl)
        try:
            enc = spawn(vdir, tpl, conf['key'], oid, run, order)
        except (OSError, ValueError, subprocess.SubprocessError) as err:
            sys.stderr.write('%s: %s\n' % (run, err))
        found = None if enc else 'launch-failed'
    if found:
        emit(oid, 'run.requested', asked)
        reject(oid, run, found)
        return
    emit(oid, 'run.requested', dict(asked, encargo=enc))
    emit(oid, 'task.updated', {'state': 'running', 'assignee': 'agent'})


chats = {}
for spid in sources:
    if not sources[spid]['bad']:
        b = sources[spid]['body']
        chats.setdefault((b['project'], b['source'], b['chat']), []).append(spid)
for oid in sorted(offers):
    entry = offers[oid]
    if (not isinstance(entry, list) or len(entry) != 2 or not isinstance(entry[1], (int, float))
            or entry[1] + LATE < NOW or oid in shut_set or task_state(oid) is not None
            or os.path.exists(os.path.join(L, 'launched', 's-' + oid))):
        offers.pop(oid)
        continue
    if not chats:
        continue
    p = proposal_of(load(os.path.join(W, 'events', str(entry[0]) + '.json')), oid)
    if p is None:
        offers.pop(oid)
        continue
    found = chats.get((p['project']['id'].lower(), p['source']['kind'], p['source']['chat_id']), [])
    ranked = sorted((x for x in found if sources[x]['created'] <= entry[1]),
                    key=lambda x: (sources[x]['created'], x), reverse=True)
    spid = next((x for x in ranked if source_ok(x)), None)
    if spid is None:
        continue
    adopt(oid, p, spid)
    offers.pop(oid)
    shut_set.add(oid)
    shut.append(oid)

with open(os.path.join(L, 'state.json.new'), 'w') as f:
    json.dump({'epoch': EPOCH, 'cursor': cursor, 'pending': pending, 'closed': closed[-5000:], 'tasks': tasks,
               'policies': policies, 'removed': removed[-2000:], 'watch': watch, 'folded': folded_at,
               'offers': offers, 'shut': shut[-5000:]}, f)
sys.stdout.write(''.join(line + '\n' for line in lines))
ARGOS_WORK_LAUNCH
  then
    rm -f "$W/launch/state.json.new"
    return 0
  fi
  if [ -s "$tmp" ]; then
    sh "$0" append < "$tmp" | grep -q '^ARGOS_WORK_APPENDED ' || return 0
  fi
  mv -f "$W/launch/state.json.new" "$W/launch/state.json"
  rm -f "$W/launch/last-error"
}

# Peticiones de secretos (Argos 3.0, fase 6e): ver la cabecera. vault/reported.json guarda las ya
# anotadas; una peticion que se resuelve (la app la aprueba o la quita) sale de ahi y, si vuelve,
# se anota otra vez. Las de mas de un dia al instalar esta version no se anotan.
cmd_vault() {
  [ $# -eq 0 ] || fail 64 'vault no lleva argumentos'
  [ -d "$VREQ" ] || [ -f "$W/vault/reported.json" ] || return 0
  mkdir -p "$W/vault" || return 0
  take "$W/vault-lock" 1 || return 0
  held_vault=1
  date +%s > "$W/vault/last-attempt"
  command -v python3 > /dev/null 2>&1 || return 0
  newtmp
  to=
  command -v timeout > /dev/null 2>&1 && to='timeout 60'
  if ! $to python3 -I - "$W" "$VREQ" "$HOME" > "$tmp" 2> "$W/vault/last-error" <<'ARGOS_WORK_VAULT'
import json, os, re, sys, time

W, R, HOME = sys.argv[1], sys.argv[2], sys.argv[3]
NOW = time.time()
B32 = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'
NAME = re.compile(r'^[A-Za-z][A-Za-z0-9_]{0,63}$')
REQ = re.compile(r'^([A-Za-z][A-Za-z0-9_]{0,63})\.([0-9]{1,10})$')
UUID = re.compile(r'^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$')
FRESH = 86400


def ulid(ms):
    t, x = '', ms
    for _ in range(10):
        t, x = B32[x % 32] + t, x // 32
    r, s = int.from_bytes(os.urandom(10), 'big'), ''
    for _ in range(16):
        s, r = B32[r % 32] + s, r // 32
    return t + s


# Carpetas de los proyectos de este servidor (projects.json, el que escriben las apps).
def projects():
    try:
        with open(os.path.join(HOME, '.config/argos/projects.json'), encoding='utf-8') as f:
            doc = json.load(f)
    except (OSError, ValueError):
        return []
    out = []
    for p in doc.get('projects', []) if isinstance(doc, dict) else []:
        if not isinstance(p, dict) or not UUID.match(str(p.get('id', ''))) or not isinstance(p.get('path'), str):
            continue
        path = os.path.realpath(os.path.expanduser(p['path']))
        if path != '/':
            out.append((path, p['id'].upper()))
    return sorted(out, key=lambda x: -len(x[0]))


state_path = os.path.join(W, 'vault', 'reported.json')
try:
    with open(state_path) as f:
        reported = json.load(f)
    if not isinstance(reported, dict):
        reported = {}
    first = False
except (OSError, ValueError):
    reported, first = {}, not os.path.exists(state_path)

try:
    names = sorted(os.listdir(R))[:500]
except OSError:
    names = []
roots, lines, alive = None, [], {}
clock = [int(NOW * 1000)]
for name in names:
    m = REQ.match(name)
    path = os.path.join(R, name)
    if not m or os.path.islink(path) or not os.path.isfile(path):
        continue
    try:
        with open(path, 'rb') as f:
            fields = f.read(8192).decode('utf-8', 'replace').rstrip('\n').split('\t')
    except OSError:
        continue
    if len(fields) < 5 or fields[0] != name or fields[1] != m.group(1) or not fields[3].isdigit():
        continue
    if name in reported:
        alive[name] = reported[name]
        continue
    alive[name] = int(NOW)
    if first and NOW - int(fields[3]) > FRESH:
        continue
    action = fields[2] if fields[2] in ('exec', 'pipe', 'write') else 'exec'
    data = {'request': name, 'name': m.group(1), 'action': action}
    if roots is None:
        roots = projects()
    here = fields[4]
    for root, pid in roots:
        if here == root or here.startswith(root + '/'):
            data['project'] = pid
            break
    clock[0] += 1
    ms = clock[0]
    sec = ms // 1000
    ts = time.strftime('%Y-%m-%dT%H:%M:%S', time.gmtime(sec)) + '.%03dZ' % (ms % 1000)
    eid = ulid(ms)
    ev = {'v': 1, 'id': eid, 'ts': ts, 'task': ulid(ms), 'kind': 'vault.requested',
          'by': {'kind': 'worker', 'id': 'argos-work'}, 'data': data}
    lines.append(time.strftime('%Y-%m', time.gmtime(sec)) + '/' + eid + ' '
                 + json.dumps(ev, ensure_ascii=False, separators=(',', ':')))

with open(state_path + '.new', 'w') as f:
    json.dump(alive, f)
sys.stdout.write(''.join(line + '\n' for line in lines))
ARGOS_WORK_VAULT
  then
    rm -f "$W/vault/reported.json.new"
    return 0
  fi
  if [ -s "$tmp" ]; then
    sh "$0" append < "$tmp" | grep -q '^ARGOS_WORK_APPENDED ' || return 0
  fi
  mv -f "$W/vault/reported.json.new" "$W/vault/reported.json"
  rm -f "$W/vault/last-error"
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
  runs) cmd_runs "$@" ;;
  launch) cmd_launch "$@" ;;
  vault) cmd_vault "$@" ;;
  *) fail 64 'uso: argos-work append|list|sync|status|poll|hub-key|hub-set|runs|launch|vault' ;;
esac

"""#
}
