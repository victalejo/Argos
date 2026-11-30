//
//  VaultScript.swift
//  ArgosCore
//
//  Script POSIX de la bóveda (`argos-secret`). El MISMO texto se instala en el servidor
//  (`~/.config/argos/bin/argos-secret`, el que usan Claude y los demás agentes) y viaja
//  entero en cada comando de la app (`sh -c '<script>' argos-secret <modo> …`). Se ejecuta
//  de verdad con /bin/sh y dash en `VaultScriptTests`.
//
//  Reglas: ningún valor sale por stdout/stderr ni pasa por la línea de comandos (la clave
//  llega por stdin al desbloquear y vive en /dev/shm o, sin él, bajo la bóveda); la salida
//  de lo que se ejecuta con un secreto vuelve tachada; cada uso queda en `audit.log`.
//  Necesita `openssl` (OpenSSL ≥ 1.1.1 o LibreSSL con `enc -pbkdf2`).
//
//  Android debe portar este texto byte a byte (golden `vault-script`).
//

import Foundation

enum VaultScript {

    static let version = 1
    /// Ruta del script en el servidor, relativa a `$HOME`.
    static let installedRelativePath = ".config/argos/bin/argos-secret"
    /// Carpeta de la bóveda, relativa a `$HOME`.
    static let directory = ".config/argos/vault"
    static let headerRelativePath = "\(directory)/vault.json"
    /// `$0` del script cuando la app lo ejecuta con `sh -c`.
    static let processName = "argos-secret"

    static func valueRelativePath(_ name: String) -> String { "\(directory)/secrets/\(name)/value" }

    static let source = #"""
# argos-secret 1
# Boveda de secretos de Argos. Lo instala y reescribe Argos: no lo edites.
# Los agentes USAN secretos por nombre sin ver su valor:
#   argos-secret list
#   argos-secret exec --env VAR=NOMBRE [--env VAR=NOMBRE]... -- comando [args]
#   argos-secret pipe NOMBRE [--raw] -- comando [args]     (el valor entra por stdin)
#   argos-secret write ARCHIVO CLAVE=NOMBRE [CLAVE=NOMBRE]...
#   argos-secret generate NOMBRE [--length N] [--global]
#   argos-secret status
# La salida de exec y pipe se devuelve con los valores tachados: [secret:NOMBRE].
umask 077
vs_home="$HOME/.config/argos/vault"
vs_secrets="$vs_home/secrets"
vs_iter=10000
vs_tmp=
vs_rt=
vs_keyid=

vs_say() { printf '%s\n' "$*"; }
vs_fail() { code=$1; shift; printf 'argos-secret: %s\n' "$*" >&2; exit "$code"; }
vs_cleanup() { [ -n "$vs_tmp" ] && rm -rf -- "$vs_tmp"; }
trap vs_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

command -v openssl >/dev/null 2>&1 || vs_fail 69 'ARGOS_VAULT_NO_OPENSSL falta openssl en el servidor'

vs_valid_name() {
  case $1 in ''|[!A-Za-z]*|*[!A-Za-z0-9_]*) return 1 ;; esac
  [ "${#1}" -le 64 ]
}
vs_valid_var() {
  case $1 in ''|[!A-Za-z_]*|*[!A-Za-z0-9_]*) return 1 ;; esac
  [ "${#1}" -le 128 ]
}
vs_now() { date +%s; }

# Carpeta privada (700, nuestra, no enlace) o nada.
vs_private_dir() {
  [ -L "$1" ] && return 1
  [ -d "$1" ] || mkdir -p -- "$1" 2>/dev/null || return 1
  [ -O "$1" ] || return 1
  chmod 700 "$1" 2>/dev/null || return 1
  case $(ls -ld -- "$1" 2>/dev/null) in drwx------*) return 0 ;; esac
  return 1
}

# Clave desbloqueada: en memoria (/dev/shm) si existe; si no, bajo la boveda.
vs_runtime() {
  if [ -d /dev/shm ] && [ -w /dev/shm ]; then vs_rt="/dev/shm/argos-vault-$(id -u)"
  else vs_rt="$vs_home/run"; fi
}

vs_lock_now() { vs_runtime; [ -d "$vs_rt" ] && [ ! -L "$vs_rt" ] && rm -rf -- "$vs_rt"; }

vs_is_unlocked() {
  vs_runtime
  [ -d "$vs_rt" ] && [ ! -L "$vs_rt" ] && [ -O "$vs_rt" ] || return 1
  for f in key keyid ipad opad expires; do [ -f "$vs_rt/$f" ] || return 1; done
  exp=$(cat "$vs_rt/expires" 2>/dev/null)
  case $exp in ''|*[!0-9]*) vs_lock_now; return 1 ;; esac
  if [ "$exp" -le "$(vs_now)" ]; then vs_lock_now; return 1; fi
  vs_keyid=$(cat "$vs_rt/keyid")
  return 0
}

vs_need_unlocked() {
  vs_is_unlocked || vs_fail 65 'ARGOS_VAULT_LOCKED la boveda esta bloqueada: desbloqueala desde Argos'
  vs_private_dir "$vs_rt" || vs_fail 65 'ARGOS_VAULT_LOCKED carpeta de la clave no segura'
  vs_tmp=$(mktemp -d "$vs_rt/tmp.XXXXXX") || vs_fail 1 'no se pudo crear una carpeta temporal'
}

vs_audit() {
  vs_private_dir "$vs_home" || return 0
  log="$vs_home/audit.log"
  if [ -f "$log" ] && [ "$(wc -c < "$log")" -gt 262144 ]; then
    tail -n 1000 "$log" > "$log.tmp" && mv -f -- "$log.tmp" "$log"
  fi
  here=$(pwd -P 2>/dev/null | LC_ALL=C tr -d '\t\r\n' )
  printf '%s\t%s\t%s\t%s\t%s\n' "$(vs_now)" "$1" "$2" "$3" "$here" >> "$log"
}

# Ruta fisica de una carpeta (con ~ expandido) o vacio.
vs_phys() {
  p=$1
  case $p in '~') p=$HOME ;; '~/'*) p="$HOME/${p#\~/}" ;; esac
  (cd -P -- "$p" 2>/dev/null && pwd -P)
}

vs_meta() { sed -n "s/^$2=//p" "$vs_secrets/$1/meta" 2>/dev/null; }

# Puede usarse NOMBRE aqui? 0 si; 66 no existe o fuera de alcance; 67 pide aprobacion.
vs_authorize() {
  n=$1
  vs_valid_name "$n" || vs_fail 64 "nombre de secreto no valido: $n"
  d="$vs_secrets/$n"
  if [ -L "$d" ] || [ ! -f "$d/meta" ] || [ ! -f "$d/value" ]; then
    vs_audit "$2" "$n" missing; vs_fail 66 "ARGOS_VAULT_NOT_FOUND no existe el secreto $n"
  fi
  if [ "$(vs_meta "$n" scope | head -n 1)" != global ]; then
    here=$(pwd -P)
    ok=
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      pp=$(vs_phys "$p")
      [ -n "$pp" ] || continue
      case $here/ in "$pp"/*) ok=1; break ;; esac
    done <<EOF
$(vs_meta "$n" project)
EOF
    if [ -z "$ok" ]; then
      vs_audit "$2" "$n" denied; vs_fail 66 "ARGOS_VAULT_NOT_ALLOWED el secreto $n no esta permitido en esta carpeta"
    fi
  fi
  if [ "$(vs_meta "$n" approval | head -n 1)" = 1 ]; then
    vs_audit "$2" "$n" approval; vs_fail 67 "ARGOS_VAULT_NEEDS_APPROVAL el secreto $n necesita aprobacion en Argos"
  fi
}

# HMAC-SHA256 (hex) de un archivo con los bloques ipad/opad de la clave desbloqueada.
vs_mac() {
  cat "$vs_rt/ipad" "$1" | openssl dgst -sha256 -binary > "$vs_tmp/inner" || return 1
  cat "$vs_rt/opad" "$vs_tmp/inner" | openssl dgst -sha256 | awk '{print $NF}'
}

# Descifra NOMBRE en el archivo $2.
vs_decrypt() {
  f="$vs_secrets/$1/value"
  [ "$(sed -n 1p "$f")" = 'argos-vault-value 1' ] || vs_fail 68 "ARGOS_VAULT_CORRUPT formato desconocido en $1"
  [ "$(sed -n 2p "$f")" = "keyid=$vs_keyid" ] || vs_fail 68 "ARGOS_VAULT_CORRUPT $1 se cifro con otra clave"
  sed -n 4p "$f" | openssl base64 -d -A > "$vs_tmp/ct" 2>/dev/null || vs_fail 68 "ARGOS_VAULT_CORRUPT $1 ilegible"
  m=$(vs_mac "$vs_tmp/ct") || vs_fail 68 "ARGOS_VAULT_CORRUPT $1 ilegible"
  [ "mac=$m" = "$(sed -n 3p "$f")" ] || vs_fail 68 "ARGOS_VAULT_CORRUPT $1 no supera la verificacion de integridad"
  openssl enc -d -aes-256-cbc -pbkdf2 -iter "$vs_iter" -md sha256 -pass "file:$vs_rt/key" \
    -in "$vs_tmp/ct" -out "$2" 2>/dev/null || vs_fail 68 "ARGOS_VAULT_CORRUPT $1 no se pudo descifrar"
}

# Cifra el archivo $1 y escribe el formato de valor en $2.
vs_encrypt() {
  openssl enc -e -aes-256-cbc -salt -pbkdf2 -iter "$vs_iter" -md sha256 -pass "file:$vs_rt/key" \
    -in "$1" -out "$vs_tmp/ect" 2>/dev/null || return 1
  m=$(vs_mac "$vs_tmp/ect") || return 1
  {
    printf 'argos-vault-value 1\nkeyid=%s\nmac=%s\n' "$vs_keyid" "$m"
    openssl base64 -A -in "$vs_tmp/ect"
    printf '\n'
  } > "$2"
}

# Tachado: lista de patrones (una linea por secreto y su base64) en $vs_tmp/redact.
vs_add_redaction() {
  # $1 nombre, $2 archivo con el valor
  LC_ALL=C awk -v n="$1" 'length($0) >= 4 { print n "\t" $0 }' "$2" >> "$vs_tmp/redact"
  b=$(openssl base64 -A -in "$2")
  [ "${#b}" -ge 8 ] && printf '%s\t%s\n' "$1" "$b" >> "$vs_tmp/redact"
  return 0
}

vs_redact() {
  LC_ALL=C awk -v rf="$vs_tmp/redact" '
    BEGIN {
      np = 0
      while ((getline l < rf) > 0) {
        t = index(l, "\t"); if (t == 0) continue
        np++; r[np] = "[secret:" substr(l, 1, t - 1) "]"; p[np] = substr(l, t + 1)
      }
      close(rf)
      # Los patrones largos primero.
      for (i = 1; i <= np; i++) for (j = i + 1; j <= np; j++)
        if (length(p[j]) > length(p[i])) { s = p[i]; p[i] = p[j]; p[j] = s; s = r[i]; r[i] = r[j]; r[j] = s }
    }
    {
      s = $0
      for (k = 1; k <= np; k++) {
        o = ""
        while ((i = index(s, p[k])) > 0) { o = o substr(s, 1, i - 1) r[k]; s = substr(s, i + length(p[k])) }
        s = o s
      }
      print s
      fflush()
    }'
}

# Ejecuta "$@" con stdout y stderr tachados; conserva su codigo de salida.
vs_run_redacted() {
  : >> "$vs_tmp/redact"
  st="$vs_tmp/status"
  { { "$@"; echo $? > "$st"; } 2>&1 1>&3 3>&- | vs_redact 1>&2 3>&-; } 3>&1 | vs_redact
  c=$(cat "$st" 2>/dev/null)
  case $c in ''|*[!0-9]*) c=1 ;; esac
  return "$c"
}

vs_cmd_exec() {
  vs_need_unlocked
  vars=
  i=0
  while [ $# -gt 0 ]; do
    case $1 in
      --env) [ $# -ge 2 ] || vs_fail 64 'falta VAR=NOMBRE tras --env'; pair=$2; shift 2 ;;
      --env=*) pair=${1#--env=}; shift ;;
      --) shift; break ;;
      *) vs_fail 64 "argumento inesperado: $1 (usa -- antes del comando)" ;;
    esac
    var=${pair%%=*}; name=${pair#*=}
    [ "$var" != "$pair" ] || vs_fail 64 "se esperaba VAR=NOMBRE: $pair"
    vs_valid_var "$var" || vs_fail 64 "variable no valida: $var"
    vs_authorize "$name" exec
    i=$((i + 1))
    vs_decrypt "$name" "$vs_tmp/v$i"
    vs_add_redaction "$name" "$vs_tmp/v$i"
    vars="$vars $var:$i:$name"
  done
  [ $# -gt 0 ] || vs_fail 64 'falta el comando tras --'
  [ -n "$vars" ] || vs_fail 64 'indica al menos un --env VAR=NOMBRE'
  for e in $vars; do
    var=${e%%:*}; rest=${e#*:}; idx=${rest%%:*}; name=${rest#*:}
    val=$(cat "$vs_tmp/v$idx"; printf x); val=${val%x}
    eval "$var=\$val"; export "$var"
    rm -f -- "$vs_tmp/v$idx"
    vs_audit exec "$name" ok
  done
  val=
  vs_run_redacted "$@"
}

vs_cmd_pipe() {
  vs_need_unlocked
  [ $# -ge 1 ] || vs_fail 64 'uso: argos-secret pipe NOMBRE [--raw] -- comando'
  name=$1; shift
  raw=
  while [ $# -gt 0 ]; do
    case $1 in --raw) raw=1; shift ;; --) shift; break ;; *) vs_fail 64 "argumento inesperado: $1" ;; esac
  done
  [ $# -gt 0 ] || vs_fail 64 'falta el comando tras --'
  vs_authorize "$name" pipe
  vs_decrypt "$name" "$vs_tmp/v"
  vs_add_redaction "$name" "$vs_tmp/v"
  [ -n "$raw" ] || printf '\n' >> "$vs_tmp/v"
  vs_audit pipe "$name" ok
  vs_run_redacted vs_feed "$@"
}
vs_feed() { f="$vs_tmp/v"; "$@" < "$f"; }

vs_cmd_write() {
  vs_need_unlocked
  [ $# -ge 2 ] || vs_fail 64 'uso: argos-secret write ARCHIVO CLAVE=NOMBRE...'
  target=$1; shift
  [ ! -L "$target" ] || vs_fail 64 "$target es un enlace simbolico: no se escribe"
  [ ! -d "$target" ] || vs_fail 64 "$target es una carpeta"
  dir=$(dirname -- "$target")
  [ -d "$dir" ] || vs_fail 64 "no existe la carpeta $dir"
  : > "$vs_tmp/manifest"
  i=0
  keys=
  for pair in "$@"; do
    key=${pair%%=*}; name=${pair#*=}
    [ "$key" != "$pair" ] || vs_fail 64 "se esperaba CLAVE=NOMBRE: $pair"
    vs_valid_var "$key" || vs_fail 64 "clave no valida: $key"
    vs_authorize "$name" write
    i=$((i + 1))
    vs_decrypt "$name" "$vs_tmp/v$i"
    [ "$(wc -l < "$vs_tmp/v$i")" -eq 0 ] || vs_fail 64 "el secreto $name tiene saltos de linea: no cabe en CLAVE=valor"
    printf '%s\t%s\n' "$key" "$vs_tmp/v$i" >> "$vs_tmp/manifest"
    keys="$keys $key"
  done
  out=$(mktemp "$dir/.argos-secret.XXXXXX") || vs_fail 1 "no se pudo escribir en $dir"
  [ -f "$target" ] && src=$target || src=/dev/null
  if ! LC_ALL=C awk -v mf="$vs_tmp/manifest" '
    BEGIN {
      while ((getline l < mf) > 0) {
        t = index(l, "\t"); k = substr(l, 1, t - 1); f = substr(l, t + 1)
        v = ""; getline v < f; close(f)
        nk++; key[nk] = k; val[k] = v
      }
      close(mf)
    }
    {
      line = $0; probe = line; sub(/^[ \t]*(export[ \t]+)?/, "", probe)
      eq = index(probe, "="); name = eq ? substr(probe, 1, eq - 1) : ""
      sub(/[ \t]+$/, "", name)
      if (name in val) {
        if (!(name in done)) { print name "=" val[name]; done[name] = 1 }
        next
      }
      print line
    }
    END { for (i = 1; i <= nk; i++) if (!(key[i] in done)) { print key[i] "=" val[key[i]]; done[key[i]] = 1 } }
  ' "$src" > "$out"; then
    rm -f -- "$out"; vs_fail 1 "no se pudo escribir $target"
  fi
  chmod 600 "$out"
  mv -f -- "$out" "$target" || { rm -f -- "$out"; vs_fail 1 "no se pudo escribir $target"; }
  abs=$(cd -P -- "$dir" && pwd -P)/$(basename -- "$target")
  vs_private_dir "$vs_home" && { grep -qxF -- "$abs" "$vs_home/files" 2>/dev/null || printf '%s\n' "$abs" >> "$vs_home/files"; }
  for pair in "$@"; do vs_audit write "${pair#*=}" ok; done
  vs_say "ARGOS_VAULT_OK escrito$keys en $target (valores ocultos)"
}

vs_cmd_generate() {
  vs_need_unlocked
  [ $# -ge 1 ] || vs_fail 64 'uso: argos-secret generate NOMBRE [--length N] [--global]'
  name=$1; shift
  len=32
  scope=project
  while [ $# -gt 0 ]; do
    case $1 in
      --length) [ $# -ge 2 ] || vs_fail 64 'falta N tras --length'; len=$2; shift 2 ;;
      --global) scope=global; shift ;;
      *) vs_fail 64 "argumento inesperado: $1" ;;
    esac
  done
  vs_valid_name "$name" || vs_fail 64 "nombre de secreto no valido: $name"
  case $len in ''|*[!0-9]*) vs_fail 64 "longitud no valida: $len" ;; esac
  [ "$len" -ge 8 ] && [ "$len" -le 256 ] || vs_fail 64 'la longitud va de 8 a 256'
  vs_private_dir "$vs_home" && vs_private_dir "$vs_secrets" || vs_fail 1 'carpeta de la boveda no segura'
  d="$vs_secrets/$name"
  mkdir -- "$d" 2>/dev/null || vs_fail 73 "ARGOS_VAULT_EXISTS ya existe el secreto $name: no se sobrescribe"
  v=
  while [ "${#v}" -lt "$len" ]; do
    v="$v$(openssl rand -base64 96 | LC_ALL=C tr -dc 'A-Za-z0-9')"
  done
  printf '%s' "$v" | cut -c "1-$len" | LC_ALL=C tr -d '\n' > "$vs_tmp/v"
  v=
  project=
  if [ "$scope" = project ]; then
    project=$(git rev-parse --show-toplevel 2>/dev/null) || project=
    [ -n "$project" ] || project=$(pwd -P)
  fi
  now=$(vs_now)
  {
    printf '# argos-vault-meta 1\nscope=%s\n' "$scope"
    [ -n "$project" ] && printf 'project=%s\n' "$project"
    printf 'approval=0\ncreated_by=cli\ncreated_at=%s\nupdated_at=%s\n' "$now" "$now"
  } > "$d/meta.tmp" && mv -f -- "$d/meta.tmp" "$d/meta" \
    && vs_encrypt "$vs_tmp/v" "$d/value.tmp" && mv -f -- "$d/value.tmp" "$d/value" \
    || { rm -rf -- "$d"; vs_fail 1 "no se pudo guardar $name"; }
  vs_audit generate "$name" ok
  vs_say "ARGOS_VAULT_OK generado $name ($len caracteres, valor oculto)"
}

vs_cmd_list() {
  here=$(pwd -P)
  [ -d "$vs_secrets" ] || return 0
  for d in "$vs_secrets"/*; do
    [ -d "$d" ] && [ ! -L "$d" ] && [ -f "$d/meta" ] || continue
    n=${d##*/}
    vs_valid_name "$n" || continue
    scope=$(vs_meta "$n" scope | head -n 1)
    if [ "$scope" != global ]; then
      ok=
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        pp=$(vs_phys "$p"); [ -n "$pp" ] || continue
        case $here/ in "$pp"/*) ok=1; break ;; esac
      done <<EOF
$(vs_meta "$n" project)
EOF
      [ -n "$ok" ] || continue
      scope=project
    fi
    a=$(vs_meta "$n" approval | head -n 1)
    [ "$a" = 1 ] && a=approval || a=auto
    printf '%s\t%s\t%s\n' "$n" "$scope" "$a"
  done
}

vs_cmd_status() {
  if vs_is_unlocked; then vs_say "ARGOS_VAULT_UNLOCKED $(cat "$vs_rt/expires") $vs_keyid"
  else vs_say 'ARGOS_VAULT_LOCKED'; fi
}

# --- Modos de la app (los agentes no los necesitan) ---

vs_cmd_unlock() {
  vs_runtime
  vs_private_dir "$vs_rt" || vs_fail 1 'ARGOS_VAULT_ERROR carpeta de la clave no segura'
  key= keyid= ipad= opad= expires=
  while IFS= read -r l; do
    case $l in
      key=*) key=${l#key=} ;; keyid=*) keyid=${l#keyid=} ;;
      ipad=*) ipad=${l#ipad=} ;; opad=*) opad=${l#opad=} ;;
      expires=*) expires=${l#expires=} ;; end) break ;;
    esac
  done
  case $key in *[!0-9a-f]*) key= ;; esac
  case $keyid in *[!0-9a-f]*) keyid= ;; esac
  case $expires in ''|*[!0-9]*) expires= ;; esac
  [ "${#key}" -eq 64 ] && [ "${#keyid}" -eq 16 ] && [ -n "$ipad" ] && [ -n "$opad" ] && [ -n "$expires" ] \
    || { vs_say 'ARGOS_VAULT_ERROR datos de desbloqueo no validos'; exit 64; }
  rm -f -- "$vs_rt/expires"
  printf '%s\n' "$key" > "$vs_rt/key" && printf '%s\n' "$keyid" > "$vs_rt/keyid" \
    && printf '%s' "$ipad" | openssl base64 -d -A > "$vs_rt/ipad" \
    && printf '%s' "$opad" | openssl base64 -d -A > "$vs_rt/opad" \
    && [ "$(wc -c < "$vs_rt/ipad")" -eq 64 ] && [ "$(wc -c < "$vs_rt/opad")" -eq 64 ] \
    && printf '%s\n' "$expires" > "$vs_rt/expires" \
    || { vs_lock_now; vs_say 'ARGOS_VAULT_ERROR no se pudo guardar la clave'; exit 1; }
  vs_audit unlock - ok
  vs_say "ARGOS_VAULT_OK $expires"
}

vs_cmd_lock() { vs_lock_now; vs_audit lock - ok; vs_say 'ARGOS_VAULT_OK'; }

# stdin: lineas de meta, una linea "--" y el archivo de valor (ya cifrado por la app).
vs_cmd_store() {
  name=$1
  vs_valid_name "$name" || { vs_say 'ARGOS_VAULT_ERROR nombre no valido'; exit 64; }
  vs_private_dir "$vs_home" && vs_private_dir "$vs_secrets" || { vs_say 'ARGOS_VAULT_ERROR carpeta no segura'; exit 1; }
  d="$vs_secrets/$name"
  [ ! -L "$d" ] || { vs_say 'ARGOS_VAULT_ERROR enlace simbolico'; exit 1; }
  if [ "${2:-}" = --new ]; then
    mkdir -- "$d" 2>/dev/null || { vs_say "ARGOS_VAULT_EXISTS $name"; exit 73; }
  else
    mkdir -p -- "$d" || { vs_say 'ARGOS_VAULT_ERROR no se pudo crear'; exit 1; }
  fi
  : > "$d/meta.tmp"; : > "$d/value.tmp"
  part=meta
  while IFS= read -r l || [ -n "$l" ]; do
    if [ "$part" = meta ]; then
      if [ "$l" = -- ]; then part=value; continue; fi
      printf '%s\n' "$l" >> "$d/meta.tmp"
    else
      [ "$l" = end ] && { part=done; break; }
      printf '%s\n' "$l" >> "$d/value.tmp"
    fi
  done
  if [ "$part" != done ] || [ "$(sed -n 1p "$d/value.tmp")" != 'argos-vault-value 1' ]; then
    rm -f -- "$d/meta.tmp" "$d/value.tmp"; vs_say 'ARGOS_VAULT_ERROR datos incompletos'; exit 64
  fi
  mv -f -- "$d/meta.tmp" "$d/meta" && mv -f -- "$d/value.tmp" "$d/value" \
    || { vs_say 'ARGOS_VAULT_ERROR no se pudo guardar'; exit 1; }
  vs_audit store "$name" ok
  vs_say "ARGOS_VAULT_OK $name"
}

vs_cmd_delete() {
  name=$1
  vs_valid_name "$name" || vs_fail 64 'nombre no valido'
  d="$vs_secrets/$name"
  [ ! -L "$d" ] || vs_fail 1 'enlace simbolico'
  rm -rf -- "$d"
  vs_audit delete "$name" ok
  vs_say 'ARGOS_VAULT_OK'
}

# Todos los secretos con su meta (sin valores), para la app.
vs_cmd_dump() {
  [ -d "$vs_secrets" ] || return 0
  for d in "$vs_secrets"/*; do
    [ -d "$d" ] && [ ! -L "$d" ] && [ -f "$d/meta" ] || continue
    n=${d##*/}
    vs_valid_name "$n" || continue
    printf '@@ %s\n' "$n"
    LC_ALL=C tr -d '\r' < "$d/meta" | grep -v '^@@'
  done
  printf '@@end\n'
}

vs_cmd_audit() {
  n=${1:-200}
  case $n in ''|*[!0-9]*) n=200 ;; esac
  [ -f "$vs_home/audit.log" ] && tail -n "$n" "$vs_home/audit.log"
  return 0
}

vs_help() {
  cat <<'HELP'
argos-secret: usa secretos de la boveda de Argos sin ver su valor.
  argos-secret list                                    secretos usables en esta carpeta
  argos-secret exec --env VAR=NOMBRE... -- comando     el valor va en la variable VAR
  argos-secret pipe NOMBRE [--raw] -- comando          el valor entra por stdin
  argos-secret write ARCHIVO CLAVE=NOMBRE...           escribe CLAVE=valor (p. ej. .env)
  argos-secret generate NOMBRE [--length N] [--global] crea uno aleatorio sin mostrarlo
  argos-secret status                                  bloqueada o desbloqueada
La salida de exec y pipe sale con los valores tachados: [secret:NOMBRE].
HELP
}

mode=${1:-help}
[ $# -gt 0 ] && shift
case $mode in
  exec) vs_cmd_exec "$@" ;;
  pipe) vs_cmd_pipe "$@" ;;
  write) vs_cmd_write "$@" ;;
  generate) vs_cmd_generate "$@" ;;
  list) vs_cmd_list ;;
  status) vs_cmd_status ;;
  unlock) vs_cmd_unlock ;;
  lock) vs_cmd_lock ;;
  store) vs_cmd_store "$@" ;;
  delete) vs_cmd_delete "$@" ;;
  dump) vs_cmd_dump ;;
  audit) vs_cmd_audit "$@" ;;
  help|-h|--help) vs_help ;;
  *) vs_fail 64 "modo desconocido: $mode (prueba: argos-secret help)" ;;
esac
"""#
}
