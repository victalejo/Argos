//
//  WebShotScript.swift
//  ArgosCore
//
//  Capturas de la web tras cada encargo, en el servidor (texto de scripts; lógica pura). El
//  despachador (`ClaudeTaskScript`) incluye `functions`:
//
//  - `shots_gate` justo antes de lanzar un encargo: si el proyecto las tiene activadas y aún
//    no hay captura «antes», la toma en segundo plano (`dispatch.sh shots-before`) y el
//    encargo sigue en cola con motivo `shots`; al acabar, se lanza.
//  - `shots_after` al terminar (`dispatch.sh finish`), ANTES del commit, la comprobación, el
//    revisor y el push: el usuario ve el «después» al decidir. El revisor NO las ve: una
//    página renderizada podría llevar texto pensado para convencerle, y es una barrera.
//
//  Solo `http://localhost:<puerto><ruta>`: el puerto, el que escucha en local desde la carpeta
//  del encargo (o el fijado, salvo en agente) y las rutas, validadas otra vez aquí. Ningún
//  otro host se resuelve (`hostRules`): la página no carga scripts, imágenes ni peticiones de
//  terceros. Navegador sin ventana con perfil temporal, `nice` y plazo duro; al acabar se mata
//  su grupo y todo lo que lleve su perfil en la línea de comandos. Sin navegador, sin puerto o con poca memoria
//  no se captura y queda el motivo: el encargo nunca falla por esto.
//
//  Archivos (aditivos): `~/.config/argos/shots/<proyecto>` (configuración, de la app) y
//  `<encargo>/shots/{index,antes-escritorio.png,…}` (ver `WebShot`). Se conservan las de los
//  últimos `keepTasks` encargos de cada proyecto.
//

import Foundation

enum WebShotScript {

    static let directoryRelativePath = ".config/argos/shots"

    static func configRelativePath(projectKey: String) -> String {
        "\(directoryRelativePath)/\(projectKey)"
    }

    /// Plazo duro de cada captura (s); `ARGOS_SHOTS_SECONDS` lo cambia (pruebas).
    static let captureSeconds = 45
    /// Plazo de una fase entera (todas sus capturas).
    static let phaseSeconds = 240
    /// Alto máximo de la página completa, en píxeles.
    static let maxHeight = 8000
    /// Tope de cada PNG y de todas las de un encargo.
    static let maxBytes = WebShot.maxBytes
    static let maxTaskBytes = 40 * 1024 * 1024
    /// Memoria disponible por debajo de la que no se abre el navegador (kB, ~1,5 GB).
    static let minAvailableKB = 1_572_864
    /// Encargos por proyecto cuyas capturas se conservan.
    static let keepTasks = 10

    /// Solo se resuelven localhost y 127.0.0.1: nada de recursos ni peticiones de terceros.
    static let hostRules = "MAP * ~NOTFOUND , EXCLUDE localhost , EXCLUDE 127.0.0.1"

    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// CDP mínimo por `--remote-debugging-pipe` (sin WebSocket): emula el ancho, navega,
    /// espera la carga, comprueba que sigue en localhost y captura la página completa.
    /// Argumentos: navegador url ancho alto móvil salida alto_máx segundos perfil ua opciones…
    /// Sale con 0 (e imprime full|cut), 124 (plazo), 3 (salió de localhost) u otro (error).
    static let cdpScript = #"""
        import base64, fcntl, json, os, select, signal, subprocess, sys, time
        a = sys.argv[1:]
        browser, url, width, height, mobile, out, maxh, budget, prof, ua = a[:10]
        flags = a[10:]
        width = int(width); height = int(height); mobile = mobile == "1"; maxh = int(maxh)
        deadline = time.time() + max(5, int(budget))
        if not url.startswith("http://localhost:"):
            sys.exit(2)
        r1, w1 = os.pipe()
        r2, w2 = os.pipe()
        def child():
            x = fcntl.fcntl(r1, fcntl.F_DUPFD, 10)
            y = fcntl.fcntl(w2, fcntl.F_DUPFD, 10)
            os.dup2(x, 3)
            os.dup2(y, 4)
        p = subprocess.Popen([browser] + flags + ["--remote-debugging-pipe", "--user-data-dir=" + prof, "about:blank"],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            pass_fds=(3, 4), preexec_fn=child, start_new_session=True)
        os.close(r1)
        os.close(w2)
        state = {"buf": b"", "seq": 0, "seen": set()}
        class Offsite(Exception):
            pass
        def send(method, params=None, sid=None):
            state["seq"] += 1
            m = {"id": state["seq"], "method": method, "params": params or {}}
            if sid:
                m["sessionId"] = sid
            data = json.dumps(m).encode() + b"\0"
            while data:
                data = data[os.write(w1, data):]
            return state["seq"]
        def recv(limit):
            while b"\0" not in state["buf"]:
                left = min(limit, deadline) - time.time()
                if left <= 0 or not select.select([r2], [], [], left)[0]:
                    return None
                c = os.read(r2, 1 << 20)
                if not c:
                    raise EOFError()
                state["buf"] += c
                if len(state["buf"]) > 96 << 20:
                    raise ValueError()
            m, _, state["buf"] = state["buf"].partition(b"\0")
            return json.loads(m.decode("utf-8", "replace"))
        def call(method, params=None, sid=None):
            i = send(method, params, sid)
            while True:
                m = recv(deadline)
                if m is None:
                    raise TimeoutError()
                if m.get("id") == i:
                    if "error" in m:
                        raise RuntimeError(method)
                    return m.get("result") or {}
                if m.get("method"):
                    state["seen"].add((m.get("method"), m.get("sessionId")))
        def wait_event(name, sid, until):
            while (name, sid) not in state["seen"]:
                m = recv(until)
                if m is None:
                    return
                if m.get("method"):
                    state["seen"].add((m.get("method"), m.get("sessionId")))
        rc = 1
        try:
            tid = call("Target.createTarget", {"url": "about:blank"})["targetId"]
            sid = call("Target.attachToTarget", {"targetId": tid, "flatten": True})["sessionId"]
            call("Page.enable", {}, sid)
            call("Emulation.setDeviceMetricsOverride", {"width": width, "height": height, "deviceScaleFactor": 1, "mobile": mobile}, sid)
            if mobile:
                call("Emulation.setUserAgentOverride", {"userAgent": ua}, sid)
                call("Emulation.setTouchEmulationEnabled", {"enabled": True}, sid)
            if call("Page.navigate", {"url": url}, sid).get("errorText"):
                raise RuntimeError("navigate")
            wait_event("Page.loadEventFired", sid, min(deadline - 8, time.time() + 25))
            time.sleep(max(0, min(1.5, deadline - time.time() - 6)))
            h = call("Page.getNavigationHistory", {}, sid)
            if not h["entries"][h["currentIndex"]]["url"].startswith("http://localhost:"):
                raise Offsite()
            lm = call("Page.getLayoutMetrics", {}, sid)
            size = lm.get("cssContentSize") or lm.get("contentSize") or {}
            full = int(size.get("height") or height)
            ext = "full"
            if full > maxh:
                full = maxh
                ext = "cut"
            full = max(full, height)
            shot = call("Page.captureScreenshot", {"format": "png", "captureBeyondViewport": True,
                "clip": {"x": 0, "y": 0, "width": width, "height": full, "scale": 1}}, sid)
            data = base64.b64decode(shot["data"])
            tmp = out + ".part"
            if os.path.lexists(tmp):
                os.unlink(tmp)
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "wb") as f:
                f.write(data)
            os.replace(tmp, out)
            sys.stdout.write(ext + "\n")
            rc = 0
            try:
                send("Browser.close")
            except Exception:
                pass
        except Offsite:
            rc = 3
        except TimeoutError:
            rc = 124
        except Exception:
            rc = 1
        finally:
            end = time.time() + 2
            while p.poll() is None and time.time() < end:
                time.sleep(0.1)
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except Exception:
                pass
            try:
                p.wait(timeout=2)
            except Exception:
                pass
        sys.exit(rc)
        """#

    /// Sondas que comparten el despachador y la lectura de la app: puertos en escucha local
    /// con la carpeta de su proceso y el navegador. Variables con prefijo `w_` (el
    /// despachador usa `t`, `p`… globales).
    static let probeFunctions = #"""
        # Puertos en escucha en loopback o en todas las interfaces: «pid puerto» (pid «-» si
        # no se ve el proceso, p. ej. de otro usuario).
        shots_listening() {
          if command -v ss >/dev/null 2>&1; then
            ss -Htlnp 2>/dev/null | LC_ALL=C awk '{
              a = $4; n = split(a, x, ":"); pt = x[n]; h = substr(a, 1, length(a) - length(pt) - 1)
              gsub(/\[|\]/, "", h); sub(/%.*/, "", h)
              if (h != "*" && h != "0.0.0.0" && h != "::" && h != "" && h != "::1" && h !~ /^127\./ && h != "localhost") next
              pid = "-"; if (match($0, /pid=[0-9]+/)) pid = substr($0, RSTART + 4, RLENGTH - 4)
              print pid, pt }'
          elif command -v lsof >/dev/null 2>&1; then
            lsof -nP -iTCP -sTCP:LISTEN -Fpn 2>/dev/null | LC_ALL=C awk '
              /^p/ { pid = substr($0, 2) }
              /^n/ { a = substr($0, 2); n = split(a, x, ":"); pt = x[n]; h = substr(a, 1, length(a) - length(pt) - 1)
                gsub(/\[|\]/, "", h)
                if (h == "*" || h == "0.0.0.0" || h == "::" || h == "::1" || h ~ /^127\./ || h == "localhost") print pid, pt }'
          fi
        }
        # Carpeta de trabajo del proceso $1.
        shots_cwd() {
          readlink "/proc/$1/cwd" 2>/dev/null && return 0
          command -v lsof >/dev/null 2>&1 && lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -n 1
        }
        # «puerto carpeta» por puerto (de menor a mayor; carpeta vacía si no se ve).
        shots_ports() {
          shots_listening | LC_ALL=C sort -u | while read -r w_pid w_port; do
            case "$w_port" in ''|*[!0-9]*) continue ;; esac
            case "$w_pid" in ''|*[!0-9]*) printf '%s\n' "$w_port"; continue ;; esac
            printf '%s %s\n' "$w_port" "$(shots_cwd "$w_pid" | head -n 1 | head -c 1024)"
          done | LC_ALL=C sort -n -k1,1 | LC_ALL=C awk '!seen[$1]++'
        }
        # Navegador sin ventana: chromium o google-chrome en el PATH y, si no, el de Playwright.
        shots_browser() {
          if [ -n "${ARGOS_SHOTS_BROWSER:-}" ]; then
            [ -x "$ARGOS_SHOTS_BROWSER" ] && { printf '%s\n' "$ARGOS_SHOTS_BROWSER"; return 0; }
            return 1
          fi
          for w_c in chromium chromium-browser google-chrome google-chrome-stable; do
            w_c=$(command -v "$w_c" 2>/dev/null) && [ -n "$w_c" ] && { printf '%s\n' "$w_c"; return 0; }
          done
          for w_c in /usr/bin/chromium /usr/bin/chromium-browser /usr/bin/google-chrome /usr/bin/google-chrome-stable \
                     /snap/bin/chromium "$HOME"/.cache/ms-playwright/*/chrome-headless-shell-*/chrome-headless-shell \
                     "$HOME"/.cache/ms-playwright/*/chrome-linux/headless_shell "$HOME"/.cache/ms-playwright/*/chrome-*/chrome; do
            [ -f "$w_c" ] && [ -x "$w_c" ] && { printf '%s\n' "$w_c"; return 0; }
          done
          return 1
        }
        """#

    /// Funciones del despachador. Usan `$base`, `meta`, `put`, `detach` y `$self`.
    static var functions: String {
        #"""
        # --- Capturas de la web (ver WebShotScript.swift) ---
        shots_conf="${ARGOS_SHOTS_DIR:-$HOME/\#(directoryRelativePath)}"
        shots_secs="${ARGOS_SHOTS_SECONDS:-\#(captureSeconds)}"
        case "$shots_secs" in ''|*[!0-9]*) shots_secs=\#(captureSeconds) ;; esac
        shots_ua='\#(mobileUserAgent)'
        shots_hosts='--host-resolver-rules=\#(hostRules)'
        shots_flags="--no-first-run --no-default-browser-check --disable-gpu --disable-dev-shm-usage --disable-extensions --disable-background-networking --disable-sync --disable-component-update --mute-audio --hide-scrollbars"
        [ "$(id -u 2>/dev/null)" = 0 ] && shots_flags="$shots_flags --no-sandbox"
        shots_py='
        \#(cdpScript)
        '
        \#(probeFunctions)
        shots_val() { sed -n "s/^$2=//p" "$shots_conf/$1" 2>/dev/null | head -n 1; }
        # ¿Capturas activadas en el proyecto $1? Solo el formato que se entiende (v=1).
        shots_on() {
          case "$1" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac
          [ "$(shots_val "$1" v)" = 1 ] && [ "$(shots_val "$1" enabled)" = 1 ]
        }
        # Puerto a capturar: el fijado $2 si escucha o, sin fijado, el más bajo cuyo proceso
        # trabaja dentro de la carpeta $1 (como `WebShotPortPicker`).
        shots_port() {
          shots_ports | while read -r w_pp w_pc; do
            if [ -n "$2" ]; then
              [ "$w_pp" = "$2" ] && { printf '%s\n' "$w_pp"; break; }
            else
              case "$w_pc/" in "$1"/*) printf '%s\n' "$w_pp"; break ;; esac
            fi
          done
        }
        shots_lowmem() {
          w_mi="${ARGOS_MEMINFO:-/proc/meminfo}"
          [ -r "$w_mi" ] || return 1
          w_av=$(awk '/^MemAvailable:/ { print $2; exit }' "$w_mi" 2>/dev/null)
          case "$w_av" in ''|*[!0-9]*) return 1 ;; esac
          [ "$w_av" -lt \#(minAvailableKB) ]
        }
        # Una captura a la vez en todo el servidor (memoria). Espera hasta ~5 min.
        shots_lock() {
          w_n=0
          while ! mkdir "$base/shots.lock" 2>/dev/null; do
            if [ -n "$(find "$base/shots.lock" -prune -mmin +15 2>/dev/null)" ]; then rm -rf "$base/shots.lock"; continue; fi
            w_n=$((w_n + 1)); [ "$w_n" -gt 150 ] && return 1
            sleep 2
          done
          return 0
        }
        # Mata lo que quede con el perfil temporal $1 en la línea de comandos y lo borra.
        shots_reap() {
          case "$1" in */argos-shots.*) ;; *) return 0 ;; esac
          if command -v pkill >/dev/null 2>&1 && pkill -TERM -f -- "--user-data-dir=$1" 2>/dev/null; then
            sleep 1; pkill -KILL -f -- "--user-data-dir=$1" 2>/dev/null
          fi
          rm -rf "$1"
        }
        # Corre el resto con plazo duro $1 (s), salida en $3 y en su propio grupo de procesos
        # (si hay setsid); al acabar o vencer, `shots_reap` del perfil $2. Vencido: 124.
        shots_run() {
          w_secs=$1; w_prof=$2; w_out=$3; shift 3
          rm -f "$w_out.expired"
          if command -v setsid >/dev/null 2>&1; then setsid "$@" </dev/null >"$w_out" 2>/dev/null &
          else "$@" </dev/null >"$w_out" 2>/dev/null &
          fi
          w_cpid=$!
          ( sleep "$w_secs"; : > "$w_out.expired"
            kill -TERM -"$w_cpid" 2>/dev/null || kill -TERM "$w_cpid" 2>/dev/null; sleep 3
            kill -KILL -"$w_cpid" 2>/dev/null || kill -KILL "$w_cpid" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
          w_wpid=$!
          wait "$w_cpid"; w_rc=$?
          kill "$w_wpid" 2>/dev/null
          kill -KILL -"$w_cpid" 2>/dev/null
          shots_reap "$w_prof"
          [ -f "$w_out.expired" ] && { rm -f "$w_out.expired"; return 124; }
          return $w_rc
        }
        # Captura $2 (url) con el navegador $1 a $3×$4 (móvil si $5=1) en $6. Imprime
        # full|cut|viewport. Con python3, página completa por CDP; si no, solo la ventana.
        shots_one() {
          w_prof=$(mktemp -d "${TMPDIR:-/tmp}/argos-shots.XXXXXX" 2>/dev/null) || return 1
          [ -d "$w_prof" ] || return 1
          case "${1##*/}" in *headless*) w_hl=--headless ;; *) w_hl=--headless=new ;; esac
          rm -f "$6"
          if [ "${ARGOS_SHOTS_CDP:-1}" = 1 ] && command -v python3 >/dev/null 2>&1; then
            shots_run "$shots_secs" "$w_prof" "$w_prof.out" nice -n 10 python3 -I -S -c "$shots_py" \
              "$1" "$2" "$3" "$4" "$5" "$6" \#(maxHeight) "$((shots_secs - 5))" "$w_prof" "$shots_ua" "$shots_hosts" $w_hl $shots_flags
            w_rc=$?; w_ext=$(head -c 16 "$w_prof.out" 2>/dev/null | tr -d '\n')
          elif [ "$5" = 1 ]; then
            shots_run "$shots_secs" "$w_prof" "$w_prof.out" nice -n 10 "$1" $w_hl $shots_flags "$shots_hosts" --user-data-dir="$w_prof" \
              --screenshot="$6" --window-size="$3,$4" --virtual-time-budget=8000 --user-agent="$shots_ua" "$2"
            w_rc=$?; w_ext=viewport
          else
            shots_run "$shots_secs" "$w_prof" "$w_prof.out" nice -n 10 "$1" $w_hl $shots_flags "$shots_hosts" --user-data-dir="$w_prof" \
              --screenshot="$6" --window-size="$3,$4" --virtual-time-budget=8000 "$2"
            w_rc=$?; w_ext=viewport
          fi
          rm -f "$w_prof.out" "$6.part"
          if [ "$w_rc" != 0 ] || [ ! -s "$6" ]; then rm -f "$6"; [ "$w_rc" = 0 ] && return 1; return "$w_rc"; fi
          case "$w_ext" in full|cut|viewport) ;; *) w_ext=full ;; esac
          printf '%s\n' "$w_ext"
        }
        # Conserva las capturas de los últimos encargos del proyecto $1.
        shots_prune() {
          ls -d "$1"/[0-9]*-*/shots 2>/dev/null | LC_ALL=C sort | LC_ALL=C awk -v k=\#(keepTasks) '{ a[NR] = $0 } END { for (i = 1; i <= NR - k; i++) print a[i] }' \
            | while IFS= read -r w_x; do case "$w_x" in "$1"/[0-9]*-*/shots) rm -rf "$w_x" ;; esac; done
        }
        # Toma la fase $2 (antes|despues) del encargo $1: la raíz y las rutas fijas, en
        # escritorio y en móvil. Deja en `shots/index` lo hecho o el motivo.
        shots_take() {
          w_t=$1; w_ph=$2; w_sd="$1/shots"; w_k=${1%/*}; w_k=${w_k##*/}
          mkdir -p "$w_sd" || return 0
          rm -f "$w_sd/$w_ph"-*.png
          { echo v=1; grep -v "^[a-z]* $w_ph " "$w_sd/index" 2>/dev/null | grep -v '^v='; } > "$w_sd/index.$$" && mv -f "$w_sd/index.$$" "$w_sd/index"
          w_why=; w_port=
          w_d=$(cd "$(meta "$w_t" dir)" 2>/dev/null && pwd -P)
          # En agente el servidor web del proyecto no ve su rama: solo uno de su worktree.
          w_fix=$(shots_val "$w_k" port)
          case "$w_fix" in ''|*[!0-9]*) w_fix= ;; *) [ ${#w_fix} -le 5 ] && [ "$w_fix" -ge 1 ] && [ "$w_fix" -le 65535 ] || w_fix= ;; esac
          [ "$(meta "$w_t" target)" = agent ] && w_fix=
          w_b=$(shots_browser) || w_why=no-browser
          [ -z "$w_why" ] && shots_lowmem && w_why=memory
          if [ -z "$w_why" ]; then
            [ -n "$w_d" ] && w_port=$(shots_port "$w_d" "$w_fix")
            [ -n "$w_port" ] || w_why=no-port
          fi
          [ -z "$w_why" ] && ! shots_lock && w_why=busy
          if [ -n "$w_why" ]; then printf 'note %s %s\n' "$w_ph" "$w_why" >> "$w_sd/index"; shots_prune "${1%/*}"; return 0; fi
          printf 'port %s %s\n' "$w_ph" "$w_port" >> "$w_sd/index"
          { echo /; sed -n 's/^route=//p' "$shots_conf/$w_k" 2>/dev/null | head -n \#(WebShotSettings.maxRoutes); } > "$w_sd/pages.$$"
          w_start=$(date +%s); w_pg=0; w_total=0; w_bad=
          while IFS= read -r w_r; do
            case "$w_r" in
              /) [ "$w_pg" = 0 ] || continue ;;
              ''|//*|*..*|*[!A-Za-z0-9/._~%?=\&+,-]*) continue ;;
            esac
            [ ${#w_r} -le \#(WebShotSettings.maxRouteLength) ] || continue
            for w_sz in escritorio:\#(WebShotSize.desktop.width):\#(WebShotSize.desktop.viewportHeight):0 movil:\#(WebShotSize.mobile.width):\#(WebShotSize.mobile.viewportHeight):1; do
              [ $(( $(date +%s) - w_start )) -gt \#(phaseSeconds) ] && { w_bad=timeout; break 2; }
              w_n=${w_sz%%:*}; w_v=${w_sz#*:}; w_w=${w_v%%:*}; w_v=${w_v#*:}; w_h=${w_v%%:*}; w_m=${w_v#*:}
              if [ "$w_pg" = 0 ]; then w_f="$w_sd/$w_ph-$w_n.png"; else w_f="$w_sd/$w_ph-$w_n-$w_pg.png"; fi
              w_e=$(shots_one "$w_b" "http://localhost:$w_port$w_r" "$w_w" "$w_h" "$w_m" "$w_f"); w_rc=$?
              if [ "$w_rc" != 0 ]; then
                case "$w_rc" in 124) w_bad=timeout ;; 3) w_bad=${w_bad:-offsite} ;; *) w_bad=${w_bad:-error} ;; esac
                continue
              fi
              w_by=$(wc -c < "$w_f" 2>/dev/null | tr -d ' ')
              case "$w_by" in ''|*[!0-9]*) w_by=0 ;; esac
              if [ "$(head -c 8 "$w_f" | od -An -tx1 | tr -d ' \n')" != 89504e470d0a1a0a ]; then
                rm -f "$w_f"; w_bad=${w_bad:-error}; continue
              fi
              if [ "$w_by" -gt \#(maxBytes) ] || [ $((w_total + w_by)) -gt \#(maxTaskBytes) ]; then
                rm -f "$w_f"; w_bad=too-big; continue
              fi
              w_total=$((w_total + w_by))
              printf 'shot %s %s %s %s %s %s\n' "$w_ph" "$w_n" "$w_pg" "$w_by" "$w_e" "$w_r" >> "$w_sd/index"
            done
            w_pg=$((w_pg + 1))
          done < "$w_sd/pages.$$"
          rm -f "$w_sd/pages.$$"
          rm -rf "$base/shots.lock"
          [ -n "$w_bad" ] && printf 'note %s %s\n' "$w_ph" "$w_bad" >> "$w_sd/index"
          shots_prune "${1%/*}"
          return 0
        }
        # Antes de lanzar el encargo $1: la captura «antes» en segundo plano (el encargo
        # espera con motivo `shots`; al acabar, `shots-before` lo lanza). 0 = ya se puede.
        shots_gate() {
          w_k=${1%/*}; w_k=${w_k##*/}
          shots_on "$w_k" || return 0
          [ -f "$1/shots/antes.done" ] && return 0
          if [ -f "$1/shots/antes.started" ]; then
            # Una captura que murió no frena el encargo para siempre.
            [ -n "$(find "$1/shots/antes.started" -mmin +15 2>/dev/null)" ] && return 0
            put "$1" reason shots; return 1
          fi
          mkdir -p "$1/shots" && date +%s > "$1/shots/antes.started" || return 0
          put "$1" reason shots
          detach sh "$self" shots-before "$w_k" "${1##*/}"
          return 1
        }
        # Al terminar el encargo $1 (antes del commit, el revisor y el push).
        shots_after() {
          w_k=${1%/*}; w_k=${w_k##*/}
          shots_on "$w_k" && shots_take "$1" despues
          return 0
        }
        """#
    }

    /// Lo que necesita el apartado de capturas de un proyecto: el despachador instalado, la
    /// configuración, la carpeta real del proyecto, el navegador, la memoria y los puertos.
    static func readCommand(projectKey: String, projectPath: String) -> String {
        let key = ShellQuoting.singleQuoted(projectKey)
        let path = ShellQuoting.singleQuoted(projectPath)
        return #"""
            \#(probeFunctions)
            printf '@@dispatcher\n'; s="$HOME/\#(ClaudeTaskScript.scriptRelativePath)"
            if [ ! -f "$s" ]; then echo missing; elif grep -q 'shots_take' "$s"; then echo shots; else echo old; fi
            printf '@@config\n'; head -c 2048 "$HOME/\#(directoryRelativePath)/"\#(key) 2>/dev/null
            printf '\n@@dir\n'; (cd \#(path) 2>/dev/null && pwd -P)
            printf '@@browser\n'; shots_browser | head -c 1024; echo
            printf '@@python\n'; command -v python3 >/dev/null 2>&1 && echo yes
            printf '@@memory\n'; [ -r /proc/meminfo ] && awk '/^MemAvailable:/ { print $2; exit }' /proc/meminfo
            printf '@@ports\n'; shots_ports | head -n 200
            printf '@@end\n'; exit 0
            """#
    }
}

/// Lectura de `WebShotScript.readCommand`.
struct WebShotReading: Equatable, Sendable {
    enum Dispatcher: Equatable, Sendable {
        /// Sabe de capturas.
        case shots
        /// Lo instaló una versión anterior de Argos (otro dispositivo): no captura.
        case outdated
        case missing
        case unknown
    }

    let dispatcher: Dispatcher
    let settings: WebShotSettings
    /// Carpeta real del proyecto en el servidor (enlaces resueltos).
    let realProjectPath: String?
    let browser: String?
    /// Con python3 la captura es de la página completa; sin él, solo de la ventana.
    let hasPython: Bool
    /// Memoria disponible (kB), si el servidor la dice.
    let availableKB: Int?
    let ports: [WebShotPortCandidate]

    init(output: String) {
        var sections: [String: [String]] = [:]
        var current: String?
        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("@@") {
                current = String(line.dropFirst(2))
                sections[current ?? "", default: []] = []
            } else if let current {
                sections[current, default: []].append(line)
            }
        }
        func first(_ name: String) -> String? {
            sections[name]?.lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        }
        switch first("dispatcher") {
        case "shots": dispatcher = .shots
        case "old": dispatcher = .outdated
        case "missing": dispatcher = .missing
        default: dispatcher = .unknown
        }
        settings = WebShotSettings(configText: (sections["config"] ?? []).joined(separator: "\n"))
        realProjectPath = first("dir").flatMap { $0.hasPrefix("/") ? $0 : nil }
        browser = first("browser").flatMap { $0.hasPrefix("/") ? String($0.prefix(1024)) : nil }
        hasPython = first("python") == "yes"
        availableKB = first("memory").flatMap(Int.init)
        ports = (sections["ports"] ?? []).compactMap(WebShotPortCandidate.init(line:))
    }

    /// Hay poca memoria ahora mismo: las capturas se saltarían.
    var isLowOnMemory: Bool { availableKB.map { $0 < WebShotScript.minAvailableKB } ?? false }
}
