//
//  PushScript.swift
//  ArgosCore
//
//  Avisos push REALES (opcionales, desactivados por defecto): un hook de Claude Code en el
//  servidor avisa a un relay propio (`relay/`, un Worker de Cloudflare) y este a APNs. Es la
//  única excepción al «sin servidor intermedio» de Argos, y solo si el usuario la activa.
//
//  El script se instala en `~/.config/argos/claude-push-v1.sh` y lo ejecutan los hooks
//  `Notification` (Claude espera permiso o respuesta) y `Stop` (terminó). Lo que sale del
//  servidor es SOLO el tipo de aviso y el NOMBRE de la carpeta del proyecto (o nada, con
//  `ARGOS_PUSH_NO_NAME`/`names=0`): nunca el mensaje, el prompt ni la salida de Claude.
//
//  Credenciales: `~/.config/argos/push.conf` (0600), una línea por dispositivo:
//  `<url del relay>\t<id>.<secreto>[\tnames=0]`. El secreto viaja a `curl` por su entrada
//  estándar (`-K -`), nunca en la línea de comandos (se vería en `ps`).
//

import Foundation

enum PushScript {

    static let version = 1
    static let installedRelativePath = ".config/argos/claude-push-v\(version).sh"
    static let configRelativePath = ".config/argos/push.conf"
    static let processName = "argos-push"
    /// Un mismo aviso (tipo + proyecto) no se repite antes de estos segundos.
    static let throttleSeconds = 8

    static let source = #"""
    # argos-push 1: avisa a tu relay de Argos (Claude terminó / te necesita). Lo instala Argos.
    # Se ejecuta desde un hook de Claude Code: JSON por stdin; siempre sale con 0 y sin salida.
    exec >/dev/null 2>&1
    conf="${ARGOS_PUSH_CONF:-$HOME/.config/argos/push.conf}"
    [ -f "$conf" ] || exit 0
    command -v curl >/dev/null 2>&1 || exit 0
    LC_ALL=C; export LC_ALL
    input=$(head -c 16384)
    event=$(printf '%s' "$input" | sed -n 's/.*"hook_event_name"[[:space:]]*:[[:space:]]*"\([A-Za-z]*\)".*/\1/p' | head -n 1)
    case $event in
      Stop) kind=done ;;
      Notification) kind=needs ;;
      *) exit 0 ;;
    esac
    cwd=$(printf '%s' "$input" | sed -n 's/.*"cwd"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
    project=${cwd##*/}
    # Solo caracteres seguros para el JSON y para el archivo de curl (nada de comillas ni barras).
    project=$(printf '%s' "$project" | tr -cd 'A-Za-z0-9 ._\200-\377-' | cut -c1-60)
    # Un aviso idéntico reciente no se repite.
    state="${ARGOS_PUSH_STATE:-$HOME/.config/argos/push.last}"
    now=$(date +%s)
    last=$(cat "$state" 2>/dev/null)
    case "$last" in
      "$kind $project "*) t=${last##* }; case $t in ''|*[!0-9]*) ;; *) [ $((now - t)) -lt \#(throttleSeconds) ] && exit 0 ;; esac ;;
    esac
    printf '%s %s %s\n' "$kind" "$project" "$now" > "$state" 2>/dev/null
    while IFS="$(printf '\t')" read -r url token opts; do
      case $url in https://*) ;; *) continue ;; esac
      case $token in *[!A-Za-z0-9._-]*|'') continue ;; esac
      case $url in *[!A-Za-z0-9:/._-]*) continue ;; esac
      name=$project
      case $opts in *names=0*) name= ;; esac
      body="{\"kind\":\"$kind\",\"project\":\"$name\"}"
      # La petición va en un archivo de configuración por stdin: el secreto no sale en `ps`.
      printf 'url = "%s/v1/notify"\nheader = "Authorization: Bearer %s"\nheader = "Content-Type: application/json"\ndata = "%s"\n' \
        "${url%/}" "$token" "$(printf '%s' "$body" | sed 's/"/\\"/g')" \
        | curl -sS -K - --max-time 8 -o /dev/null &
    done < "$conf"
    wait
    exit 0
    """#
}

/// Hook del aviso push en `~/.claude/settings.json` (lógica pura). APARTE de los del
/// indicador y de los puntos: marcador propio, así que instalarlos o quitarlos no lo toca.
enum PushHookInstaller {

    static let marker = "argos-push"
    static let events = ["Notification", "Stop"]
    static let timeout = 15

    /// Ejecuta el script instalado (si está) sin salida y siempre con éxito (nunca debe
    /// molestar a Claude ni bloquear nada).
    static var command: String {
        "f=\"$HOME/\(PushScript.installedRelativePath)\"; [ -f \"$f\" ] && sh \"$f\" >/dev/null 2>&1; exit 0 # \(marker)"
    }

    static func isInstalled(in settings: [String: Any]) -> Bool {
        let all = groups(settings)
        return events.allSatisfy { event in
            all[event, default: []].contains { group in
                group["matcher"] == nil && handlers(group).contains { $0["command"] as? String == command }
            }
        }
    }

    static func hasAny(in settings: [String: Any]) -> Bool {
        groups(settings).values.contains { $0.contains { handlers($0).contains(where: isOurs) } }
    }

    static func installing(into settings: [String: Any]) -> [String: Any] {
        var result = removing(from: settings)
        var hooks = result["hooks"] as? [String: Any] ?? [:]
        for event in events {
            let group: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": timeout] as [String: Any]]]
            hooks[event] = (hooks[event] as? [[String: Any]] ?? []) + [group]
        }
        result["hooks"] = hooks
        return result
    }

    static func removing(from settings: [String: Any]) -> [String: Any] {
        guard var hooks = settings["hooks"] as? [String: Any] else { return settings }
        for (name, value) in hooks {
            guard let eventGroups = value as? [[String: Any]] else { continue }
            let cleaned: [[String: Any]] = eventGroups.compactMap { group in
                let original = handlers(group)
                let kept = original.filter { !isOurs($0) }
                if kept.count == original.count { return group }
                guard !kept.isEmpty else { return nil }
                var copy = group
                copy["hooks"] = kept
                return copy
            }
            hooks[name] = cleaned.isEmpty ? nil : cleaned
        }
        var result = settings
        result["hooks"] = hooks.isEmpty ? nil : hooks
        return result
    }

    private static func groups(_ settings: [String: Any]) -> [String: [[String: Any]]] {
        (settings["hooks"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [[String: Any]] }
    }

    private static func handlers(_ group: [String: Any]) -> [[String: Any]] {
        group["hooks"] as? [[String: Any]] ?? []
    }

    private static func isOurs(_ handler: [String: Any]) -> Bool {
        (handler["command"] as? String)?.hasSuffix("# \(marker)") ?? false
    }
}
