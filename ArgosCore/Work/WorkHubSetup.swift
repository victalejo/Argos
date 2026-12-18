//
//  WorkHubSetup.swift
//  ArgosCore
//
//  Montar el central del log de trabajo (lógica pura): el script de root que crea la cuenta
//  `argos-hub` y deja el script y las claves de los nodos, el nombre de cada nodo y la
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

    /// Script para root en el central: crea la cuenta, instala `argos-hub` (de root, 755) y
    /// deja las claves de los nodos dados conservando las de otros nodos. Termina con
    /// `ARGOS_WORK_HUB_READY [allowusers <lista>]` o `ARGOS_WORK_HUB_FAILED <código>`
    /// (ver `RootReply`: los textos los pone la app, traducidos).
    static func rootScript(authorizedKeys lines: [String], nodes: [String]) -> String {
        let patterns = nodes
            .map { "-e \(ShellQuoting.singleQuoted("argos-node:\($0.replacingOccurrences(of: ".", with: "\\."))$"))" }
            .joined(separator: " ")
        let keep = patterns.isEmpty ? "cat \"$k\"" : "grep -v \(patterns) \"$k\""
        let account = WorkHubScript.account
        return """
        #!/bin/sh
        # Argos work hub: account \(account) whose only allowed command is argos-hub.
        set -u
        set -f
        umask 022
        fail() { echo "ARGOS_WORK_HUB_FAILED $1"; exit 1; }
        [ "$(id -u)" = 0 ] || fail root
        if ! id \(account) >/dev/null 2>&1; then
          useradd --system --create-home --shell /bin/sh \(account) 2>/dev/null \\
            || adduser --system --home /home/\(account) --shell /bin/sh \(account) >/dev/null 2>&1 \\
            || fail account
          usermod -p '*' \(account) 2>/dev/null || true
        fi
        h=$(getent passwd \(account) | cut -d: -f6)
        [ -n "$h" ] && [ -d "$h" ] || fail home
        mkdir -p /usr/local/lib/argos || fail install
        cat > /usr/local/lib/argos/argos-hub.new <<'ARGOS_HUB_SCRIPT'
        \(WorkHubScript.source)ARGOS_HUB_SCRIPT
        chown root:root /usr/local/lib/argos/argos-hub.new && chmod 755 /usr/local/lib/argos/argos-hub.new \\
          && mv -f /usr/local/lib/argos/argos-hub.new \(WorkHubScript.installPath) || fail install
        mkdir -p "$h/.ssh" && chown root:root "$h/.ssh" && chmod 755 "$h/.ssh" || fail ssh
        k="$h/.ssh/authorized_keys"
        { if [ -f "$k" ]; then \(keep); fi
        cat <<'ARGOS_HUB_KEYS'
        \(lines.joined(separator: "\n"))
        ARGOS_HUB_KEYS
        } > "$k.new" && chown root:root "$k.new" && chmod 644 "$k.new" && mv -f "$k.new" "$k" || fail keys
        mkdir -p "$h/.config/argos/work" && chown -R \(account) "$h/.config" && chmod 700 "$h/.config/argos/work" || fail log
        allow=
        if command -v sshd >/dev/null 2>&1; then
          allow=$(sshd -T 2>/dev/null | awk 'tolower($1) == "allowusers" { $1 = ""; print }')
          if [ -n "$allow" ] && printf '%s\\n' $allow | grep -qx '\(account)'; then allow=; fi
        fi
        echo "ARGOS_WORK_HUB_READY${allow:+ allowusers$allow}"

        """
    }

    /// Respuesta del script de root.
    enum RootReply: Equatable {
        /// `allowUsers`: si sshd solo admite a ciertos usuarios y `argos-hub` no está entre ellos.
        case ready(allowUsers: String?)
        case failed(String)

        init(_ line: String) {
            if line.hasPrefix("ARGOS_WORK_HUB_READY") {
                let rest = line.dropFirst("ARGOS_WORK_HUB_READY".count).trimmingCharacters(in: .whitespaces)
                let list = rest.hasPrefix("allowusers") ? rest.dropFirst("allowusers".count).trimmingCharacters(in: .whitespaces) : ""
                self = .ready(allowUsers: list.isEmpty ? nil : list)
            } else if line.hasPrefix("ARGOS_WORK_HUB_FAILED ") {
                self = .failed(String(line.dropFirst("ARGOS_WORK_HUB_FAILED ".count)))
            } else {
                self = .failed(String(line.prefix(200)))
            }
        }

        /// Texto para el usuario.
        var message: String? {
            switch self {
            case .ready(let allowUsers?):
                return String(localized: "El servidor SSH del central solo admite a: \(allowUsers). Añade \(WorkHubScript.account) a AllowUsers y recarga sshd.")
            case .ready(nil):
                return nil
            case .failed(let code):
                switch code {
                case "root": return String(localized: "El script del central necesita ejecutarse como root.")
                case "account": return String(localized: "No se pudo crear la cuenta \(WorkHubScript.account) en el central.")
                case "home": return String(localized: "La cuenta \(WorkHubScript.account) del central no tiene carpeta personal.")
                case "install": return String(localized: "No se pudo instalar argos-hub en /usr/local/lib/argos.")
                case "ssh", "keys": return String(localized: "No se pudieron guardar las claves de los servidores en el central.")
                case "log": return String(localized: "No se pudo preparar la carpeta de tareas del central.")
                default: return String(localized: "El central respondió algo inesperado: \(code)")
                }
            }
        }
    }

    /// Cómo ejecutar el script de root en el central: `root` si ya lo somos, `sudo` si hay
    /// sudo sin contraseña; si no imprime nada, el usuario lo ejecuta a mano.
    static let rootAccessCommand = #"if [ "$(id -u)" = 0 ]; then echo root; elif sudo -n true 2>/dev/null; then echo sudo; fi"#

    /// Comando que lee el script de root por stdin (nunca por argumentos).
    static func rootRunCommand(access: String) -> String? {
        switch access {
        case "root": return "sh -s"
        case "sudo": return "sudo -n sh -s"
        default: return nil
        }
    }
}
