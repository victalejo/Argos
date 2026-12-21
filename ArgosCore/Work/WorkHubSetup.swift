//
//  WorkHubSetup.swift
//  ArgosCore
//
//  Montar el central del log de trabajo (lógica pura): el script que instala `argos-hub` con el
//  usuario del central (sin root) y deja las claves de los nodos, el nombre de cada nodo y la
//  elección de la host key del central que ve cada nodo (solo la que coincide con la huella
//  que la app ya verificó por TOFU: el nodo nunca confía a ciegas).
//

import Crypto
import Foundation

enum WorkHubSetup {

    /// Nombre de nodo a partir del nombre del servidor en Argos (`[A-Za-z0-9._-]`).
    static func nodeName(for serverName: String) -> String {
        let mapped = serverName.folding(options: .diacriticInsensitive, locale: nil)
            .map { char -> Character in
                char.isASCII && (char.isLetter || char.isNumber || char == "." || char == "_" || char == "-") ? char : "-"
            }
        var name = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        while name.contains("--") { name = name.replacingOccurrences(of: "--", with: "-") }
        name = String(name.prefix(48))
        return WorkHubScript.isValidNode(name) ? name : "node"
    }

    /// Nombres únicos para varios servidores (el segundo «dev» pasa a «dev-2»).
    static func nodeNames(for serverNames: [String]) -> [String] {
        var used: Set<String> = []
        return serverNames.map { serverName in
            let base = nodeName(for: serverName)
            var name = base
            var index = 2
            while used.contains(name) { name = "\(base)-\(index)"; index += 1 }
            used.insert(name)
            return name
        }
    }

    /// Comando que imprime las host keys del central tal como las ve un nodo.
    static func scanCommand(host: String, port: Int) -> String {
        "ssh-keyscan -T 10 -p \(port) \(ShellQuoting.singleQuoted(host)) 2>/dev/null"
    }

    /// De la salida de `ssh-keyscan`, la clave (`tipo base64`) cuya huella es `fingerprint`
    /// (`SHA256:…`, como la guarda la app). `nil` si ninguna coincide.
    static func matchingKey(scanOutput: String, fingerprint: String) -> String? {
        for line in scanOutput.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: " ")
            guard fields.count >= 3, let blob = Data(base64Encoded: String(fields[2])) else { continue }
            let digest = Data(SHA256.hash(data: blob)).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
            if "SHA256:\(digest)" == fingerprint { return "\(fields[1]) \(fields[2])" }
        }
        return nil
    }

    /// Comando que imprime el `HOME` del usuario del central (la ruta del script va en sus
    /// líneas de `authorized_keys`).
    static let homeCommand = #"printf '%s\n' "$HOME""#

    /// Ruta absoluta del script en el central, o `nil` si su `HOME` no es una ruta segura.
    static func hubPath(home output: String) -> String? {
        let home = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard home.count > 1, home.hasPrefix("/") else { return nil }
        let path = (home.hasSuffix("/") ? String(home.dropLast()) : home) + "/" + WorkHubScript.relativeInstallPath
        return WorkHubScript.isSafePath(path) ? path : nil
    }

    /// Script para el central, con el usuario de Argos (sin root): instala `argos-hub` en
    /// `~/.config/argos/bin` y deja en `~/.ssh/authorized_keys` las claves de los nodos dados,
    /// con el script como comando forzado. Del resto de `authorized_keys` no cambia ni un byte:
    /// si al reescribirlo no quedara idéntico, no lo toca y falla. Guarda antes una copia en
    /// `authorized_keys.argos-bak`. Termina con `ARGOS_WORK_HUB_READY` o
    /// `ARGOS_WORK_HUB_FAILED <código>` (ver `InstallReply`: los textos los pone la app).
    static func installScript(authorizedKeys lines: [String], nodes: [String]) -> String {
        let patterns = nodes
            .map { "-e \(ShellQuoting.singleQuoted("argos-node:\($0.replacingOccurrences(of: ".", with: "\\."))$"))" }
            .joined(separator: " ")
        let keep = patterns.isEmpty ? "cat \"$k\"" : "grep -v \(patterns) \"$k\""
        return """
        #!/bin/sh
        # Argos work hub: argos-hub runs as this user, only through the node keys below.
        set -u
        set -f
        umask 077
        fail() { [ -n "${k:-}" ] && rm -f -- "$k.argos-new" "$k.argos-a" "$k.argos-b"; echo "ARGOS_WORK_HUB_FAILED $1"; exit 1; }
        b="$HOME/.config/argos/bin"
        mkdir -p "$b" || fail install
        cat > "$b/argos-hub.new" <<'ARGOS_HUB_SCRIPT'
        \(WorkHubScript.source)ARGOS_HUB_SCRIPT
        chmod 700 "$b/argos-hub.new" && mv -f "$b/argos-hub.new" "$b/argos-hub" || fail install
        mkdir -p "$HOME/.config/argos/hub" && chmod 700 "$HOME/.config/argos/hub" || fail log
        mkdir -p "$HOME/.ssh" && chmod go-w "$HOME/.ssh" || fail ssh
        k="$HOME/.ssh/authorized_keys"
        if [ ! -f "$k" ]; then : > "$k" && chmod 600 "$k" || fail keys; fi
        [ -r "$k" ] || fail keys
        { \(keep)
        cat <<'ARGOS_HUB_KEYS'
        \(lines.joined(separator: "\n"))
        ARGOS_HUB_KEYS
        } > "$k.argos-new" || fail keys
        # Lo que no es de un nodo de Argos tiene que quedar exactamente igual.
        grep -v ' argos-node:' "$k" > "$k.argos-a"; grep -v ' argos-node:' "$k.argos-new" > "$k.argos-b"
        cmp -s "$k.argos-a" "$k.argos-b" || fail keys
        cp -p "$k" "$k.argos-bak" || fail keys
        chmod 600 "$k.argos-new" && mv -f "$k.argos-new" "$k" || fail keys
        rm -f -- "$k.argos-a" "$k.argos-b"
        echo "ARGOS_WORK_HUB_READY"

        """
    }

    /// Respuesta del script del central.
    enum InstallReply: Equatable {
        case ready
        case failed(String)

        init(_ output: String) {
            let line = output.split(separator: "\n").last.map(String.init) ?? ""
            if line == "ARGOS_WORK_HUB_READY" {
                self = .ready
            } else if line.hasPrefix("ARGOS_WORK_HUB_FAILED ") {
                self = .failed(String(line.dropFirst("ARGOS_WORK_HUB_FAILED ".count)))
            } else {
                self = .failed(String(line.prefix(200)))
            }
        }

        /// Texto para el usuario (`nil` si salió bien).
        var message: String? {
            switch self {
            case .ready:
                return nil
            case .failed(let code):
                switch code {
                case "install": return String(localized: "No se pudo instalar argos-hub en el central.")
                case "ssh", "keys": return String(localized: "No se pudieron guardar las claves de los servidores en el central. Su authorized_keys queda como estaba.")
                case "log": return String(localized: "No se pudo preparar la carpeta de tareas del central.")
                default: return String(localized: "El central respondió algo inesperado: \(code)")
                }
            }
        }
    }
}
