//
//  CommandWatchScript.swift
//  ArgosCore
//
//  «Avísame cuando termine este comando»: el vigilante del servidor (`watch.sh`, POSIX sh,
//  vale con dash). Solo construye texto (lógica pura; goldens): lo comparten Mac,
//  iPhone/iPad y Android, así que cambiarlo solo de forma aditiva.
//
//  Datos en `~/.config/argos/watch/`:
//  - `<id>.watch`: un vigilante vivo (clave=valor: panel, sesión, ventana, comando, plazo…
//    y `pid=` del proceso). Uno por panel. Borrarlo basta para que el vigilante se vaya.
//  - `<id>.done`: el aviso, ya terminado (ver `CommandWatchDone`). El sondeo único de la
//    app lo lee y lo pasa a `<id>.seen`; los `.seen` se borran a los 10 min (así otro
//    dispositivo que sondee en ese rato también avisa, y un sondeo cortado no lo pierde).
//  - `always`: minutos del aviso automático de comandos largos (con la integración de shell).
//
//  Cómo sabe que terminó: el panel tiene un shell y el grupo en primer plano de su terminal
//  (`ps -o tpgid`) deja de ser otro que el propio shell (sin `tpgid`, por
//  `#{pane_current_command}`). Si el shell lleva la integración (`CommandWatchHook`), manda
//  el hook: el aviso sale cuando cambia `@argos_exit_n`, con el código de salida exacto.
//

import Foundation

enum CommandWatchScript {

    static let marker = "argos-watch"
    static let version = 1
    static let directoryRelativePath = ".config/argos/watch"
    static let scriptRelativePath = ".config/argos/watch/watch.sh"
    static let thresholdRelativePath = ".config/argos/watch/always"

    /// Plazo por defecto y tope del vigilante.
    static let defaultMaxSeconds = 24 * 3600
    static let maxSecondsRange = 60...(7 * 24 * 3600)
    /// Cada cuánto mira el panel.
    static let intervalSeconds = 3
    /// Los `.seen` se conservan estos minutos (otros dispositivos, sondeos cortados).
    static let seenRetentionMinutes = 10

    static let script = #"""
        # \#(marker) v\#(version): vigilante de «Avísame cuando termine» de Argos.
        # Uso: watch.sh arm <id> <sesión> <ventana> <plazo s> <intervalo s> | run <id>
        #      | cancel <id> | list | auto <panel> <código> <inicio> <fin>
        d="${ARGOS_WATCH_DIR:-$HOME/.config/argos/watch}"
        self="$d/watch.sh"
        umask 077
        export LC_ALL=C
        mkdir -p "$d" 2>/dev/null || exit 0

        num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; return 0; }
        valid_id() {
          case "$1" in ''|*[!0-9a-f]*) return 1 ;; esac
          [ ${#1} -ge 8 ] && [ ${#1} -le 32 ]
        }
        clean() { tr -d '\000-\037\177' | head -c "$1"; }
        get() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }
        opt() { tmux -u show-options -pqv -t "$1" "$2" 2>/dev/null | head -n 1; }
        is_shell() {
          n=${1##*/}; n=${n#-}
          case "$n" in sh|bash|zsh|fish|dash|ksh|mksh|ash|tcsh|csh|busybox) return 0 ;; esac
          return 1
        }
        newid() { od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -cd '0-9a-f' | head -c 16; }
        secs() { printf '%s\n' "$1" | awk -F'[-:]' '{ n = NF; s = $n + 0
          if (n >= 2) s += $(n - 1) * 60; if (n >= 3) s += $(n - 2) * 3600; if (n >= 4) s += $(n - 3) * 86400
          print s }'; }

        # Panel $1: 0 = hay un comando en marcha (deja su PID en $fg), 1 = el shell espera,
        # 2 = el panel ya no está. Deja el PID del shell en $sp.
        probe() {
          fg=""; sp=""
          p_i=$(tmux -u display-message -p -t "$1" '#{pane_pid} #{pane_dead}' 2>/dev/null) || return 2
          sp=${p_i%% *}
          num "$sp" || return 2
          [ "${p_i#* }" = 1 ] && return 2
          p_c=$(ps -o comm= -p "$sp" 2>/dev/null) || return 2
          if ! is_shell "$p_c"; then fg=$sp; return 0; fi
          p_t=$(ps -o tpgid= -p "$sp" 2>/dev/null | tr -d ' ')
          if num "$p_t" && [ "$p_t" -gt 0 ]; then
            [ "$p_t" = "$sp" ] && return 1
            fg=$p_t; return 0
          fi
          is_shell "$(tmux -u display-message -p -t "$1" '#{pane_current_command}' 2>/dev/null)" && return 1
          return 0
        }

        # ¿Sigue vivo el vigilante de $1 (archivo .watch)? Recién armado aún no ha escrito
        # su PID: cuenta como vivo unos segundos.
        alive() {
          al_q=$(get "$1" pid)
          if ! num "$al_q"; then
            al_a=$(get "$1" armed); num "$al_a" && [ $(($(date +%s) - al_a)) -lt 15 ]; return
          fi
          ps -o args= -p "$al_q" 2>/dev/null | grep -q "watch.sh run $(basename "$1" .watch)\$"
        }

        # Escribe el aviso: $1 id, $2 motivo (done|closed|timeout), $3 código, $4 panel,
        # $5 archivo con los datos del vigilante (o vacío).
        write_done() {
          # Variables propias (wd_*): en sh todas son globales y run usa $w.
          wd_s=""; wd_w=""
          wd_i=$(tmux -u display-message -p -t "$4" '#{session_name}|#{window_index}' 2>/dev/null)
          if [ -n "$wd_i" ]; then wd_w=${wd_i##*|}; wd_s=${wd_i%|*}; fi
          [ -n "$wd_s" ] || wd_s=$(get "$5" session)
          num "$wd_w" || wd_w=$(get "$5" window)
          num "$3" && wd_e=$3 || wd_e=""
          wd_c=$(get "$5" command); wd_st=$(get "$5" started)
          [ -n "$wd_c" ] || wd_c=$(opt "$4" @argos_cmd)
          num "$wd_st" || wd_st=$(get "$5" armed)
          {
            printf '%s %s\n' "\#(marker)" "\#(version)"
            printf 'id=%s\n' "$1"
            printf 'reason=%s\n' "$2"
            printf 'exit=%s\n' "$wd_e"
            printf 'session=%s\n' "$(printf '%s' "$wd_s" | clean 200)"
            printf 'window=%s\n' "$wd_w"
            printf 'command=%s\n' "$(printf '%s' "$wd_c" | clean 300)"
            printf 'started=%s\n' "$wd_st"
            printf 'finished=%s\n' "$(date +%s)"
          } > "$d/$1.done.tmp" && mv -f "$d/$1.done.tmp" "$d/$1.done"
        }

        arm() {
          valid_id "$1" || { echo "error bad-id"; return 0; }
          num "$3" && num "$4" && num "$5" || { echo "error bad-args"; return 0; }
          pane=$(tmux -u display-message -p -t "=$2:$3" '#{pane_id}' 2>/dev/null)
          case "$pane" in %[0-9]*) ;; *) echo "error no-pane"; return 0 ;; esac
          probe "$pane"; r=$?
          [ $r = 2 ] && { echo "error no-pane"; return 0; }
          [ $r = 1 ] && { echo "idle"; return 0; }
          for o in "$d"/*.watch; do
            [ -f "$o" ] || continue
            if alive "$o"; then
              [ "$(get "$o" pane)" = "$pane" ] && { echo "already $(basename "$o" .watch)"; return 0; }
            else
              rm -f "$o"
            fi
          done
          now=$(date +%s); hook=0; c=""; st=""
          [ "$(opt "$pane" @argos_cw_pid)" = "$sp" ] && hook=1
          if [ $hook = 1 ]; then
            c=$(opt "$pane" @argos_cmd); st=$(opt "$pane" @argos_cmd_start)
          fi
          if [ -z "$c" ] && num "$fg"; then c=$(ps -o args= -p "$fg" 2>/dev/null | head -n 1); fi
          if ! num "$st" && num "$fg"; then
            e=$(secs "$(ps -o etime= -p "$fg" 2>/dev/null | tr -d ' ')")
            num "$e" && st=$((now - e))
          fi
          num "$st" || st=$now
          t="$d/$1.watch"
          {
            printf 'pane=%s\n' "$pane"
            printf 'session=%s\n' "$(printf '%s' "$2" | clean 200)"
            printf 'window=%s\n' "$3"
            printf 'command=%s\n' "$(printf '%s' "$c" | clean 300)"
            printf 'started=%s\n' "$st"
            printf 'armed=%s\n' "$now"
            printf 'deadline=%s\n' "$((now + $4))"
            printf 'interval=%s\n' "$5"
            printf 'hook=%s\n' "$hook"
            printf 'base=%s\n' "$(opt "$pane" @argos_exit_n | clean 64)"
          } > "$t.tmp" && mv -f "$t.tmp" "$t" || { echo "error write"; return 0; }
          if command -v setsid >/dev/null 2>&1; then
            nohup setsid sh "$self" run "$1" </dev/null >/dev/null 2>&1 &
          else
            nohup sh "$self" run "$1" </dev/null >/dev/null 2>&1 &
          fi
          echo "armed $1 $hook"
        }

        run() {
          valid_id "$1" || exit 0
          id=$1; w="$d/$id.watch"
          [ -f "$w" ] || exit 0
          pane=$(get "$w" pane); deadline=$(get "$w" deadline); every=$(get "$w" interval)
          hook=$(get "$w" hook); base=$(get "$w" base)
          num "$deadline" || exit 0
          printf 'pid=%s\n' "$$" >> "$w"
          num "$every" && [ "$every" -ge 1 ] || every=3
          pause=""
          trap '[ -n "$pause" ] && kill "$pause" 2>/dev/null; exit 0' TERM INT
          idle=0
          while :; do
            [ -f "$w" ] || exit 0
            if [ "$(date +%s)" -ge "$deadline" ]; then write_done "$id" timeout "" "$pane" "$w"; rm -f "$w"; exit 0; fi
            probe "$pane"; r=$?
            if [ $r = 2 ]; then write_done "$id" closed "" "$pane" "$w"; rm -f "$w"; exit 0; fi
            if [ "$hook" = 1 ]; then
              n=$(opt "$pane" @argos_exit_n)
              if [ -n "$n" ] && [ "$n" != "$base" ]; then
                write_done "$id" done "$(opt "$pane" @argos_exit)" "$pane" "$w"; rm -f "$w"; exit 0
              fi
              need=5
            else
              need=2
            fi
            # El shell espera: se confirma unos segundos (un bucle del propio shell deja
            # huecos sin nadie en primer plano); con hook, por si el shell lo perdió.
            if [ $r = 1 ]; then idle=$((idle + 1)); else idle=0; fi
            if [ $idle -ge $need ]; then write_done "$id" done "" "$pane" "$w"; rm -f "$w"; exit 0; fi
            [ $idle -gt 0 ] && s=1 || s=$every
            sleep "$s" & pause=$!
            wait "$pause"; pause=""
          done
        }

        cancel() {
          valid_id "$1" || { echo "error bad-id"; return 0; }
          w="$d/$1.watch"
          [ -f "$w" ] || { echo "gone $1"; return 0; }
          q=$(get "$w" pid)
          if alive "$w"; then rm -f "$w"; kill "$q" 2>/dev/null; else rm -f "$w"; fi
          echo "cancelled $1"
        }

        list() {
          for o in "$d"/*.watch; do
            [ -f "$o" ] || continue
            id=$(basename "$o" .watch); valid_id "$id" || continue
            if alive "$o"; then
              printf 'watch|%s|%s|%s\n' "$id" "$(get "$o" window)" "$(get "$o" session)"
            else
              rm -f "$o"
            fi
          done
          return 0
        }

        # Desde el hook de shell: un comando de más de `always` minutos acaba de terminar.
        auto() {
          case "$1" in %[0-9]*) ;; *) return 0 ;; esac
          num "$3" && num "$4" || return 0
          m=$(head -c 8 "$d/always" 2>/dev/null | tr -cd '0-9')
          num "$m" && [ "$m" -gt 0 ] && [ $(($4 - $3)) -ge $((m * 60)) ] || return 0
          for o in "$d"/*.watch; do
            [ -f "$o" ] && [ "$(get "$o" pane)" = "$1" ] && alive "$o" && return 0
          done
          id=$(newid); valid_id "$id" || return 0
          t="$d/$id.auto"
          printf 'started=%s\n' "$3" > "$t"
          write_done "$id" done "$2" "$1" "$t"
          rm -f "$t"
        }

        case "$1" in
          arm) arm "$2" "$3" "$4" "$5" "$6" ;;
          run) run "$2" ;;
          cancel) cancel "$2" ;;
          list) list ;;
          auto) auto "$2" "$3" "$4" "$5" ;;
        esac
        exit 0
        """#

    /// Orden para el vigilante instalado (sin plazo: lo envuelve `RemoteTimeout.wrap`).
    static func command(_ arguments: [String]) -> String {
        (["sh", "\"$HOME/\(scriptRelativePath)\""] + arguments.map(ShellQuoting.singleQuoted)).joined(separator: " ")
    }

    static func armCommand(id: String, session: String, window: Int, maxSeconds: Int) -> String {
        let seconds = min(max(maxSeconds, maxSecondsRange.lowerBound), maxSecondsRange.upperBound)
        return command(["arm", id, session, String(window), String(seconds), String(intervalSeconds)])
    }

    static func cancelCommand(id: String) -> String { command(["cancel", id]) }

    static let listCommand = command(["list"])

    /// Fija (`minutes` > 0) o quita el aviso automático de comandos largos.
    static func thresholdCommand(minutes: Int?) -> String {
        let file = "\"$HOME/\(thresholdRelativePath)\""
        guard let minutes, minutes > 0 else { return "rm -f \(file)" }
        return "umask 077; mkdir -p \"$HOME/\(directoryRelativePath)\" && printf '%s\\n' '\(min(minutes, 10_000))' > \(file)"
    }

    /// Minutos del aviso automático (`off` si no hay).
    static let thresholdReadCommand = "head -c 8 \"$HOME/\(thresholdRelativePath)\" 2>/dev/null | tr -cd '0-9'; echo"

    /// Sección del sondeo único: los vigilantes vivos (`watch.sh list`) y después los avisos
    /// (`.done` y los `.seen` recientes), cada uno tras `@@watch <id>`; los `.done` pasan a
    /// `.seen`.
    static let pollCommand = #"""
        { d="$HOME/\#(directoryRelativePath)"; if [ -d "$d" ]; then [ -f "$d/watch.sh" ] && sh "$d/watch.sh" list 2>/dev/null; find "$d" -name '*.seen' -mmin +\#(seenRetentionMinutes) -exec rm -f {} + 2>/dev/null; for f in "$d"/*.done "$d"/*.seen; do [ -f "$f" ] || continue; n=${f##*/}; id=${n%.*}; case "$id" in ''|*[!0-9a-f]*) continue ;; esac; printf '@@watch %s\n' "$id"; head -c 2048 "$f" | tr -d '\r'; printf '\n'; case "$f" in *.done) mv -f "$f" "$d/$id.seen" 2>/dev/null ;; esac; done; fi; }
        """#
}
