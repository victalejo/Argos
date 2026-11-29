//
//  SecretScripts.swift
//  ArgosCore
//
//  Lo que el gestor de secretos ejecuta o deja en el SERVIDOR (POSIX sh, sin locale y con
//  plazo; lo comparten Mac, iPhone/iPad y, con los mismos bytes, Android):
//   - `cliScript`: `~/.config/argos/bin/argos-secret`, la herramienta de Claude (pedir,
//     esperar, ejecutar con el secreto en el entorno, guardar, generar, listar). NUNCA
//     imprime un valor; el que se guarda llega por stdin a un buzón 0600.
//   - `skillContent`: la skill `argos-secretos` que le dice a Claude cuándo usarla.
//   - `applyScript`: las operaciones de la app (escribir/borrar en cada destino, entregar a
//     `exec`, responder, recoger buzones, añadir a .gitignore, leer git para buscar fugas).
//     El valor llega por la ENTRADA ESTÁNDAR en octal (`SecretWire`), nunca en argumentos.
//   - `pollSection`: la sección `secrets` del sondeo agrupado (peticiones, buzones e
//     inventario con presencia), ver `SecretPollParser`.
//  Formato completo y modelo de amenazas: docs/secretos.md.
//

import Foundation

enum SecretScripts {

    /// Versión del script y de la skill: se reinstalan si la instalada es otra.
    static let toolVersion = "argos-secret v1"

    static let directory = "$HOME/.config/argos/secrets"
    static let cliPath = "$HOME/.config/argos/bin/argos-secret"
    static let skillDirectory = "$HOME/.claude/skills/argos-secretos"

    /// Instala el script y la skill si faltan o son de otra versión (idempotente, atómico).
    static var installCommand: String {
        let version = ShellQuoting.singleQuoted(toolVersion)
        return ShellQuoting.posixShell(
            "grep -qs \(version) \"\(cliPath)\" && grep -qs \(version) \"\(skillDirectory)/SKILL.md\" && exit 0\n"
            + "umask 022; mkdir -p \"$HOME/.config/argos/bin\" \"\(skillDirectory)\" || exit 1\n"
            + "cat > \"\(cliPath).tmp\" <<'ARGOS_SECRET_SCRIPT'\n\(cliScript)ARGOS_SECRET_SCRIPT\n"
            + "chmod 755 \"\(cliPath).tmp\" && mv -f \"\(cliPath).tmp\" \"\(cliPath)\" || exit 1\n"
            + "cat > \"\(skillDirectory)/SKILL.md.tmp\" <<'ARGOS_SECRET_SKILL'\n\(skillContent)ARGOS_SECRET_SKILL\n"
            + "mv -f \"\(skillDirectory)/SKILL.md.tmp\" \"\(skillDirectory)/SKILL.md\"\n"
        )
    }

    /// Una operación de la app (ver `SecretRemoteOperation`): `set --` con sus argumentos
    /// (ninguno es secreto) y el script, con plazo en el servidor.
    static func command(arguments: [String], seconds: Int = 45) -> String {
        let set = "set -- " + arguments.map(ShellQuoting.singleQuoted).joined(separator: " ")
        return RemoteTimeout.wrap(set + "\n" + applyScript, seconds: seconds)
    }

    // MARK: - Contenido

    /// Sección `secrets` del sondeo (sin salto final: se une con `; `).
    static let pollSection = #"""
    d="$HOME/.config/argos/secrets"
    if [ -d "$d" ] && [ ! -L "$d" ]; then
      printf 'now %s\n' "$(date +%s)"
      for f in "$d"/req/*.req; do
        [ -f "$f" ] || continue
        i=${f##*/}; i=${i%.req}
        case "$i" in ''|-*|*[!a-z0-9-]*) continue ;; esac
        [ -e "$d/req/$i.res" ] && continue
        awk -v i="$i" 'NR <= 20 { print "R\t" i "\t" $0 }' "$f"
      done
      for f in "$d"/box/*.meta; do
        [ -f "$f" ] || continue
        i=${f##*/}; i=${i%.meta}
        case "$i" in ''|-*|*[!a-z0-9-]*) continue ;; esac
        [ -f "$d/box/$i.val" ] || continue
        awk -v i="$i" 'NR <= 20 { print "B\t" i "\t" $0 }' "$f"
      done
      if [ -f "$d/placements.tsv" ]; then
        t=$(printf '\t'); c=0
        while IFS="$t" read -r v n p x s dv o; do
          [ "$v" = v1 ] || continue
          c=$((c + 1)); [ "$c" -gt 200 ] && break
          case "$n" in ''|[0-9]*|*[!A-Za-z0-9_]*) continue ;; esac
          case "$x" in
            env:*) q="$p/${x#env:}" ;;
            file:*) q="$p/${x#file:}" ;;
            systemd:*) q="$d/systemd/${x#systemd:}.env" ;;
            *) q="" ;;
          esac
          st=-
          if [ -n "$q" ]; then
            st=0
            if [ -f "$q" ] && [ ! -L "$q" ]; then
              case "$x" in
                file:*) st=1 ;;
                *) grep -Eq "^[[:space:]]*(export[[:space:]]+)?$n[[:space:]]*=" "$q" 2>/dev/null && st=1 ;;
              esac
            fi
          fi
          case "$o" in ''|[0-9]*|*[!A-Za-z0-9_]*) o=$n ;; esac
          printf 'P\t%s\t%s\t%s\t%s\t%s\t%s\n' "$n" "$p" "$x" "$s" "$st" "$o"
        done < "$d/placements.tsv"
      fi
    fi
    """#

    static let applyScript = #"""
    LC_ALL=C
    export LC_ALL
    umask 077
    d="$HOME/.config/argos/secrets"
    tab=$(printf '\t')
    M='@@argos-secret:'
    fin() { printf '%sstatus %s\n' "$M" "$*"; exit 0; }
    [ -L "$d" ] && fin symlink "$d"
    mkdir -p "$d/tmp" && chmod 700 "$d" "$d/tmp" 2>/dev/null || fin io "$d"
    op=$1; name=$2; root=$3; arg=$4; dev=$5; tok=$6; src=${7:-$2}
    case "$src" in ""|[0-9]*|*[!A-Za-z0-9_]*) src=$name ;; esac
    case "$dev" in *"$tab"*) dev=dispositivo ;; esac
    case "$tok" in *[!a-z0-9]*) fin badarg token ;; esac
    locks=""
    unlock() { for l in $locks; do rmdir "$l" 2>/dev/null; done; locks=""; }
    trap 'unlock' EXIT
    lock() {
      l="$1.argos-lock"; n=0
      until mkdir "$l" 2>/dev/null; do
        if [ -n "$(find "$l" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then rmdir "$l" 2>/dev/null; continue; fi
        n=$((n + 1)); [ "$n" -ge 10 ] && fin locked
        sleep 1
      done
      locks="$locks $l"
    }
    shred_file() {
      [ -f "$1" ] && [ ! -L "$1" ] || { rm -f -- "$1"; return 0; }
      s=$(wc -c < "$1" | tr -d ' ')
      [ -n "$s" ] && [ "$s" -gt 0 ] && dd if=/dev/zero of="$1" bs=1024 count=$(( (s + 1023) / 1024 )) conv=notrunc 2>/dev/null
      rm -f -- "$1"
    }
    # Raíz real del proyecto y destino dentro de ella, sin enlaces simbólicos en el camino.
    confine() {
      cd -- "$root" 2>/dev/null || fin noproject
      r=$(pwd -P)
      case "$1" in */*) rd=${1%/*}; bn=${1##*/} ;; *) rd=""; bn=$1 ;; esac
      if [ -n "$rd" ]; then
        cd -- "$rd" 2>/dev/null || fin nodir "$rd"
        [ "$(pwd -P)" = "$r/$rd" ] || fin symlink "$rd"
        cd -- "$r" || fin noproject
      fi
      f="$r${rd:+/$rd}/$bn"
      [ -L "$f" ] && fin symlink "$1"
      [ ! -e "$f" ] || [ -f "$f" ] || fin notregular "$1"
    }
    G() { git -c core.fsmonitor=false -c core.hooksPath=/dev/null "$@"; }
    report_git() {
      if G -C "$r" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        if G -C "$r" check-ignore -q -- "$1" 2>/dev/null; then gi=ignored; else gi=notignored; fi
        if G -C "$r" ls-files --error-unmatch -- "$1" >/dev/null 2>&1; then tr=1; else tr=0; fi
      else
        gi=norepo; tr=0
      fi
      printf '%sgitignore %s\n%stracked %s\n' "$M" "$gi" "$M" "$tr"
    }
    readline() { l=""; IFS= read -r l || [ -n "$l" ] || fin nostdin; case "$l" in *[!0-7\\]*) fin badvalue ;; esac; }
    # Sustituye (o añade) la línea de NOMBRE en $f con la que llega por stdin.
    edit_env() {
      t="$f.argos-tmp-$tok"; rm -f -- "$t"
      ( set -C; : > "$t" ) 2>/dev/null || fin io "$t"
      inp=/dev/null; [ -f "$f" ] && inp=$f
      printf "$l" | awk -v k="$name" -v mode="$1" '
        function iskey(s,   t) {
          t = s; sub(/^[ \t]+/, "", t)
          if (t ~ /^export[ \t]/) sub(/^export[ \t]+/, "", t)
          if (substr(t, 1, length(k)) != k) return 0
          t = substr(t, length(k) + 1); sub(/^[ \t]+/, "", t)
          return substr(t, 1, 1) == "="
        }
        FNR == NR { nl = $0; next }
        iskey($0) { if (mode == "set" && !done) { print nl; done = 1 }; next }
        { print }
        END { if (mode == "set" && !done) print nl }
      ' - "$inp" > "$t" || { rm -f -- "$t"; fin io "$f"; }
      mv -f -- "$t" "$f" || { rm -f -- "$t"; fin io "$f"; }
      l=""
    }
    # Inventario (solo nombres): v1 NOMBRE PROYECTO DESTINO DESDE DISPOSITIVO ORIGEN-EN-LA-BÓVEDA.
    placement() {
      pf="$d/placements.tsv"; lock "$pf"; tp="$pf.tmp-$tok"
      {
        if [ -f "$pf" ]; then awk -F '\t' -v n="$name" -v p="$root" -v x="$2" '!($1 == "v1" && $2 == n && $3 == p && $4 == x)' "$pf"; fi
        if [ "$1" = add ]; then printf 'v1\t%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$root" "$2" "$(date +%s)" "$dev" "$src"; fi
      } > "$tp" && mv -f -- "$tp" "$pf" || { rm -f -- "$tp"; unlock; fin io "$pf"; }
      unlock
    }
    session_ok() {
      case "$arg" in ''|*:*|*.*) fin badarg session ;; esac
      tmux -u has-session -t "=$arg" 2>/dev/null || fin nosession "$arg"
    }
    case "$op" in
      env|unset-env)
        confine "$arg"
        lock "$f"
        if [ "$op" = env ]; then readline; edit_env set; else [ -f "$f" ] && { l='\170'; edit_env unset; }; fi
        unlock
        if [ "$op" = env ]; then placement add "env:$arg"; report_git "$arg"; else placement del "env:$arg"; fi
        fin ok ;;
      file|unset-file)
        confine "$arg"
        lock "$f"
        if [ "$op" = file ]; then
          readline
          t="$f.argos-tmp-$tok"; rm -f -- "$t"
          ( set -C; printf "$l" > "$t" ) 2>/dev/null || { rm -f -- "$t"; fin io "$f"; }
          l=""
          mv -f -- "$t" "$f" || { rm -f -- "$t"; fin io "$f"; }
        else
          shred_file "$f"
        fi
        unlock
        if [ "$op" = file ]; then placement add "file:$arg"; report_git "$arg"; else placement del "file:$arg"; fi
        fin ok ;;
      systemd|unset-systemd)
        case "$arg" in ''|.*|-*|*[!A-Za-z0-9@._-]*|*..*) fin badarg service ;; esac
        mkdir -p "$d/systemd" && chmod 700 "$d/systemd" || fin io systemd
        f="$d/systemd/$arg.env"
        [ -L "$f" ] && fin symlink "$f"
        lock "$f"
        if [ "$op" = systemd ]; then readline; edit_env set; else [ -f "$f" ] && { l='\170'; edit_env unset; }; fi
        unlock
        if [ "$op" = systemd ]; then
          u="$HOME/.config/systemd/user/$arg.d"
          if mkdir -p "$u" 2>/dev/null && [ ! -e "$u/argos-secrets.conf" ]; then
            printf '[Service]\nEnvironmentFile=-%%h/.config/argos/secrets/systemd/%s.env\n' "$arg" > "$u/argos-secrets.conf"
            systemctl --user daemon-reload >/dev/null 2>&1
          fi
          placement add "systemd:$arg"
        else
          placement del "systemd:$arg"
        fi
        fin ok ;;
      tmux|unset-tmux)
        session_ok
        if [ "$op" = tmux ]; then
          readline
          tf="$d/tmp/tmux-$tok"; rm -f -- "$tf"
          ( set -C; printf "$l" > "$tf" ) 2>/dev/null || { rm -f -- "$tf"; fin io tmux; }
          l=""
          tmux -u source-file "$tf" >/dev/null 2>&1; st=$?
          shred_file "$tf"
          [ "$st" = 0 ] || fin failed tmux
          placement add tmux
        else
          tmux -u set-environment -u -t "=$arg" "$name" >/dev/null 2>&1
          placement del tmux
        fi
        fin ok ;;
      gh|unset-gh)
        cd -- "$root" 2>/dev/null || fin noproject
        command -v gh >/dev/null 2>&1 || fin nogh
        if [ "$op" = gh ]; then
          readline
          e=$(printf "$l" | gh secret set "$name" 2>&1 >/dev/null); st=$?
          l=""
          [ "$st" = 0 ] || fin failed "$(printf '%s' "$e" | tr '\t\n\r' '   ' | cut -c1-200)"
          placement add gh
        else
          e=$(gh secret delete "$name" 2>&1 >/dev/null) || case "$e" in *"404"*|*"Not Found"*|*"not found"*) ;; *) fin failed "$(printf '%s' "$e" | tr '\t\n\r' '   ' | cut -c1-200)" ;; esac
          placement del gh
        fi
        fin ok ;;
      forget)
        placement del "$arg"
        fin ok ;;
      gitignore)
        confine "$arg"
        g="$r/.gitignore"
        [ -L "$g" ] && fin symlink .gitignore
        [ ! -e "$g" ] || [ -f "$g" ] || fin notregular .gitignore
        lock "$g"
        if [ -s "$g" ] && [ -n "$(tail -c 1 "$g")" ]; then printf '\n' >> "$g"; fi
        printf '/%s\n' "$arg" >> "$g" || fin io .gitignore
        unlock
        report_git "$arg"
        fin ok ;;
      deliver)
        case "$name" in ''|-*|*[!a-z0-9-]*) fin badarg id ;; esac
        q="$d/run/$name/fifo"
        [ -p "$q" ] && [ ! -L "$d/run/$name" ] || fin gone
        l=""; IFS= read -r l || [ -n "$l" ] || fin nostdin
        exec 3<>"$q" || fin gone
        printf '%s\n' "$l" >&3
        l=""
        sleep 1
        exec 3>&-
        fin ok ;;
      respond)
        case "$name" in ''|-*|*[!a-z0-9-]*) fin badarg id ;; esac
        [ -f "$d/req/$name.req" ] || fin gone
        t="$d/req/.$name.res.tmp"
        printf '%s\n' "$(printf '%s' "$arg" | tr '\t\n\r' '   ' | cut -c1-300)" > "$t" && mv -f -- "$t" "$d/req/$name.res" || fin io
        fin ok ;;
      dismiss)
        case "$name" in ''|-*|*[!a-z0-9-]*) fin badarg id ;; esac
        rm -f -- "$d/req/$name.req" "$d/req/$name.res"
        fin ok ;;
      box-read)
        case "$name" in ''|-*|*[!a-z0-9-]*) fin badarg id ;; esac
        v="$d/box/$name.val"
        [ -f "$v" ] && [ ! -L "$v" ] || fin gone
        printf '%shex ' "$M"; od -An -v -tx1 "$v" | tr -d ' \n'; printf '\n'
        fin ok ;;
      box-shred)
        case "$name" in ''|-*|*[!a-z0-9-]*) fin badarg id ;; esac
        shred_file "$d/box/$name.val"; rm -f -- "$d/box/$name.meta"
        fin ok ;;
      scan)
        cd -- "$root" 2>/dev/null || fin noproject
        G rev-parse --is-inside-work-tree >/dev/null 2>&1 || fin norepo
        printf '%sscan\n' "$M"
        { G diff --cached --no-color --no-ext-diff; G log -p -n 20 --all --no-color --no-ext-diff; } 2>/dev/null | head -c 4000000
        printf '\n'
        fin ok ;;
    esac
    fin badarg op
    """#

    static let cliScript = #"""
    #!/bin/sh
    # argos-secret v1 — instalado por la app Argos; se reinstala solo.
    # Gestor de secretos de Argos: Claude PIDE credenciales y Argos (en el Mac o el iPhone del
    # usuario, con Face ID) las escribe donde hagan falta. Este script NUNCA imprime un valor.
    #
    # Uso:
    #   argos-secret request NOMBRE --into DESTINO [--reason "..."] [--wait]
    #   argos-secret wait ID
    #   argos-secret exec NOMBRE [NOMBRE...] [--reason "..."] -- orden [args...]
    #   argos-secret save NOMBRE [--reason "..."] [--raw] [--wait]   (el valor, por stdin)
    #   argos-secret generate NOMBRE [--length 48] [--into DESTINO] [--reason "..."] [--wait]
    #   argos-secret list [--all]
    # DESTINO: env (= env:.env), env:RUTA, file:RUTA, tmux, systemd:SERVICIO, gh
    LC_ALL=C
    export LC_ALL
    umask 077
    d="$HOME/.config/argos/secrets"
    rq="$d/req"
    bx="$d/box"
    rn="$d/run"
    tab=$(printf '\t')
    nl='
    '
    tmo=${ARGOS_SECRET_TIMEOUT:-300}
    case "$tmo" in ''|*[!0-9]*) tmo=300 ;; esac
    [ "$tmo" -gt 3600 ] && tmo=3600
    [ "$tmo" -lt 1 ] && tmo=1
    maxpending=20
    maxbytes=65536

    say() { printf '%s\n' "$*"; }
    die() { printf 'argos secret: %s\n' "$*" >&2; exit 2; }

    usage() {
      cat >&2 <<'EOF'
    Uso:
      argos-secret request NOMBRE --into DESTINO [--reason "..."] [--wait]
      argos-secret wait ID
      argos-secret exec NOMBRE [NOMBRE...] [--reason "..."] -- orden [args...]
      argos-secret save NOMBRE [--reason "..."] [--raw] [--wait]     (valor por stdin)
      argos-secret generate NOMBRE [--length 48] [--into DESTINO] [--reason "..."] [--wait]
      argos-secret list [--all]
    DESTINO: env (= env:.env), env:RUTA, file:RUTA, tmux, systemd:SERVICIO, gh
    El valor nunca se imprime ni va en la línea de órdenes.
    EOF
      exit 2
    }

    valid_name() {
      case "$1" in ''|[0-9]*|*[!A-Za-z0-9_]*) return 1 ;; esac
      [ "${#1}" -le 128 ]
    }

    valid_id() {
      case "$1" in ''|-*|*[!a-z0-9-]*) return 1 ;; esac
      [ "${#1}" -ge 8 ] && [ "${#1}" -le 64 ]
    }

    valid_into() {
      case "$1" in
        env|tmux|gh) return 0 ;;
        env:?*|file:?*) case "${1#*:}" in /*|~*|*..*|*"$tab"*|*"$nl"*) return 1 ;; esac; return 0 ;;
        systemd:?*) case "${1#systemd:}" in *[!A-Za-z0-9@._-]*|.*|-*) return 1 ;; esac; return 0 ;;
      esac
      return 1
    }

    clean() { printf '%s' "$1" | tr '\t\n\r' '   ' | cut -c1-300; }

    shred_file() {
      [ -f "$1" ] && [ ! -L "$1" ] || { rm -f -- "$1"; return 0; }
      s=$(wc -c < "$1" | tr -d ' ')
      [ -n "$s" ] && [ "$s" -gt 0 ] && dd if=/dev/zero of="$1" bs=1024 count=$(( (s + 1023) / 1024 )) conv=notrunc 2>/dev/null
      rm -f -- "$1"
    }

    prepare() {
      [ -L "$d" ] && die "$d es un enlace simbólico: Argos no lo usa."
      mkdir -p "$rq" "$bx" "$rn" || die "no se pudo crear $d"
      chmod 700 "$d" "$rq" "$bx" "$rn" 2>/dev/null
      # Lo caducado (más de una hora) se borra; los buzones, sobrescritos.
      find "$rq" -type f \( -name '*.req' -o -name '*.res' -o -name '.*.tmp' \) -mmin +60 -exec rm -f {} + 2>/dev/null
      for f in "$bx"/*.val; do
        [ -f "$f" ] || continue
        [ -n "$(find "$f" -mmin +60 2>/dev/null)" ] || continue
        shred_file "$f"; rm -f -- "${f%.val}.meta"
      done
      for r in "$rn"/*; do
        [ -d "$r" ] || continue
        [ -n "$(find "$r" -maxdepth 0 -mmin +60 2>/dev/null)" ] && rm -rf -- "$r"
      done
      here
    }

    # Carpeta actual: lógica ($PWD, como la ve Argos en sus proyectos) y física (pwd -P).
    here() {
      p=$(pwd -P) || die "no se pudo leer la carpeta actual"
      lp=$p
      case "${PWD:-}" in /*) [ "$(cd -- "$PWD" 2>/dev/null && pwd -P)" = "$p" ] && lp=$PWD ;; esac
      case "$p$lp" in *"$tab"*|*"$nl"*) die "la ruta de la carpeta tiene caracteres no admitidos" ;; esac
    }

    # ¿Está la carpeta actual dentro de $1?
    inside() {
      case "$lp/" in "$1"/*) return 0 ;; esac
      case "$p/" in "$1"/*) return 0 ;; esac
      return 1
    }

    new_id() {
      r=$(od -An -N6 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
      [ -n "$r" ] || r=$$
      printf '%s-%s-%s' "$(date +%s)" "$$" "$r"
    }

    check_pending() {
      n=0
      for f in "$rq"/*.req; do [ -f "$f" ] && n=$((n + 1)); done
      [ "$n" -lt "$maxpending" ] || die "hay $n peticiones pendientes: espera a que el usuario las atienda en Argos."
    }

    # write_req ID OP NOMBRES DESTINO MOTIVO [línea extra]
    write_req() {
      t="$rq/.$1.tmp"
      {
        printf 'v=1\nop=%s\nnames=%s\ninto=%s\nreason=%s\n' "$2" "$3" "$4" "$(clean "$5")"
        printf 'project=%s\nphysical=%s\nhome=%s\ncreated=%s\n' "$lp" "$p" "$HOME" "$(date +%s)"
        if [ -n "$6" ]; then printf '%s\n' "$6"; fi
      } > "$t" && mv -f -- "$t" "$rq/$1.req" || die "no se pudo crear la petición"
    }

    # Espera la respuesta de Argos a ID. 0 hecho, 1 rechazada, 124 sin respuesta a tiempo.
    wait_id() {
      id=$1
      valid_id "$id" || die "id no válido: $id"
      waited=0
      while :; do
        if [ -f "$rq/$id.res" ]; then
          IFS= read -r res < "$rq/$id.res"
          rm -f -- "$rq/$id.res" "$rq/$id.req"
          case "$res" in
            ok*) say "Hecho: Argos lo cumplió${res#ok}."; return 0 ;;
            denied*) say "Rechazado por el usuario o por Argos:${res#denied}"; return 1 ;;
            *) say "Argos no pudo cumplirlo:${res#error}"; return 1 ;;
          esac
        fi
        [ -f "$rq/$id.req" ] || { say "La petición $id ya no existe (caducó o se retiró)."; return 1; }
        if [ "$waited" -ge "$tmo" ]; then
          say "Sin respuesta tras $tmo s: la petición $id sigue pendiente en Argos. Vuelve a esperar con «argos-secret wait $id»."
          return 124
        fi
        sleep 1
        waited=$((waited + 1))
      done
    }

    cmd_request() {
      [ $# -ge 1 ] || usage
      name=$1; shift
      valid_name "$name" || die "nombre no válido: usa una variable de entorno (A-Z, 0-9, _)."
      into=""; reason=""; dowait=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --into) [ $# -ge 2 ] || usage; into=$2; shift 2 ;;
          --reason) [ $# -ge 2 ] || usage; reason=$2; shift 2 ;;
          --wait) dowait=1; shift ;;
          *) die "argumento no reconocido: $1 (el valor de un secreto nunca va aquí)" ;;
        esac
      done
      [ -n "$into" ] || die "falta --into DESTINO"
      valid_into "$into" || die "destino no válido: $into"
      prepare; check_pending
      id=$(new_id)
      write_req "$id" request "$name" "$into" "$reason"
      say "Petición $id enviada: Argos pedirá al usuario $name para $into."
      [ "$dowait" = 1 ] && { wait_id "$id"; return; }
      say "Espera a que se cumpla con: argos-secret wait $id"
    }

    cmd_generate() {
      [ $# -ge 1 ] || usage
      name=$1; shift
      valid_name "$name" || die "nombre no válido: usa una variable de entorno (A-Z, 0-9, _)."
      into=""; reason=""; length=48; dowait=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --into) [ $# -ge 2 ] || usage; into=$2; shift 2 ;;
          --reason) [ $# -ge 2 ] || usage; reason=$2; shift 2 ;;
          --length) [ $# -ge 2 ] || usage; length=$2; shift 2 ;;
          --wait) dowait=1; shift ;;
          *) die "argumento no reconocido: $1" ;;
        esac
      done
      case "$length" in ''|*[!0-9]*) die "longitud no válida" ;; esac
      { [ "$length" -ge 16 ] && [ "$length" -le 256 ]; } || die "la longitud va de 16 a 256"
      [ -z "$into" ] || valid_into "$into" || die "destino no válido: $into"
      prepare; check_pending
      id=$(new_id)
      write_req "$id" generate "$name" "$into" "$reason" "length=$length"
      say "Petición $id enviada: Argos generará $name (no lo verás) y lo guardará en su bóveda${into:+ y en $into}."
      [ "$dowait" = 1 ] && { wait_id "$id"; return; }
      say "Espera a que se cumpla con: argos-secret wait $id"
    }

    cmd_save() {
      [ $# -ge 1 ] || usage
      name=$1; shift
      valid_name "$name" || die "nombre no válido: usa una variable de entorno (A-Z, 0-9, _)."
      reason=""; raw=0; dowait=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --reason) [ $# -ge 2 ] || usage; reason=$2; shift 2 ;;
          --raw) raw=1; shift ;;
          --wait) dowait=1; shift ;;
          *) die "el valor NO va en la línea de órdenes (queda en el historial y en ps): pásalo por la entrada estándar, p. ej. «printf '%s' \"\$VAR\" | argos-secret save $name»." ;;
        esac
      done
      prepare
      id=$(new_id)
      v="$bx/$id.val"
      if [ -t 0 ]; then
        printf 'Valor de %s (no se mostrará): ' "$name" >&2
        stty -echo 2>/dev/null
        IFS= read -r line
        st=$?
        stty echo 2>/dev/null
        printf '\n' >&2
        [ "$st" = 0 ] || [ -n "$line" ] || die "no se leyó ningún valor"
        ( set -C; printf '%s' "$line" > "$v" ) || die "no se pudo crear el buzón"
        line=""
      else
        ( set -C; dd bs=1024 count=65 2>/dev/null > "$v" ) || die "no se pudo crear el buzón"
      fi
      size=$(wc -c < "$v" | tr -d ' ')
      if [ "${size:-0}" -eq 0 ]; then shred_file "$v"; die "valor vacío: no se guardó nada"; fi
      if [ "$size" -gt "$maxbytes" ]; then shred_file "$v"; die "el valor pasa de $maxbytes bytes: no se guardó"; fi
      t="$bx/.$id.tmp"
      {
        printf 'v=1\nop=save\nnames=%s\nraw=%s\nreason=%s\n' "$name" "$raw" "$(clean "$reason")"
        printf 'project=%s\nphysical=%s\nhome=%s\ncreated=%s\nsize=%s\n' "$lp" "$p" "$HOME" "$(date +%s)" "$size"
      } > "$t" && mv -f -- "$t" "$bx/$id.meta" || { shred_file "$v"; die "no se pudo crear el buzón"; }
      say "Guardado en el buzón $id: Argos lo pasará a su bóveda como $name y lo borrará del servidor. No lo vuelvas a imprimir ni a guardar en otro sitio."
      [ "$dowait" = 1 ] || return 0
      waited=0
      while [ -f "$v" ]; do
        [ "$waited" -ge "$tmo" ] && { say "Argos aún no lo recogió (¿está abierta?). Seguirá en el buzón una hora."; return 124; }
        sleep 1; waited=$((waited + 1))
      done
      say "Argos lo recogió: $name ya está en la bóveda."
    }

    cmd_exec() {
      names=""; reason=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --) shift; break ;;
          --reason) [ $# -ge 2 ] || usage; reason=$2; shift 2 ;;
          *) valid_name "$1" || die "nombre no válido: $1"
             case " $names " in *" $1 "*) ;; *) names="${names:+$names }$1" ;; esac
             shift ;;
        esac
      done
      [ -n "$names" ] || usage
      [ $# -ge 1 ] || die "falta la orden tras «--»"
      prepare; check_pending
      id=$(new_id)
      run="$rn/$id"
      mkdir -m 700 "$run" && mkfifo -m 600 "$run/fifo" || die "no se pudo preparar la entrega"
      fifo="$run/fifo"
      write_req "$id" exec "$names" exec "$reason" "cmd=$(clean "$*")"
      printf 'argos secret: esperando a que el usuario apruebe %s en Argos (hasta %s s)…\n' "$names" "$tmo" >&2
      # Vigilante: abre el FIFO en lectura y escritura (nunca se bloquea) y lo MANTIENE abierto,
      # así el lector nunca espera a un escritor que ya no existe. Cuenta el plazo con el reloj
      # (un `sleep` largo puede retrasarse mucho con el equipo cargado), termina si el padre
      # muere y, al vencer, escribe «timeout». Se le mata, con su `sleep 1`, al acabar.
      parent=$$
      (
        exec 3<>"$fifo" || exit 0
        s=""
        trap 'kill "$s" 2>/dev/null; exit 0' TERM
        end=$(( $(date +%s) + tmo ))
        while [ "$(date +%s)" -lt "$end" ]; do
          kill -0 "$parent" 2>/dev/null || exit 0
          sleep 1 & s=$!
          wait "$s"
        done
        printf 'timeout\n' >&3
      ) &
      w=$!
      trap 'kill "$w" 2>/dev/null; rm -rf -- "$run"; rm -f -- "$rq/$id.req"' EXIT
      trap 'exit 130' INT TERM HUP
      line=""
      IFS= read -r line < "$fifo"
      kill "$w" 2>/dev/null
      rm -rf -- "$run"; rm -f -- "$rq/$id.req" "$rq/$id.res"
      trap - EXIT
      st=${line%% *}
      case "$line" in *' '*) rest=${line#* } ;; *) rest="" ;; esac
      case "$st" in
        ok) ;;
        denied) line=""; die "rechazado:${rest:+ $rest}" ;;
        timeout) die "sin respuesta del usuario en $tmo s: no se ejecutó nada" ;;
        *) line=""; die "Argos no pudo entregar los secretos${rest:+: $rest}" ;;
      esac
      got=""
      while [ -n "$rest" ]; do
        n=${rest%% *}; rest=${rest#"$n"}; rest=${rest# }
        v=${rest%% *}; rest=${rest#"$v"}; rest=${rest# }
        valid_name "$n" || die "entrega no válida"
        case " $names " in *" $n "*) ;; *) die "entrega no válida" ;; esac
        case "$v" in ''|*[!0-7\\]*) die "entrega no válida" ;; esac
        val=$(printf "$v"; printf x)
        val=${val%x}
        export "$n=$val"
        got="$got $n"
      done
      line=""; v=""; val=""; rest=""
      for n in $names; do
        case "$got " in *" $n "*) ;; *) die "falta $n en la entrega" ;; esac
      done
      exec "$@"
    }

    fmt_time() {
      date -d "@$1" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$1" '+%Y-%m-%d %H:%M' 2>/dev/null || printf '%s' "$1"
    }

    cmd_list() {
      all=0
      [ "${1:-}" = "--all" ] && all=1
      here
      pf="$d/placements.tsv"
      if [ "$all" = 1 ]; then scope="en este servidor"; else scope="para $lp"; fi
      say "Secretos que Argos escribió $scope (solo nombres; nunca valores):"
      found=0
      if [ -f "$pf" ]; then
        while IFS="$tab" read -r ver n pj x since dev src; do
          [ "$ver" = v1 ] || continue
          if [ "$all" = 0 ]; then inside "$pj" || continue; fi
          found=1
          printf '  %-28s %-28s desde %s%s\n' "$n" "$x" "$(fmt_time "$since")" "$( [ "$all" = 1 ] && printf '  (%s)' "$pj")"
        done < "$pf"
      fi
      [ "$found" = 1 ] || say "  (ninguno)"
      say "Peticiones pendientes:"
      found=0
      for f in "$rq"/*.req; do
        [ -f "$f" ] || continue
        i=${f##*/}; i=${i%.req}
        nm=$(sed -n 's/^names=//p' "$f" | head -n 1)
        it=$(sed -n 's/^into=//p' "$f" | head -n 1)
        op=$(sed -n 's/^op=//p' "$f" | head -n 1)
        pj=$(sed -n 's/^project=//p' "$f" | head -n 1)
        if [ "$all" = 0 ]; then inside "$pj" || continue; fi
        found=1
        st="esperando al usuario"
        [ -f "$rq/$i.res" ] && st="respondida (léela con «argos-secret wait $i»)"
        printf '  %s  %s %s -> %s  (%s)\n' "$i" "$op" "$nm" "${it:-bóveda}" "$st"
      done
      [ "$found" = 1 ] || say "  (ninguna)"
      n=0
      for f in "$bx"/*.meta; do [ -f "$f" ] && n=$((n + 1)); done
      [ "$n" = 0 ] || say "Valores guardados pendientes de que Argos los recoja: $n"
    }

    [ $# -ge 1 ] || usage
    sub=$1; shift
    case "$sub" in
      request) cmd_request "$@" ;;
      wait) [ $# -eq 1 ] || usage; prepare; wait_id "$1" ;;
      exec) cmd_exec "$@" ;;
      save) cmd_save "$@" ;;
      generate) cmd_generate "$@" ;;
      list) cmd_list "$@" ;;
      help|-h|--help) usage ;;
      *) usage ;;
    esac

    """#

    static let skillContent = #"""
    ---
    name: argos-secretos
    description: Credenciales sin verlas a través de la app Argos (gestor de secretos con Face ID). Úsala SIEMPRE que una tarea necesite una API key, token, contraseña, clave de base de datos, archivo de credenciales (service-account.json, .npmrc…) o un .env; cuando debas ejecutar algo que necesita una credencial (deploy, migraciones, llamadas a una API); cuando crees una clave en un servicio y tengas que guardarla; o cuando haga falta generar un secreto fuerte (JWT_SECRET, contraseña de BD). Nunca pidas al usuario que pegue un secreto en el chat.
    ---

    <!-- argos-secret v1 — instalado por la app Argos; se reinstala solo. -->

    # Secretos con Argos

    El usuario trabaja contigo desde **Argos** (app de Mac/iPhone/iPad que se conecta a este
    servidor por SSH). Argos guarda sus secretos en el Llavero de su dispositivo, protegidos con
    Face ID / Touch ID, y los escribe en este servidor solo cuando él lo aprueba. **Tú nunca ves
    los valores**, y así debe seguir:

    - **Nunca pidas al usuario que pegue un secreto en el chat.** Usa `argos-secret`.
    - Nunca imprimas, leas en voz alta, copies ni registres el valor de un secreto (no hagas
      `cat .env`, `echo $TOKEN`, `env`, `printenv`, ni lo pases como argumento de una orden).
    - Si un valor llega a tus manos (p. ej. lo acabas de crear en un servicio), guárdalo en la
      bóveda con `save` y olvídalo: no lo repitas en la respuesta ni en archivos.

    La herramienta está en `~/.config/argos/bin/argos-secret` (si no existe, el usuario debe abrir
    este servidor en Argos para que se instale).

    ## Pedir un secreto donde haga falta

    ```sh
    ~/.config/argos/bin/argos-secret request STRIPE_KEY --into env:.env --reason "Pagos en local" --wait
    ```

    Argos avisa al usuario («Claude pide STRIPE_KEY para el proyecto X → .env»); él aprueba con
    Face ID y elige el valor de su bóveda. `--wait` espera (5 min como mucho) y dice si se cumplió;
    sin `--wait`, imprime un id para `argos-secret wait ID`. Destinos (`--into`), relativos a la
    carpeta actual y siempre dentro del proyecto:

    | Destino | Qué hace |
    |---|---|
    | `env` o `env:RUTA` | Escribe `NOMBRE=valor` en `.env` (o `.env.local`, `config/.env`…), 0600; conserva el resto. |
    | `file:RUTA` | Archivo de credenciales completo (`service-account.json`, `.npmrc`…), 0600. |
    | `tmux` | Entorno de la sesión tmux del proyecto (las ventanas nuevas lo heredan; no toca disco). |
    | `systemd:SERVICIO` | EnvironmentFile del servicio de usuario (`~/.config/argos/secrets/systemd/`); reinícialo tú después. |
    | `gh` | Secret de GitHub Actions del repositorio (`gh secret set`, valor por stdin). |

    Argos comprueba si el archivo está en `.gitignore` y se lo dice al usuario. No añadas a git
    ningún archivo con secretos.

    ## Ejecutar algo con el secreto, sin dejarlo en disco

    ```sh
    ~/.config/argos/bin/argos-secret exec DATABASE_URL --reason "Migraciones" -- npm run migrate
    ~/.config/argos/bin/argos-secret exec AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY -- ./deploy.sh
    ```

    La orden recibe las variables en su entorno; no quedan en disco, ni en `ps`, ni en el
    historial. Prefiere `exec` a escribir un `.env` cuando solo haga falta para una orden. No
    muestres la salida si la orden pudiera imprimir el secreto.

    ## Guardar un secreto nuevo (tú lo tienes, el usuario aún no)

    ```sh
    printf '%s' "$NUEVA_CLAVE" | ~/.config/argos/bin/argos-secret save NOMBRE --reason "API key creada en Resend"
    ```

    El valor va SIEMPRE por la entrada estándar (rechaza el argumento). Argos lo pasa a la bóveda
    y lo borra del servidor; después pide inyectarlo con `request`. Desde ese momento, no lo
    vuelvas a usar directamente.

    ## Generar un secreto fuerte

    ```sh
    ~/.config/argos/bin/argos-secret generate JWT_SECRET --length 64 --into env:.env --wait
    ```

    Lo genera Argos en el dispositivo (ni tú ni el usuario lo veis), lo guarda en la bóveda y lo
    inyecta si das `--into`.

    ## Ver qué hay

    ```sh
    ~/.config/argos/bin/argos-secret list        # este proyecto: nombres, destinos y desde cuándo
    ~/.config/argos/bin/argos-secret list --all  # todo el servidor
    ```

    Solo nombres, nunca valores. Si una petición se rechaza o caduca, explícaselo al usuario y no
    insistas en bucle (Argos limita las peticiones por hora).

    """#
}
