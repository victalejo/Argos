//
//  ClaudeAskCLI.swift
//  ArgosCore
//
//  El comando `~/.config/argos/bin/argos` que Argos instala en el SERVIDOR (POSIX sh), con
//  tres subcomandos: `argos notify` (un aviso sin esperar, con tope por proyecto: ver
//  `ClaudeNote`), `argos show` (un archivo para Vista Rápida o dos imágenes antes/después,
//  copiados a `notify/<id>.d/`, con el mismo tope) y `argos ask`, con el que Claude Code (en tmux, en un agente persistente o
//  en un encargo) pregunta al usuario en vez de pararse:
//
//      argos ask "¿Borro la tabla vieja o la migro?" --option Migrar --option Borrar \
//          --option Esperar --default Esperar --timeout 30m [--context "texto breve"]
//
//  Crea `~/.config/argos/asks/<id>/meta` (clave=valor, una por línea; ver `ClaudeAsk`),
//  espera a que aparezca `answer` y escribe la respuesta por stdout. El plazo se recorta a
//  [5 min, 8 h] (sin plazo, 30 min). `answer` se crea con `ln` (atómico y falla si ya
//  existe): la app (respuesta del usuario) y el propio script (plazo vencido → opción por
//  defecto) compiten por crearlo y gana uno solo.
//
//  El Bash de Claude Code corta las órdenes a los 10 min como mucho, así que se espera por
//  tramos (`ARGOS_ASK_CHUNK`, 540 s): pasado un tramo sin respuesta sale con 4 y Claude
//  sigue con `argos ask --wait <id>`. Mientras espera, renueva `alive`: la app solo enseña
//  las preguntas con alguien esperando (renovado hace menos de 3 min).
//
//  Códigos de salida: 0 respondió el usuario · 3 venció el plazo (se imprime la opción por
//  defecto) · 4 sigue pendiente (vuelve a esperar) · 2 uso incorrecto · 1 otro error.
//

import Foundation

enum ClaudeAskCLI {

    /// Versión del comando y de la skill: se reinstalan si la instalada es otra.
    static let toolVersion = "argos-cli v2"

    static let binRelativePath = ".config/argos/bin/argos"
    static let asksRelativePath = ".config/argos/asks"
    static let skillRelativeDir = ".claude/skills/argos-preguntar"

    /// Plazo (segundos): por defecto, mínimo y máximo.
    static let defaultTimeout = 30 * 60
    static let minTimeout = 5 * 60
    static let maxTimeout = 8 * 60 * 60

    /// Límites de lo que se guarda (caracteres).
    static let maxQuestion = 500
    static let maxContext = 1000
    static let maxOption = 80
    static let maxOptions = 8
    static let maxAnswer = 2000

    enum ExitCode {
        static let answered: Int32 = 0
        static let expired: Int32 = 3
        static let pending: Int32 = 4
        static let usage: Int32 = 2
    }

    /// Instala (o actualiza) el comando y, si hay `~/.claude`, la skill. Idempotente: si
    /// ambos están en la versión actual no escribe nada. Escribe en un temporal y lo
    /// coloca con `mv` (el Mac y el iPhone pueden instalar a la vez).
    static var installCommand: String {
        let version = ShellQuoting.singleQuoted(toolVersion)
        return ShellQuoting.posixShell(
            "b=\"$HOME/\(binRelativePath)\"; s=\"$HOME/\(skillRelativeDir)\"\n"
            + "ok=1; grep -qs \(version) \"$b\" || ok=0\n"
            + "if [ -d \"$HOME/.claude\" ] && ! grep -qs \(version) \"$s/SKILL.md\"; then ok=0; fi\n"
            + "[ \"$ok\" = 1 ] && exit 0\n"
            + "mkdir -p \"${b%/*}\" || exit 1\n"
            + "cat > \"$b.tmp.$$\" <<'ARGOS_CLI_SCRIPT'\n\(script)ARGOS_CLI_SCRIPT\n"
            + "chmod 755 \"$b.tmp.$$\" && mv -f \"$b.tmp.$$\" \"$b\" || { rm -f \"$b.tmp.$$\"; exit 1; }\n"
            + "[ -d \"$HOME/.claude\" ] || exit 0\n"
            + "mkdir -p \"$s\" || exit 1\n"
            + "cat > \"$s/SKILL.md.tmp.$$\" <<'ARGOS_CLI_SKILL'\n\(ClaudeAskSkill.content)ARGOS_CLI_SKILL\n"
            + "mv -f \"$s/SKILL.md.tmp.$$\" \"$s/SKILL.md\" || { rm -f \"$s/SKILL.md.tmp.$$\"; exit 1; }\n"
        )
    }

    /// El script `argos` (POSIX sh: dash, bash, el sh de macOS).
    static let script = #"""
    #!/bin/sh
    # \#(toolVersion) — instalado por la app Argos; se reinstala solo.
    #
    # argos ask "PREGUNTA" --option A --option B --default B [--timeout 30m] [--context "TEXTO"]
    #   Pregunta al usuario en Argos (Mac, iPhone/iPad) y espera su respuesta.
    #   --timeout: 90s, 30m, 2h o minutos sin unidad; se recorta a 5 min..8 h (sin él, 30 min).
    #   --default: obligatoria; la opción segura que se usa si nadie responde a tiempo.
    # argos ask --wait ID
    #   Sigue esperando una pregunta ya hecha (tras salir con 4).
    # argos notify "TEXTO" [--urgent] [--title "TÍTULO"]
    #   Avisa al usuario sin esperar (urgente: suena; normal: a su bandeja). Sale con 0 y
    #   dice si el tope del proyecto lo rebajó a normal o lo agrupó.
    # argos show ARCHIVO [--title T] [--note TEXTO] | argos show --compare ANTES DESPUÉS
    #   Enseña un archivo (Vista Rápida) o dos imágenes (antes/después) en Argos. Cuenta en
    #   el mismo tope que notify. Hasta 20 MB por archivo.
    # argos status [uso|mirando|memoria] [--json] [--necesito 2G]
    #   Consulta rápida (≤ 2 s, solo lectura, siempre sale con 0): uso de Claude y
    #   presupuesto del proyecto, si el usuario está mirando y memoria del servidor.
    #
    # Escribe la respuesta por stdout. Códigos de salida:
    #   0 respondió el usuario         3 venció el plazo: se imprime la opción por defecto
    #   4 sigue pendiente: vuelve a llamar con «argos ask --wait ID»
    #   2 uso incorrecto               1 otro error
    umask 077
    base="$HOME/.config/argos/asks"
    nl='
    '
    tab=$(printf '\t')

    cmd=$1
    die() { echo "argos $cmd: $1" >&2; exit "${2:-2}"; }

    # Cerrojo con mkdir (uno de más de un minuto es de alguien que murió). `unlock` lo suelta.
    lock() {
      lk=$1; i=0
      find "$lk" -maxdepth 0 -mmin +1 -exec rmdir {} \; 2>/dev/null
      while ! mkdir "$lk" 2>/dev/null; do
        i=$((i + 1)); [ "$i" -ge 10 ] && { lk=""; return 1; }; sleep 1
      done
    }
    unlock() { [ -n "$lk" ] && rmdir "$lk" 2>/dev/null; lk=""; }

    # Una línea, sin caracteres de control, como mucho $2 caracteres.
    clean() {
      printf '%s' "$1" | tr '\t\n\r' '   ' | tr -d '\000-\010\013\014\016-\037\177' | cut -c "1-$2"
    }

    # Valor de la clave $2 en el archivo clave=valor $1.
    field() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }

    num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ ${#1} -le 12 ]; }

    # Plazo en segundos, recortado a [300, 28800].
    seconds() {
      v=$1
      n=${v%[smhSMH]}; u=${v#"$n"}
      case "$n" in ''|*[!0-9]*) return 1 ;; esac
      [ ${#n} -le 6 ] || return 1
      case "$u" in
        s|S) s=$n ;;
        h|H) s=$((n * 3600)) ;;
        *) s=$((n * 60)) ;;
      esac
      [ "$s" -lt 300 ] && s=300
      [ "$s" -gt 28800 ] && s=28800
      echo "$s"
    }

    timed() { if command -v timeout >/dev/null 2>&1; then timeout 5 "$@"; else "$@"; fi; }

    # Anota el final en el historial (para el resumen de la mañana). Con cerrojo.
    note_end() {
      h="$base/history"
      lock "$base/.lock"
      printf '%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$1" "$2" "$(clean "$3" 200)" "$(clean "$4" 200)" >> "$h"
      if [ "$(wc -l < "$h")" -gt 400 ]; then
        tail -n 200 "$h" > "$h.tmp.$$" && mv -f "$h.tmp.$$" "$h"
      fi
      unlock
    }

    # Crea `answer` con ln (atómico; falla si alguien respondió antes).
    claim() {
      d=$1
      { printf 'v=1\nby=%s\nat=%s\n' "$2" "$(date +%s)"; printf 'text=%s\n' "$3"; [ -n "$4" ] && printf 'note=%s\n' "$4"; } > "$d/answer.tmp.$$" || return 1
      if ln "$d/answer.tmp.$$" "$d/answer" 2>/dev/null; then rm -f "$d/answer.tmp.$$"; return 0; fi
      rm -f "$d/answer.tmp.$$"; return 1
    }

    # Espera la respuesta de la pregunta $1 (como mucho un tramo).
    wait_for() {
      id=$1; d="$base/$id"
      exp=$(field "$d/meta" expires); num "$exp" || die "pregunta dañada: $id" 1
      def=$(field "$d/meta" default)
      q=$(field "$d/meta" question)
      chunk=${ARGOS_ASK_CHUNK:-540}
      num "$chunk" && [ "$chunk" -ge 1 ] || chunk=540
      start=$(date +%s); beat=0
      while :; do
        if [ -f "$d/answer" ]; then
          by=$(field "$d/answer" by); text=$(field "$d/answer" text)
          rm -f "$d/alive"
          if [ "$by" = timeout ]; then
            echo "Sin respuesta a tiempo: se usó «$text»." >&2
            printf '%s\n' "$text"; exit 3
          fi
          note_end "$id" user "$text" "$q"
          printf '%s\n' "$text"; exit 0
        fi
        now=$(date +%s)
        if [ "$now" -ge "$exp" ]; then
          if claim "$d" timeout "$def" "sin respuesta, se usó $def"; then
            note_end "$id" timeout "$def" "$q"
            rm -f "$d/alive"
            echo "Sin respuesta a tiempo: se usó «$def»." >&2
            printf '%s\n' "$def"; exit 3
          fi
          continue
        fi
        if [ $((now - start)) -ge "$chunk" ]; then
          echo "Aún sin respuesta. Sigue esperando con: ~/.config/argos/bin/argos ask --wait $id" >&2
          printf 'ARGOS_ASK_PENDING %s\n' "$id"; exit 4
        fi
        if [ $((now - beat)) -ge 20 ]; then : > "$d/alive"; beat=$now; fi
        sleep 1
      done
    }

    # Agente persistente de Argos que ejecuta esto (su claude es un antepasado).
    find_agent() {
      p=$$; i=0
      while [ "$i" -lt 25 ] && num "$p" && [ "$p" -gt 1 ]; do
        for f in "$HOME"/.config/argos/agents/*/pid; do
          [ -f "$f" ] || continue
          if [ "$(head -n 1 "$f" 2>/dev/null)" = "$p" ]; then a=${f%/pid}; echo "${a##*/}"; return 0; fi
        done
        p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' '); i=$((i + 1))
      done
      return 1
    }

    # Encargo en curso en este panel o en este agente.
    find_task() {
      for t in "$HOME"/.config/argos/tasks/*/*/; do
        t=${t%/}
        [ "$(cat "$t/state" 2>/dev/null)" = running ] || continue
        if { [ -n "$1" ] && [ "$(cat "$t/pane" 2>/dev/null)" = "$1" ]; } \
          || { [ -n "$2" ] && grep -qxF "agent=$2" "$t/meta" 2>/dev/null; }; then
          echo "${t#"$HOME/.config/argos/tasks/"}"; return 0
        fi
      done
      return 1
    }

    # Desde dónde se habla: panel, sesión y ventana de tmux, agente y encargo.
    where() {
      pane=""; session=""; window=""
      case "$TMUX_PANE" in
        %[0-9]*)
          pane=$(clean "$TMUX_PANE" 16)
          if command -v tmux >/dev/null 2>&1; then
            info=$(timed tmux -u display-message -p -t "$pane" "#{session_name}$tab#{window_index}" 2>/dev/null | head -n 1)
            session=$(clean "${info%%"$tab"*}" 200); window=${info##*"$tab"}
            num "$window" || window=""
          fi ;;
      esac
      agent=$(find_agent) || agent=""
      task=$(find_task "$pane" "$agent") || task=""
    }

    origin_lines() {
      printf 'dir=%s\npane=%s\nsession=%s\nwindow=%s\n' "$(clean "$PWD" 1000)" "$pane" "$session" "$window"
      printf 'agent=%s\ntask=%s\n' "$(clean "$agent" 64)" "$(clean "$task" 300)"
    }

    ask() {
      q=""; opts=""; n=0; def=""; to=""; ctx=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --option|-o)
            [ $# -ge 2 ] || die "falta el texto de --option"
            o=$(clean "$2" 80); shift 2
            [ -n "$o" ] || continue
            case "$nl$opts" in *"$nl$o$nl"*) continue ;; esac
            if [ "$n" -ge 8 ]; then echo "argos ask: como mucho 8 opciones; se ignora «$o»" >&2; continue; fi
            opts="$opts$o$nl"; n=$((n + 1)) ;;
          --default|-d) [ $# -ge 2 ] || die "falta el texto de --default"; def=$(clean "$2" 80); shift 2 ;;
          --timeout|-t) [ $# -ge 2 ] || die "falta el plazo de --timeout"; to=$2; shift 2 ;;
          --context|-c) [ $# -ge 2 ] || die "falta el texto de --context"; ctx=$(clean "$2" 1000); shift 2 ;;
          --) shift; [ $# -gt 0 ] && { [ -z "$q" ] || die "solo se admite una pregunta"; q=$(clean "$1" 500); shift; } ;;
          -*) die "opción desconocida: $1" ;;
          *) [ -z "$q" ] || die "solo se admite una pregunta (entrecomíllala)"; q=$(clean "$1" 500); shift ;;
        esac
      done
      [ -n "$(printf '%s' "$q" | tr -d ' ')" ] || die "falta la pregunta"
      [ -n "$(printf '%s' "$def" | tr -d ' ')" ] || die "falta --default: la opción segura si nadie responde"
      case "$nl$opts" in
        "$nl") ;;
        *"$nl$def$nl"*) ;;
        *) opts="$opts$def$nl" ;;
      esac
      if [ -z "$to" ]; then secs=1800; else secs=$(seconds "$to") || die "plazo no válido: $to (usa 90s, 30m o 2h)"; fi

      where
      mkdir -p "$base" || die "no se pudo crear $base" 1
      # Las de hace más de una semana sobran.
      find "$base" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*-*' -mtime +7 -exec rm -rf {} + 2>/dev/null
      r=$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
      case "$r" in ????????) ;; *) r=$(printf '%08x' "$$") ;; esac
      id="$(date +%s)-$r"; d="$base/$id"
      mkdir "$d" || die "no se pudo crear la pregunta" 1
      now=$(date +%s)
      {
        printf 'v=1\nquestion=%s\n' "$q"
        printf '%s' "$opts" | while IFS= read -r o; do printf 'option=%s\n' "$o"; done
        printf 'default=%s\ncontext=%s\n' "$def" "$ctx"
        printf 'created=%s\nexpires=%s\ntimeout=%s\n' "$now" "$((now + secs))" "$secs"
        origin_lines
      } > "$d/meta.tmp" && : > "$d/alive" && mv -f "$d/meta.tmp" "$d/meta" || die "no se pudo guardar la pregunta" 1
      echo "Pregunta enviada a Argos (id $id). Esperando respuesta hasta $((secs / 60)) min; si no llega, «$def»." >&2
      wait_for "$id"
    }

    # Avisos al usuario (sin esperar): `notify` (texto) y `show` (archivos para Vista
    # Rápida). Tope por proyecto, en el servidor: 3 urgentes por hora (los demás van como
    # normales) y 20 al día entre avisos y archivos (los demás se agrupan en un solo aviso).
    nbase="$HOME/.config/argos/notify"

    # Publica un aviso: $1 tipo (notice|show), $2 nivel, $3 título, $4 texto y, en `show`,
    # los archivos ya validados en $files (uno por línea). Sale del script.
    post() {
      kind=$1; level=$2; title=$3; text=$4
      where
      top=$(timed git rev-parse --show-toplevel 2>/dev/null | head -n 1)
      case "$top" in /*) ;; *) top=$PWD ;; esac
      top=$(clean "$top" 1000)
      pkey=$(printf '%08x' "$(printf '%s' "$top" | cksum | cut -d ' ' -f 1)")
      pname=$(clean "${top##*/}" 80); [ -n "$pname" ] || pname=$top
      mkdir -p "$nbase" || die "no se pudo crear $nbase" 1
      # Caducan solos a los 7 días (con sus archivos).
      find "$nbase" -type f \( -name '*.msg' -o -name '*.read' \) -mtime +7 -exec rm -f {} + 2>/dev/null
      find "$nbase" -mindepth 1 -maxdepth 1 -type d -name '*.d' -mtime +7 -exec rm -rf {} + 2>/dev/null
      lock "$nbase/.lock"
      now=$(date +%s); day=$((now - now % 86400)); hour=$((now - 3600))
      urgent=0; total=0
      for f in "$nbase"/*.msg; do
        [ -f "$f" ] || continue
        [ "$(field "$f" project)" = "$pkey" ] || continue
        case "$(field "$f" kind)" in notice|show) ;; *) continue ;; esac
        c=$(field "$f" created); num "$c" || continue
        [ "$c" -ge "$day" ] && total=$((total + 1))
        [ "$c" -ge "$hour" ] && [ "$(field "$f" level)" = urgent ] && urgent=$((urgent + 1))
      done
      if [ "$total" -ge 20 ]; then
        id="$day-$pkey"; f="$nbase/$id.msg"
        n=$(field "$f" count); num "$n" || n=0; n=$((n + 1))
        c=$(field "$f" created); num "$c" || c=$now
        {
          printf 'v=1\nkind=more\nlevel=normal\ncount=%s\ntitle=%s\ntext=%s\n' "$n" "$title" "$text"
          printf 'created=%s\nupdated=%s\nproject=%s\nname=%s\n' "$c" "$now" "$pkey" "$pname"
          origin_lines
        } > "$f.tmp.$$" && mv -f "$f.tmp.$$" "$f" || { rm -f "$f.tmp.$$"; unlock; die "no se pudo guardar el aviso" 1; }
        rm -f "$nbase/$id.read"
        unlock
        extra=""; [ "$kind" = show ] && extra=" (sin el archivo)"
        echo "Tope de 20 avisos al día en este proyecto: se agrupó con los demás en «$n avisos más de $pname»$extra, sin sonido. No envíes más avisos hoy salvo algo grave."
        exit 0
      fi
      down=0
      if [ "$level" = urgent ] && [ "$urgent" -ge 3 ]; then level=normal; down=1; fi
      r=$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
      case "$r" in ????????) ;; *) r=$(printf '%08x' "$$") ;; esac
      id="$now-$r"; f="$nbase/$id.msg"
      att=""
      if [ "$kind" = show ]; then
        # Copia de los archivos: la app solo lee de aquí (nunca rutas de fuera).
        mkdir "$nbase/$id.d" || { unlock; die "no se pudo guardar el archivo" 1; }
        i=0
        while IFS= read -r src; do
          [ -n "$src" ] || continue
          i=$((i + 1)); ext=$(ext_of "$src")
          cp "$src" "$nbase/$id.d/$i.$ext" 2>/dev/null || { rm -rf "$nbase/$id.d"; unlock; die "no se pudo copiar $src" 1; }
          att="${att}file=$i.$ext$tab$(wc -c < "$nbase/$id.d/$i.$ext" | tr -d ' ')$tab$(clean "${src##*/}" 120)$nl"
        done <<EOF
    $files
    EOF
      fi
      {
        printf 'v=1\nkind=%s\nlevel=%s\ndowngraded=%s\ntitle=%s\ntext=%s\n' "$kind" "$level" "$down" "$title" "$text"
        [ -n "$compare" ] && printf 'compare=1\n'
        printf '%s' "$att"
        printf 'created=%s\nproject=%s\nname=%s\n' "$now" "$pkey" "$pname"
        origin_lines
      } > "$f.tmp.$$" && mv -f "$f.tmp.$$" "$f" || { rm -f "$f.tmp.$$"; rm -rf "$nbase/$id.d"; unlock; die "no se pudo guardar el aviso" 1; }
      unlock
      what="Aviso"; [ "$kind" = show ] && what="Archivo"
      if [ "$down" = 1 ]; then
        echo "$what enviado como normal (sin sonido), no urgente: ya hubo 3 urgentes en la última hora en este proyecto. No insistas."
      elif [ "$level" = urgent ]; then
        echo "$what enviado como urgente: sonará en los dispositivos del usuario."
      elif [ "$kind" = show ]; then
        echo "Archivo enviado: el usuario lo verá con Vista Rápida desde la bandeja de Argos."
      else
        echo "Aviso enviado a la bandeja de Argos del usuario (sin sonido)."
      fi
      exit 0
    }

    notify() {
      text=""; title=""; level=normal; compare=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --urgent|-u) level=urgent; shift ;;
          --normal) level=normal; shift ;;
          --title) [ $# -ge 2 ] || die "falta el texto de --title"; title=$(clean "$2" 80); shift 2 ;;
          --) shift; [ $# -gt 0 ] && { [ -z "$text" ] || die "solo se admite un texto"; text=$(clean "$1" 300); shift; } ;;
          -*) die "opción desconocida: $1" ;;
          *) [ -z "$text" ] || die "solo se admite un texto (entrecomíllalo)"; text=$(clean "$1" 300); shift ;;
        esac
      done
      [ -n "$(printf '%s' "$text" | tr -d ' ')" ] || die "falta el texto del aviso"
      post notice "$level" "$title" "$text"
    }

    # Extensión en minúsculas (vacía si no tiene).
    ext_of() {
      b=${1##*/}
      case "$b" in *.*) printf '%s' "${b##*.}" | tr 'A-Z' 'a-z' ;; esac
    }

    # ¿Se puede enseñar? Archivo normal, legible, de una extensión conocida y ≤ 20 MB.
    check_file() {
      [ -f "$1" ] && [ -r "$1" ] || die "no existe o no se puede leer: $1"
      [ ! -L "$1" ] || die "no se admiten enlaces simbólicos: $1"
      case "$(cd "$(dirname "$1")" 2>/dev/null && pwd -P)/" in
        */.ssh/*|*/.gnupg/*|*/.aws/*|*/.config/argos/*|*/.claude/*) die "esa carpeta es privada: $1" ;;
      esac
      e=$(ext_of "$1")
      case "$e" in
        png|jpg|jpeg|gif|webp|heic|tiff|bmp) ;;
        pdf|txt|md|log|csv|json|html|svg|mov|mp4)
          [ -z "$2" ] || die "--compare solo admite imágenes: $1" ;;
        *) die "tipo no admitido: $1 (imágenes, pdf, txt, md, log, csv, json, html, svg, mov o mp4)" ;;
      esac
      s=$(wc -c < "$1" | tr -d ' ')
      num "$s" || die "no se pudo medir: $1" 1
      [ "$s" -le 20971520 ] || die "demasiado grande (más de 20 MB): $1"
    }

    show() {
      text=""; title=""; level=normal; compare=""; files=""; n=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --compare)
            [ $# -ge 3 ] || die "--compare necesita dos imágenes: ANTES DESPUÉS"
            compare=1; files="$2$nl$3"; n=2; shift 3 ;;
          --urgent|-u) level=urgent; shift ;;
          --title) [ $# -ge 2 ] || die "falta el texto de --title"; title=$(clean "$2" 80); shift 2 ;;
          --note|--text) [ $# -ge 2 ] || die "falta el texto de $1"; text=$(clean "$2" 300); shift 2 ;;
          --) shift ;;
          -*) die "opción desconocida: $1" ;;
          *) [ "$n" -eq 0 ] || die "un solo archivo (o --compare ANTES DESPUÉS)"; files=$1; n=1; shift ;;
        esac
      done
      [ "$n" -ge 1 ] || die "falta el archivo"
      [ "$(printf '%s\n' "$files" | wc -l | tr -d ' ')" = "$n" ] || die "nombre de archivo no válido"
      case "$files" in *"$tab"*) die "nombre de archivo no válido" ;; esac
      while IFS= read -r p; do check_file "$p" "$compare"; done <<EOF
    $files
    EOF
      if [ -z "$(printf '%s' "$text" | tr -d ' ')" ]; then
        first=$(printf '%s\n' "$files" | head -n 1); last=$(printf '%s\n' "$files" | tail -n 1)
        if [ -n "$compare" ]; then text="Antes y después: $(clean "${first##*/}" 100) → $(clean "${last##*/}" 100)"
        else text=$(clean "${first##*/}" 300); fi
      fi
      post show "$level" "$title" "$text"
    }

    # Estado para Claude (solo lectura, rápido, nunca falla): uso de Claude y presupuesto,
    # si el usuario está mirando y memoria. `--json`: JSON estable (v=1).
    st_now() { date +%s; }

    # Ventana $1 (five_hour|seven_day) del archivo de límites: «porcentaje reinicio».
    st_window() {
      LC_ALL=C awk -v k="\"$1\"" '
        { s = s $0 }
        END {
          i = index(s, k); if (i == 0) exit
          t = substr(s, i + length(k), 240)
          e = index(t, "}"); if (e > 0) t = substr(t, 1, e)
          p = ""; r = ""
          if (match(t, /"used_percentage":[ ]*[0-9.]+/)) { p = substr(t, RSTART, RLENGTH); sub(/.*:[ ]*/, "", p) }
          if (match(t, /"resets_at":[ ]*[0-9]+/)) { r = substr(t, RSTART, RLENGTH); sub(/.*:[ ]*/, "", r) }
          if (p != "") printf "%d %s\n", p + 0.5, (r == "" ? 0 : r)
        }' "$2" 2>/dev/null
    }

    st_usage() {
      lf="$HOME/.config/argos/claude-limits.json"
      u_age=-1; u5=""; u5r=0; u7=""; u7r=0
      if [ -f "$lf" ]; then
        c=$(head -n 1 "$lf" | tr -dc '0-9' | cut -c1-12)
        num "$c" && u_age=$((now - c))
        set -- $(st_window five_hour "$lf"); u5=${1:-}; u5r=${2:-0}
        set -- $(st_window seven_day "$lf"); u7=${1:-}; u7r=${2:-0}
        # Ventana ya reiniciada: vuelve a 0.
        num "$u5r" && [ "$u5r" -gt 0 ] && [ "$u5r" -le "$now" ] && u5=0
        num "$u7r" && [ "$u7r" -gt 0 ] && [ "$u7r" -le "$now" ] && u7=0
      fi
      top=$(timed git rev-parse --show-toplevel 2>/dev/null | head -n 1)
      case "$top" in /*) ;; *) top=$PWD ;; esac
      bkey=$(printf '%s' "$top" | LC_ALL=C sed 's/[^a-zA-Z0-9]/-/g' | cut -c1-255)
      bf="$HOME/.config/argos/budgets/$bkey"
      b_win=""; b_usd=""; b_block=""
      if [ -f "$bf" ]; then
        b_win=$(field "$bf" window_pct | tr -dc '0-9' | cut -c1-3)
        b_usd=$(field "$bf" daily_usd | tr -dc '0-9.' | cut -c1-10)
        [ -f "$bf.blocked" ] && b_block=$(field "$bf.blocked" kind | tr -dc 'a-z' | cut -c1-10)
      fi
      hi=${u5:-0}; [ -n "$u7" ] && [ "$u7" -gt "$hi" ] && hi=$u7
      if [ "$u_age" -lt 0 ]; then
        advice="sin datos de uso: la statusline de Argos no está puesta (actívala en Argos → Límites)."
      elif [ "$u_age" -gt 1800 ]; then
        advice="sin lectura reciente (hace $((u_age / 60)) min): el uso puede ser otro."
      elif [ -n "$b_block" ]; then
        advice="el presupuesto del proyecto está agotado: no empieces trabajo largo."
      elif [ "$hi" -ge 90 ]; then
        advice="vas al ${hi} %: elige un plan corto y deja lo grande para después del reinicio."
      elif [ "$hi" -ge 75 ]; then
        advice="vas al ${hi} %: evita tareas muy largas o con muchos subagentes."
      else
        advice="hay margen de uso."
      fi
    }

    # Clientes de tmux de la sesión de este panel: segundos desde la última actividad.
    st_watch() {
      t_age=-1; dev=""; w_state=ausente; best=-1; bg=0
      if [ -n "$TMUX_PANE" ] && command -v tmux >/dev/null 2>&1; then
        s=$(timed tmux -u display-message -p -t "$TMUX_PANE" '#{session_name}' 2>/dev/null | head -n 1)
        if [ -n "$s" ]; then
          a=$(timed tmux -u list-clients -t "=$s" -F '#{client_activity}' 2>/dev/null | sort -n | tail -n 1 | tr -dc '0-9')
          num "$a" && t_age=$((now - a))
        fi
      fi
      for f in "$HOME"/.config/argos/presence/*; do
        [ -f "$f" ] || continue
        read -r ts mode name < "$f" 2>/dev/null || continue
        num "$ts" || continue
        age=$((now - ts)); [ "$age" -lt 0 ] && age=0
        [ "$age" -le 900 ] || continue
        case "$mode" in foreground|background) ;; *) continue ;; esac
        name=$(clean "$name" 60); [ -n "$name" ] || name=${f##*/}
        dev="$dev$name$tab$mode$tab$age$nl"
        if [ "$mode" = foreground ]; then
          { [ "$best" -lt 0 ] || [ "$age" -lt "$best" ]; } && best=$age
        elif [ "$age" -le 180 ]; then bg=1; fi
      done
      if { [ "$t_age" -ge 0 ] && [ "$t_age" -lt 120 ]; } || { [ "$best" -ge 0 ] && [ "$best" -lt 120 ]; }; then
        w_state=mirando
      elif [ "$bg" = 1 ] || { [ "$t_age" -ge 0 ] && [ "$t_age" -lt 900 ]; } || [ "$best" -ge 0 ]; then
        w_state=cerca
      fi
    }

    # Tamaño humano → KB (2G, 512M, 300K; sin unidad, MB).
    st_kb() {
      v=$(printf '%s' "$1" | tr 'a-z' 'A-Z' | tr -d ' B')
      n=${v%[KMGT]}; u=${v#"$n"}
      case "$n" in ''|*[!0-9]*) return 1 ;; esac
      [ ${#n} -le 7 ] || return 1
      case "$u" in K) echo "$n" ;; G) echo $((n * 1048576)) ;; T) echo $((n * 1073741824)) ;; *) echo $((n * 1024)) ;; esac
    }

    st_memory() {
      mt=-1; ma=-1; stt=-1; sf=-1; load=""; lvl=""; m_min=-1; ooms=0
      pr="${ARGOS_PROC:-/proc}"
      if [ -r "$pr/meminfo" ]; then
        set -- $(LC_ALL=C awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} /^SwapTotal:/{st=$2} /^SwapFree:/{sf=$2}
          END { if (t > 0) print t, a + 0, st + 0, sf + 0 }' "$pr/meminfo" 2>/dev/null)
        [ $# -eq 4 ] && { mt=$1; ma=$2; stt=$3; sf=$4; }
      fi
      [ -r "$pr/loadavg" ] && load=$(cut -d ' ' -f 1 "$pr/loadavg" | tr -dc '0-9.' | cut -c1-8)
      md="$HOME/.config/argos/metrics"
      if [ -f "$md/minute.log" ]; then
        m_min=$(tail -n 60 "$md/minute.log" 2>/dev/null | LC_ALL=C awk '$1 == "m" && $4 + 0 >= 0 { if (m == "" || $4 < m) m = $4 } END { print (m == "" ? -1 : m) }')
        num "$m_min" || m_min=-1
      fi
      [ -f "$md/oom.log" ] && ooms=$(LC_ALL=C awk -v since=$((now - 86400)) '$1 == "o" && $2 >= since' "$md/oom.log" 2>/dev/null | wc -l | tr -d ' ')
      num "$ooms" || ooms=0
      if [ "$mt" -gt 0 ]; then
        all=$((mt + stt)); free=$((ma + sf)); pct=$((free * 100 / all))
        if [ $((free * 100)) -lt $((all * 10)) ]; then lvl=critico
        elif [ $((free * 100)) -lt $((all * 20)) ]; then lvl=alto
        else lvl=normal; fi
      fi
      enough=""; margin=0
      if [ -n "$need" ] && [ "$mt" -gt 0 ]; then
        # Mismo umbral que el guardia de memoria de Argos: que quede ≥ 20 % libre (RAM + swap).
        margin=$((free - need - all / 5))
        if [ "$margin" -ge 0 ]; then enough=si; else enough=no; fi
      fi
    }

    st_mb() { echo $(($1 / 1024)); }

    st_text_usage() {
      echo "Uso de Claude:"
      if [ "$u_age" -lt 0 ]; then echo "  sin datos"
      else
        [ -n "$u5" ] && echo "  ventana de 5 h: $u5 %$( [ "$u5r" -gt "$now" ] && echo ", se reinicia en $(((u5r - now) / 60)) min")"
        [ -n "$u7" ] && echo "  semanal: $u7 %$( [ "$u7r" -gt "$now" ] && echo ", se reinicia en $(((u7r - now) / 3600)) h")"
        [ "$u_age" -gt 1800 ] && echo "  (sin lectura reciente: hace $((u_age / 60)) min)"
      fi
      if [ -n "$b_win$b_usd" ]; then
        echo "  presupuesto del proyecto:${b_win:+ $b_win % de la ventana de 5 h}${b_usd:+ · $b_usd USD al día}${b_block:+ · AGOTADO ($b_block)}"
      fi
      echo "  consejo: $advice"
    }

    st_text_watch() {
      echo "Usuario: $w_state"
      [ "$t_age" -ge 0 ] && echo "  terminal de esta sesión: actividad hace $t_age s"
      printf '%s' "$dev" | while IFS="$tab" read -r dn dm da; do
        [ -n "$dn" ] && echo "  Argos en $dn: $( [ "$dm" = foreground ] && echo 'delante' || echo 'en segundo plano'), hace $da s"
      done
      case "$w_state" in
        mirando) echo "  mirando: está delante ahora mismo; si dudas, pregunta ya (argos ask con plazo corto)." ;;
        cerca) echo "  cerca: tiene Argos abierto o estuvo hace poco; argos ask le llegará, dale un plazo holgado." ;;
        *) echo "  ausente: no hay señales recientes; no esperes respuesta pronto: sigue con lo seguro, usa argos ask con plazo largo o déjalo para el resumen." ;;
      esac
    }

    st_text_memory() {
      echo "Memoria:"
      if [ "$mt" -le 0 ]; then echo "  sin /proc/meminfo (no es Linux)"; else
        echo "  disponible: $(st_mb "$ma") MB de $(st_mb "$mt") MB · swap libre: $(st_mb "$sf") MB de $(st_mb "$stt") MB · libre total $pct % ($lvl)"
      fi
      [ -n "$load" ] && echo "  carga (1 min): $load"
      [ "$m_min" -ge 0 ] && echo "  mínimo disponible en la última hora: $(st_mb "$m_min") MB"
      [ "$ooms" -gt 0 ] && echo "  ¡el sistema se quedó sin memoria $ooms veces en 24 h!"
      [ -n "$enough" ] && echo "  ¿caben $(st_mb "$need") MB más?: $enough (margen $(st_mb "$margin") MB sobre el 20 % libre que pide Argos)"
    }

    st_json() {
      # Solo números y palabras fijas; los nombres de dispositivo, sin comillas ni barras.
      printf '{"v":1,"now":%s' "$now"
      if [ "$what" = all ] || [ "$what" = uso ]; then
        printf ',"usage":{"age_s":%s,"fresh":%s' "$u_age" "$( [ "$u_age" -ge 0 ] && [ "$u_age" -le 1800 ] && echo true || echo false)"
        printf ',"five_hour":%s,"five_hour_resets_at":%s' "${u5:-null}" "${u5r:-0}"
        printf ',"seven_day":%s,"seven_day_resets_at":%s' "${u7:-null}" "${u7r:-0}"
        printf ',"budget":{"window_pct":%s,"daily_usd":%s,"blocked":%s}' "${b_win:-null}" "${b_usd:-null}" "$( [ -n "$b_block" ] && printf '"%s"' "$b_block" || echo null)"
        printf ',"advice":"%s"}' "$(printf '%s' "$advice" | tr -d '"\\')"
      fi
      if [ "$what" = all ] || [ "$what" = mirando ]; then
        printf ',"watching":{"state":"%s","tmux_activity_s":%s,"devices":[' "$w_state" "$t_age"
        printf '%s' "$dev" | { sep=""; while IFS="$tab" read -r dn dm da; do
          [ -n "$dn" ] || continue
          printf '%s{"name":"%s","mode":"%s","age_s":%s}' "$sep" "$(printf '%s' "$dn" | tr -d '"\\')" "$dm" "$da"; sep=,
        done; }
        printf ']}'
      fi
      if [ "$what" = all ] || [ "$what" = memoria ]; then
        printf ',"memory":{"total_kb":%s,"available_kb":%s,"swap_total_kb":%s,"swap_free_kb":%s' "$mt" "$ma" "$stt" "$sf"
        printf ',"load1":%s,"level":%s,"min_available_kb_1h":%s,"oom_24h":%s' "${load:-null}" "$( [ -n "$lvl" ] && printf '"%s"' "$lvl" || echo null)" "$m_min" "$ooms"
        if [ -n "$enough" ]; then printf ',"need_kb":%s,"enough":%s,"margin_kb":%s' "$need" "$( [ "$enough" = si ] && echo true || echo false)" "$margin"; fi
        printf '}'
      fi
      printf '}\n'
    }

    status_body() {
      now=$(st_now); json=""; what=all; need=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --json) json=1 ;;
          uso|usage) what=uso ;;
          mirando|watching|presencia) what=mirando ;;
          memoria|memory) what=memoria ;;
          --necesito|--need) shift; need=$(st_kb "${1:-}") || { echo "argos status: tamaño no válido: ${1:-} (usa 2G o 512M)"; need=""; } ;;
          *) echo "argos status: se ignora «$(clean "$1" 40)» (usa uso, mirando o memoria, y --json)" ;;
        esac
        shift
      done
      [ "$what" = all ] || [ "$what" = uso ] && st_usage
      [ "$what" = all ] || [ "$what" = mirando ] && st_watch
      [ "$what" = all ] || [ "$what" = memoria ] && st_memory
      if [ -n "$json" ]; then st_json; return 0; fi
      [ "$what" = all ] || [ "$what" = uso ] && st_text_usage
      [ "$what" = all ] || [ "$what" = mirando ] && st_text_watch
      [ "$what" = all ] || [ "$what" = memoria ] && st_text_memory
      return 0
    }

    # Plazo duro de ~2 s (sin `timeout`, que no existe en todos los sistemas): un vigilante
    # mata la consulta si se cuelga. Siempre sale con 0.
    status() {
      # Grupo de procesos propio (set -m): el vigilante mata también lo que cuelgue de él.
      { set -m; } 2>/dev/null
      status_body "$@" &
      sp=$!
      { set +m; } 2>/dev/null
      ( sleep 2; kill -TERM -- "-$sp" 2>/dev/null || kill "$sp" 2>/dev/null ) >/dev/null 2>&1 &
      wp=$!
      wait "$sp" 2>/dev/null; rc=$?
      kill "$wp" 2>/dev/null
      [ "$rc" -gt 128 ] && echo "argos status: no respondió en 2 s (algo del servidor va lento); inténtalo de nuevo."
      exit 0
    }

    case "$1" in
      ask)
        shift
        if [ "$1" = --wait ]; then
          id=$2
          case "$id" in ''|*[!0-9a-f-]*) die "id no válido: $id" ;; esac
          [ -f "$base/$id/meta" ] || die "no existe la pregunta $id" 1
          wait_for "$id"
        fi
        ask "$@" ;;
      notify) shift; notify "$@" ;;
      show) shift; show "$@" ;;
      status) shift; status "$@" ;;
      version|--version) echo "\#(toolVersion)" ;;
      *)
        echo "Uso: argos ask \"PREGUNTA\" --option A --option B --default B [--timeout 30m] [--context TEXTO]" >&2
        echo "     argos ask --wait ID" >&2
        echo "     argos notify \"TEXTO\" [--urgent] [--title TÍTULO]" >&2
        echo "     argos show ARCHIVO [--title TÍTULO] [--note TEXTO]" >&2
        echo "     argos show --compare ANTES.png DESPUÉS.png [--title TÍTULO] [--note TEXTO]" >&2
        echo "     argos status [uso|mirando|memoria] [--json] [--necesito 2G]" >&2
        exit 2 ;;
    esac

    """#
}
