//
//  ArgosToolFiles.swift
//  ArgosCore
//
//  El script `argos` y su skill, que Argos instala en el SERVIDOR para que Claude pueda
//  pedirle cosas a la app (por ahora, crear proyectos). Todo pasa por una solicitud que el
//  usuario acepta en Argos: el script solo deja un archivo en `~/.config/argos/requests/`,
//  nunca toca `projects.json`. Va DENTRO de la skill, como `argos-ports`.
//

import Foundation

enum ArgosToolFiles {

    /// Versión del script y la skill: se reinstalan si la instalada es otra.
    static let toolVersion = "argos v1"

    private static let requestsDir = "$HOME/.config/argos/requests/project"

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
    /// (`id<TAB>creada<TAB>git<TAB>grupo<TAB>nombre<TAB>ruta`). Borra antes las caducadas.
    static var listRequestsCommand: String {
        "{ r=\"\(requestsDir)\"; find \"$r\" -name '*.req' -mmin +10 -exec rm -f {} + 2>/dev/null; "
            + "date +%s; for f in \"$r\"/*.req; do [ -f \"$f\" ] || continue; "
            + "p=${f##*/}; printf '%s\\t' \"${p%.req}\"; head -n 1 \"$f\"; done; :; }"
    }

    /// Retira una solicitud (aceptada o rechazada). El id se valida antes.
    static func dismissCommand(id: String) -> String? {
        guard ProjectCreationRequestRules.isValidID(id) else { return nil }
        return ShellQuoting.posixShell("rm -f \"\(requestsDir)/\(id).req\"")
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
    # Uso:
    #   argos project create NOMBRE [--group GRUPO] [--path CARPETA] [--git]
    #       pide al usuario (en Argos) crear el proyecto; no se crea nada hasta que acepte
    #   argos requests    pedidos pendientes de que el usuario los acepte
    req="$HOME/.config/argos/requests/project"
    now=$(date +%s)
    tab=$(printf '\\t')

    usage() {
      echo "Uso: argos project create NOMBRE [--group GRUPO] [--path CARPETA] [--git]" >&2
      echo "     argos requests" >&2
      exit 2
    }
    clean() { printf '%s' "$1" | tr '\\t\\n\\r' '   ' | cut -c1-"$2"; }

    case "$1" in
      requests)
        pending=0
        for f in "$req"/*.req; do
          [ -f "$f" ] || continue
          IFS="$tab" read -r created git group name path < "$f"
          age=$((now - ${created:-0}))
          [ "$age" -gt 600 ] && continue
          pending=1
          echo "  proyecto «$name» en $path (hace $((age / 60)) min)"
        done
        [ "$pending" = 1 ] || echo "  (ninguno)"
        exit 0 ;;
      project)
        [ "$2" = "create" ] || usage
        shift 2 ;;
      *) usage ;;
    esac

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
      *[/:.]*|-*) echo "El nombre y el grupo no pueden llevar '/', ':' ni '.', ni empezar por '-'." >&2; exit 2 ;;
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
      */../*) echo "La carpeta no puede llevar '..'." >&2; exit 2 ;;
    esac
    case "$dir" in
      "$HOME"/*) ;;
      *) echo "La carpeta debe estar dentro de tu carpeta personal ($HOME)." >&2; exit 2 ;;
    esac
    dir=$(clean "$dir" 1024)
    id="$now$$"
    mkdir -p "$req" || exit 1
    printf '%s\\t%s\\t%s\\t%s\\t%s\\n' "$now" "$git" "$group" "$name" "$dir" > "$req/$id.req.tmp" && mv "$req/$id.req.tmp" "$req/$id.req" || exit 1
    echo "Pedido enviado: Argos mostrará al usuario «Claude quiere crear el proyecto ${name}» y debe aceptarlo."
    echo "Carpeta: $dir. Caduca en 10 minutos. Cuando acepte, el proyecto aparecerá en Argos."

    """

    /// Skill de Claude Code (en el servidor) que explica cuándo y cómo usar el script.
    static let skillContent = """
    ---
    name: argos
    description: Pedirle cosas a la app Argos del usuario, como crear un proyecto nuevo (carpeta + proyecto en su lista). Úsala cuando el usuario quiera empezar un proyecto nuevo o dices que lo vas a crear
    ---

    <!-- \(toolVersion) — instalado por la app Argos; se reinstala solo. -->

    # Pedirle cosas a Argos

    El usuario trabaja contigo desde **Argos**, una app (Mac, iPhone/iPad, Android) que se
    conecta a este servidor por SSH y organiza sus carpetas de trabajo como «proyectos».

    ## Crear un proyecto

    ```sh
    ~/.claude/skills/argos/argos project create "Tienda online" --group tienda --git
    ```

    - `NOMBRE`: el nombre del proyecto (sin `/`, `:` ni `.`).
    - `--group GRUPO`: grupo de la barra lateral (opcional).
    - `--path CARPETA`: carpeta del proyecto; por defecto `~/<nombre>`. Debe estar dentro de tu
      `HOME`; las rutas relativas cuelgan de él.
    - `--git`: inicia un repositorio git vacío en la carpeta.

    Argos le muestra «Claude quiere crear el proyecto …» y SOLO crea la carpeta y el proyecto
    si el usuario acepta. El pedido caduca a los 10 minutos. No lo repitas: mira si sigue
    pendiente con `~/.claude/skills/argos/argos requests`.

    ## Cómo usarlo

    - Úsalo cuando el usuario te pida empezar algo nuevo («crea un proyecto para…») y todavía
      no exista su carpeta en Argos. No crees proyectos por tu cuenta sin que lo pida.
    - Tras pedirlo, dile al usuario que lo acepte en Argos; no sigas trabajando en esa carpeta
      hasta que exista.
    - Esto no escribe en la configuración de Argos: solo deja una petición que él aprueba.

    """
}
