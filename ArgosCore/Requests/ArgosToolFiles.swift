//
//  ArgosToolFiles.swift
//  ArgosCore
//
//  El script `argos` y su skill, que Argos instala en el SERVIDOR para que Claude pueda
//  pedirle cosas a la app: crear un proyecto, encolar un encargo, anotar en la memoria de un
//  proyecto y abrir un proyecto. Todo pasa por una solicitud que el usuario acepta en Argos:
//  el script solo deja un archivo en `~/.config/argos/requests/<tipo>/`, nunca toca
//  `projects.json`. Va DENTRO de la skill, como `argos-ports`.
//

import Foundation

enum ArgosToolFiles {

    /// Versión del script y la skill: se reinstalan si la instalada es otra.
    static let toolVersion = "argos v1"

    private static let requestsRoot = "$HOME/.config/argos/requests"

    /// Instala el script y la skill si faltan o son de otra versión (idempotente).
    static var installCommand: String {
        let dir = "$HOME/.claude/skills/argos"
        let script = "\(dir)/argos"
        let skill = "\(dir)/SKILL.md"
        let q = ShellQuoting.singleQuoted(toolVersion)
        return ShellQuoting.posixShell(
            "grep -qs \(q) \"\(script)\" && grep -qs \(q) \"\(skill)\" && exit 0\n"
            + "mkdir -p \"\(dir)\" || exit 1\n"
            + "cat > \"\(script)\" <<'ARGOS_TOOL_SCRIPT'\n\(scriptContent)ARGOS_TOOL_SCRIPT\n"
            + "chmod 755 \"\(script)\" || exit 1\n"
            + "cat > \"\(skill)\" <<'ARGOS_TOOL_SKILL'\n\(skillContent)ARGOS_TOOL_SKILL\n"
        )
    }

    /// Sección del sondeo: hora del servidor y una línea por solicitud
    /// (`tipo<TAB>id<TAB>creada<TAB>campos…`). Borra antes las caducadas.
    static var listRequestsCommand: String {
        "{ r=\"\(requestsRoot)\"; find \"$r\" -name '*.req' -mmin +10 -exec rm -f {} + 2>/dev/null; "
            + "date +%s; for k in project task memory open; do for f in \"$r/$k\"/*.req; do [ -f \"$f\" ] || continue; "
            + "p=${f##*/}; printf '%s\\t%s\\t' \"$k\" \"${p%.req}\"; head -n 1 \"$f\"; done; done; :; }"
    }

    /// Retira una solicitud (aceptada o rechazada). El tipo y el id van en una ruta: se validan.
    static func dismissCommand(kind: ArgosRequest.Kind, id: String) -> String? {
        guard ArgosRequestRules.isValidID(id) else { return nil }
        return ShellQuoting.posixShell("rm -f \"\(requestsRoot)/\(kind.rawValue)/\(id).req\"")
    }

    /// Crea la carpeta del proyecto (sin pisar un archivo) y, si se pidió, un repositorio git
    /// vacío. Sin hooks: solo `git init`.
    static func prepareFolderCommand(path: String, initGit: Bool) -> String {
        let p = ShellQuoting.singleQuoted(path)
        var script = "p=\(p); if [ -e \"$p\" ] && [ ! -d \"$p\" ]; then echo 'ARGOS_NOT_A_DIRECTORY'; exit 3; fi; "
            + "mkdir -p -- \"$p\" || exit 1; "
        if initGit {
            script += "if [ ! -e \"$p/.git\" ]; then git -C \"$p\" init -q || exit 4; fi; "
        }
        return ShellQuoting.posixShell(script + "echo ARGOS_FOLDER_READY")
    }

    static let folderReadyMarker = "ARGOS_FOLDER_READY"

    // MARK: - Contenido

    /// Script POSIX que ejecuta Claude (o el usuario) en el servidor.
    static let scriptContent = """
    #!/bin/sh
    # \(toolVersion) — instalado por la app Argos.
    # Uso (cada pedido lo tiene que aceptar el usuario en Argos):
    #   argos project create NOMBRE [--group GRUPO] [--path CARPETA] [--git]
    #   argos task add "ENCARGO" [--project PROYECTO] [--commit]     (ENCARGO "-" = leerlo de stdin)
    #   argos memory add build|convention|trap "NOTA" [--project PROYECTO]
    #   argos open [--project PROYECTO]
    #   argos requests    pedidos pendientes de que el usuario los acepte
    # PROYECTO: nombre o carpeta del proyecto en Argos; por defecto, la carpeta actual.
    root="$HOME/.config/argos/requests"
    now=$(date +%s)
    tab=$(printf '\\t')

    usage() {
      echo "Uso: argos project create NOMBRE [--group GRUPO] [--path CARPETA] [--git]" >&2
      echo "     argos task add \\"ENCARGO\\" [--project PROYECTO] [--commit]" >&2
      echo "     argos memory add build|convention|trap \\"NOTA\\" [--project PROYECTO]" >&2
      echo "     argos open [--project PROYECTO]" >&2
      echo "     argos requests" >&2
      exit 2
    }
    fail() { echo "$1" >&2; exit 2; }
    clean() { printf '%s' "$1" | tr '\\t\\n\\r' '   ' | cut -c1-"$2"; }
    b64() { printf '%s' "$1" | base64 | tr -d '\\n '; }
    # Escribe la solicitud de forma atómica: send TIPO CAMPOS (separados por tab)
    send() {
      d="$root/$1"; id="$now$$"
      mkdir -p "$d" || exit 1
      printf '%s\\t%s\\n' "$now" "$2" > "$d/$id.req.tmp" && mv "$d/$id.req.tmp" "$d/$id.req" || exit 1
    }
    sent() {
      echo "Pedido enviado: Argos le mostrará al usuario «$1» y debe aceptarlo."
      echo "Caduca en 10 minutos. Mira si sigue pendiente con: argos requests"
    }
    # --project o la carpeta actual
    projref() {
      case "$1" in "") printf '%s' "$PWD" ;; *) clean "$1" 1024 ;; esac
    }

    case "$1" in
      requests)
        pending=0
        for k in project task memory open; do
          for f in "$root/$k"/*.req; do
            [ -f "$f" ] || continue
            IFS="$tab" read -r created rest < "$f"
            age=$((now - ${created:-0}))
            [ "$age" -gt 600 ] && continue
            pending=1
            echo "  $k (hace $((age / 60)) min)"
          done
        done
        [ "$pending" = 1 ] || echo "  (ninguno)"
        exit 0 ;;
      project)
        [ "$2" = "create" ] || usage
        shift 2
        name=""; group=""; dir=""; git=0
        while [ $# -gt 0 ]; do
          case "$1" in
            --group) [ $# -ge 2 ] || usage; group=$2; shift 2 ;;
            --path) [ $# -ge 2 ] || usage; dir=$2; shift 2 ;;
            --git) git=1; shift ;;
            -*) usage ;;
            *) [ -z "$name" ] || usage; name=$1; shift ;;
          esac
        done
        name=$(clean "$name" 60)
        group=$(clean "$group" 60)
        [ -n "$name" ] || usage
        case "$name$group" in
          *[/:.]*|-*) fail "El nombre y el grupo no pueden llevar '/', ':' ni '.', ni empezar por '-'." ;;
        esac
        if [ -z "$dir" ]; then
          slug=$(printf '%s' "$name" | tr ' ' '-')
          dir="$HOME/$slug"
        fi
        case "$dir" in
          "~") dir=$HOME ;;
          "~/"*) dir="$HOME/${dir#"~/"}" ;;
          /*) ;;
          *) dir="$HOME/$dir" ;;
        esac
        case "$dir/" in
          */../*) fail "La carpeta no puede llevar '..'." ;;
        esac
        case "$dir" in
          "$HOME"/*) ;;
          *) fail "La carpeta debe estar dentro de tu carpeta personal ($HOME)." ;;
        esac
        dir=$(clean "$dir" 1024)
        send project "$git$tab$group$tab$name$tab$dir"
        sent "Claude quiere crear el proyecto ${name}"
        echo "Carpeta: $dir" ;;
      task)
        [ "$2" = "add" ] || usage
        shift 2
        prompt=""; have=0; proj=""; commit=0
        while [ $# -gt 0 ]; do
          case "$1" in
            --project) [ $# -ge 2 ] || usage; proj=$2; shift 2 ;;
            --commit) commit=1; shift ;;
            -) [ "$have" = 0 ] || usage; prompt=$(cat); have=1; shift ;;
            -*) usage ;;
            *) [ "$have" = 0 ] || usage; prompt=$1; have=1; shift ;;
          esac
        done
        [ -n "$prompt" ] || usage
        [ "$(printf '%s' "$prompt" | wc -m | tr -d ' ')" -le 2000 ] || fail "El encargo es demasiado largo (máximo 2000 caracteres)."
        send task "$commit$tab$(projref "$proj")$tab$(b64 "$prompt")"
        sent "Claude quiere dejar un encargo en el proyecto" ;;
      memory)
        [ "$2" = "add" ] || usage
        kind=$3
        case "$kind" in build|convention|trap) ;; *) usage ;; esac
        [ $# -ge 4 ] || usage
        text=$(clean "$4" 5000)
        shift 4
        proj=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --project) [ $# -ge 2 ] || usage; proj=$2; shift 2 ;;
            *) usage ;;
          esac
        done
        [ -n "$text" ] || usage
        [ "$(printf '%s' "$text" | wc -m | tr -d ' ')" -le 500 ] || fail "La nota es demasiado larga (máximo 500 caracteres)."
        send memory "$kind$tab$(projref "$proj")$tab$(b64 "$text")"
        sent "Claude quiere anotar en la memoria del proyecto" ;;
      open)
        shift
        proj=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --project) [ $# -ge 2 ] || usage; proj=$2; shift 2 ;;
            *) usage ;;
          esac
        done
        send open "$(projref "$proj")"
        sent "Claude quiere que veas el proyecto" ;;
      *) usage ;;
    esac

    """

    /// Skill de Claude Code (en el servidor) que explica cuándo y cómo usar el script.
    static let skillContent = """
    ---
    name: argos
    description: Pedirle cosas a la app Argos del usuario: crear un proyecto nuevo, dejar un encargo en otro proyecto, anotar algo en la memoria de un proyecto o pedirle que abra un proyecto. Úsala cuando lo que haces involucre otro proyecto o a la propia app
    ---

    <!-- \(toolVersion) — instalado por la app Argos; se reinstala solo. -->

    # Pedirle cosas a Argos

    El usuario trabaja contigo desde **Argos**, una app (Mac, iPhone/iPad, Android) que se
    conecta a este servidor por SSH y organiza sus carpetas de trabajo como «proyectos».
    Cada pedido de esta skill le sale en la app y **solo se hace si lo acepta**; caduca a los
    10 minutos. No toca la configuración de Argos por tu cuenta.

    El script: `~/.claude/skills/argos/argos`. En `--project` va el nombre del proyecto en
    Argos o su carpeta; si lo omites, es el proyecto de la carpeta actual.

    ## Crear un proyecto

    ```sh
    ~/.claude/skills/argos/argos project create "Tienda online" --group tienda --git
    ```

    `--group` (opcional), `--path` (por defecto `~/<nombre>`; dentro de tu `HOME`; las rutas
    relativas cuelgan de él) y `--git` (repositorio vacío). El nombre no lleva `/`, `:` ni `.`.

    ## Dejar un encargo en un proyecto

    ```sh
    ~/.claude/skills/argos/argos task add "Arregla el test de pagos que falla" --project api --commit
    ```

    Entra en la cola de encargos de ese proyecto y corre en un agente aparte, en su propia rama
    (no toca el terminal del usuario). `--commit` pide hacer commit al terminar. Para un
    texto largo o con comillas, pásalo por stdin con `-`. Máximo 2000 caracteres: debe poder
    entenderse sin tu conversación, di qué hacer y dónde.

    ## Anotar en la memoria de un proyecto

    ```sh
    ~/.claude/skills/argos/argos memory add trap "Los tests de pagos necesitan DB_URL" --project api
    ```

    Tipos: `build` (comandos de build/test), `convention` (convenciones) y `trap` (trampas
    conocidas). Una frase de hasta 500 caracteres. Los agentes de ese proyecto la reciben al
    arrancar. Anota solo lo que le ahorre a otro agente un tropiezo, no el estado de tu tarea.

    ## Pedir que se abra un proyecto

    ```sh
    ~/.claude/skills/argos/argos open --project api
    ```

    Le lleva a ese proyecto en la app. Úsalo con moderación, cuando de verdad necesite verlo
    (un resultado que revisar, una decisión suya).

    ## Ver lo pendiente

    ```sh
    ~/.claude/skills/argos/argos requests
    ```

    Antes de repetir un pedido, mira si sigue pendiente: no lo mandes dos veces.

    ## Cómo usarlo

    - Úsalo cuando el usuario lo pida o cuando sea claramente lo que necesita; nunca para
      acumular encargos o notas por tu cuenta.
    - Tras un pedido, díselo en una frase para que lo acepte en Argos.
    - Un encargo o una nota deben bastarse solos: otro agente los leerá sin tu contexto.

    """
}
