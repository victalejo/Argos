//
//  VaultCommands.swift
//  ArgosCore
//
//  Comandos de la app para la bóveda (texto puro: goldens) y los datos que viajan por
//  stdin. Cada comando lleva el script entero, así que funciona aunque el instalado sea
//  de otra versión o no exista.
//

import Foundation

enum VaultCommands {

    /// Salida de `store` y `unlock` que confirma el éxito.
    static let okPrefix = "ARGOS_VAULT_OK"

    static func command(_ mode: String, _ arguments: [String] = []) -> String {
        ([ShellQuoting.posixShell(VaultScript.source), VaultScript.processName, mode] + arguments.map(ShellQuoting.singleQuoted))
            .joined(separator: " ")
    }

    static func status() -> String { command("status") }
    static func lock() -> String { command("lock") }
    /// Los modos con stdin responden con UNA línea; los errores de stderr se unen a stdout
    /// para que esa línea llegue siempre.
    static func unlock() -> String { command("unlock") + " 2>&1" }
    static func dump() -> String { command("dump") }
    static func audit(limit: Int) -> String { command("audit", [String(max(1, limit))]) }

    static func store(name: String, isNew: Bool) -> String {
        command("store", isNew ? [name, "--new"] : [name]) + " 2>&1"
    }

    static func delete(name: String) -> String { command("delete", [name]) }

    static func grant(name: String, expiresAt: Int, uses: VaultGrantUses, signature: String, requestID: String?) -> String {
        command("grant", [name, String(expiresAt), uses.rawValue, signature] + (requestID.map { [$0] } ?? []))
    }

    static func deny(requestID: String) -> String { command("deny", [requestID]) }

    /// Sección del sondeo: solicitudes de aprobación pendientes (las de más de una hora se
    /// borran). Sin bóveda no imprime nada.
    static let pollCommand = #"{ d="$HOME/.config/argos/vault/requests"; if [ -d "$d" ]; then "#
        + #"find "$d" -type f -mmin +60 -exec rm -f {} + 2>/dev/null; "#
        + #"for f in "$d"/*; do [ -f "$f" ] && head -n 1 "$f"; done; fi; :; }"#

    /// Tras subir el script con `writeHomeFilePrivately` (600): ejecutable solo por el dueño.
    static func markInstalledExecutable() -> String {
        "chmod 700 \"$HOME/\(VaultScript.installedRelativePath)\""
    }

    /// stdin de `store`: meta, `--`, el archivo de valor y `end`.
    static func storeInput(meta: VaultSecretMeta, valueFile: String) -> Data {
        var text = meta.serialized() + "--\n" + valueFile
        if !text.hasSuffix("\n") { text += "\n" }
        return Data((text + "end\n").utf8)
    }
}

enum VaultError: LocalizedError, Equatable {
    case notInitialized
    case alreadyInitialized
    case corruptHeader
    case newerFormat
    case wrongPassphrase
    case weakPassphrase
    case invalidName(String)
    case invalidMeta
    case exists(String)
    case corruptValue(String)
    case locked
    case noOpenSSL
    case server(String)
    case unavailable
    case noDeviceKey
    case presenceDenied
    /// Desbloqueo largo pedido con secretos que no son de oficina (o sin secretos).
    case longUnlockNotAllowed([String])

    var errorDescription: String? {
        switch self {
        case .notInitialized:
            return String(localized: "Este servidor aún no tiene bóveda. Créala con una frase maestra.")
        case .alreadyInitialized:
            return String(localized: "Este servidor ya tiene una bóveda: desbloquéala con su frase maestra.")
        case .corruptHeader:
            return String(localized: "El archivo de la bóveda (~/.config/argos/vault/vault.json) está dañado; no se modificó.")
        case .newerFormat:
            return String(localized: "La bóveda la creó una versión más nueva de Argos. Actualiza la app para usarla.")
        case .wrongPassphrase:
            return String(localized: "La frase maestra no es correcta.")
        case .weakPassphrase:
            return String(localized: "La frase maestra debe tener al menos 12 caracteres.")
        case .invalidName(let name):
            return String(localized: "«\(name)» no es un nombre válido: usa letras, números y _ (empieza por letra, hasta 64).")
        case .invalidMeta:
            return String(localized: "Los datos del secreto no son válidos: sin saltos de línea y, si es por proyecto, al menos un proyecto.")
        case .exists(let name):
            return String(localized: "Ya existe un secreto llamado «\(name)».")
        case .corruptValue(let name):
            return String(localized: "El secreto «\(name)» no supera la verificación de integridad o se cifró con otra clave.")
        case .locked:
            return String(localized: "La bóveda está bloqueada en el servidor.")
        case .noOpenSSL:
            return String(localized: "El servidor no tiene openssl (≥ 1.1.1), que la bóveda necesita.")
        case .server(let detail):
            return String(localized: "La bóveda del servidor respondió con un error: \(detail)")
        case .unavailable:
            return String(localized: "La bóveda no está disponible en esta conexión.")
        case .noDeviceKey:
            return String(localized: "Este dispositivo no recuerda la clave de la bóveda: ábrela con su frase maestra en «Bóveda de secretos…».")
        case .presenceDenied:
            return String(localized: "No se confirmó tu identidad.")
        case .longUnlockNotAllowed(let names) where names.isEmpty:
            return String(localized: "El desbloqueo largo necesita al menos un secreto de oficina en esta bóveda.")
        case .longUnlockNotAllowed(let names):
            return String(localized: "El desbloqueo largo solo se permite si todos los secretos de la bóveda son de oficina. No lo son: \(names.joined(separator: ", ")).")
        }
    }
}
