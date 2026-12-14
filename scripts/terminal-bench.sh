#!/bin/sh
# terminal-bench.sh — cargas reproducibles para medir el terminal de Argos.
#
# Se ejecuta EN EL SERVIDOR, dentro de un terminal de Argos (y, para comparar, dentro
# de Terminal.app con `ssh servidor` + `tmux attach` a la misma sesión):
#
#   scp scripts/terminal-bench.sh servidor:/tmp/     # desde el Mac
#   sh /tmp/terminal-bench.sh [todo|lineas|color|pantalla]   # en el terminal de Argos
#
# Los números buenos salen de Argos, no de este script (el tiempo de aquí solo mide lo
# que tarda el servidor en escribir). En el Mac:
#
#   log stream --level debug --predicate \
#     'subsystem == "com.iaportafolio.argos" AND category == "terminal"'
#
# Cada 5 s con actividad aparece una línea «perf …» (bytes, feeds, tiempo de pintado en
# el hilo principal y latencia de eco red/local) y, al abrir, «perf apertura: …».
# Para el eco: teclea con normalidad unos segundos en un prompt vacío y mira «eco».

set -u

now_ms() {
    t=$(date +%s%N 2>/dev/null)
    case "$t" in
        *N) echo $(( $(date +%s) * 1000 )) ;;
        *) echo $(( t / 1000000 )) ;;
    esac
}

run() {
    name=$1
    shift
    start=$(now_ms)
    "$@"
    end=$(now_ms)
    printf '\n[bench] %s: %s ms (lado servidor)\n' "$name" $((end - start)) >&2
}

lineas() {
    seq 1 200000
}

color() {
    i=0
    while [ $i -lt 20000 ]; do
        printf '\033[3%dm%06d \033[1mlorem ipsum dolor sit amet\033[0m \033[4%dm consectetur \033[0m\n' \
            $((i % 8)) $i $(((i + 3) % 8))
        i=$((i + 1))
    done
}

# Repinta la pantalla entera N veces (como una TUI o tmux al cambiar de ventana).
pantalla() {
    size=$(stty size 2>/dev/null || echo "40 120")
    rows=${size% *}
    cols=${size#* }
    frames=300
    line=$(printf '%*s' "$cols" '' | tr ' ' '#')
    printf '\033[?1049h'
    f=0
    while [ $f -lt $frames ]; do
        printf '\033[H\033[3%dm' $((f % 8))
        r=1
        while [ $r -lt "$rows" ]; do
            printf '%s\n' "$line"
            r=$((r + 1))
        done
        printf 'frame %d/%d' $((f + 1)) $frames
        f=$((f + 1))
    done
    printf '\033[0m\033[?1049l'
}

case "${1:-todo}" in
    lineas) run lineas lineas ;;
    color) run color color ;;
    pantalla) run pantalla pantalla ;;
    todo)
        run lineas lineas
        run color color
        run pantalla pantalla
        ;;
    *)
        echo "uso: $0 [todo|lineas|color|pantalla]" >&2
        exit 2
        ;;
esac
