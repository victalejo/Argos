//
//  ClaudeAskCLI.swift
//  ArgosCore
//
//  El comando `~/.config/argos/bin/argos` que Argos instala en el SERVIDOR (POSIX sh). El
//  script está en `ClaudeAskCLIScript.swift`; aquí, sus constantes y la instalación.
//
//  - `argos ask`: Claude pregunta al usuario en vez de pararse:
//
//        argos ask "¿Borro la tabla vieja o la migro?" --option Migrar --option Borrar \
//            --option Esperar --default Esperar --timeout 30m [--context "texto breve"]
//
//    Crea `~/.config/argos/asks/<id>/meta` (clave=valor; ver `ClaudeAsk`), espera a que
//    aparezca `answer` y escribe la respuesta por stdout. El plazo se recorta a [5 min, 8 h]
//    (sin plazo, 30 min). `answer` se crea con `ln` (atómico; falla si ya existe): la app y
//    el propio script (plazo vencido → opción por defecto) compiten y gana uno solo. Tope en
//    el servidor: 3 pendientes y 10 por hora por proyecto, 6 pendientes y 20 por hora en todo
//    el servidor; pasado el tope, sale con 5 e imprime la opción por defecto.
//    El Bash de Claude Code corta a los 10 min, así que se espera por tramos
//    (`ARGOS_ASK_CHUNK`, 540 s; solo se puede acortar): sale con 4 y se sigue con `--wait`.
//    Mientras espera renueva `alive`; la app solo enseña preguntas con alguien esperando.
//
//    LÍMITE CONOCIDO: cualquier proceso del usuario en el servidor (Claude incluido) puede
//    escribir `answer`. No hay forma robusta de autenticar la respuesta en el servidor: la
//    app escribe `via=argos-app` y su dispositivo, y avisa de las respuestas que no los
//    traen, pero `argos ask` es para preguntar, no una barrera de seguridad.
//  - `argos status`: consulta de solo lectura (uso de Claude y presupuesto, si el usuario
//    está mirando —latido `presence/` del sondeo de la app, ver `ClaudePresence`— y memoria).
//  - `argos notify` y `argos show`: avisos y archivos (ver `ClaudeNote`), con tope por
//    proyecto (3 urgentes/hora, 20 en 24 h) y global (5 urgentes/hora, 40 en 24 h).
//
//  Códigos de salida de `ask`: 0 respondió el usuario · 3 venció el plazo · 4 sigue
//  pendiente · 5 tope de preguntas (se imprime la opción por defecto) · 2 uso incorrecto ·
//  1 otro error.
//

import Foundation

enum ClaudeAskCLI {

    /// Versión del comando y de la skill (número creciente). Se reinstalan solo si la
    /// instalada es MÁS VIEJA: una app antigua no pisa la versión de una más nueva.
    static let toolVersionNumber = 3
    static var toolVersion: String { "argos-cli v\(toolVersionNumber)" }

    static let binRelativePath = ".config/argos/bin/argos"
    static let asksRelativePath = ".config/argos/asks"
    static let skillRelativeDir = ".claude/skills/argos-preguntar"

    /// Plazo (segundos): por defecto, mínimo y máximo.
    static let defaultTimeout = 30 * 60
    static let minTimeout = 5 * 60
    static let maxTimeout = 8 * 60 * 60

    /// Límites de lo que se guarda (caracteres; el script guarda hasta 4 bytes por carácter
    /// y la app recorta: así no se corta UTF-8 a medias).
    static let maxQuestion = 500
    static let maxContext = 1000
    static let maxOption = 80
    static let maxOptions = 8
    static let maxAnswer = 2000

    /// Topes de preguntas (también en `ClaudeNoteLimiter` para las notificaciones).
    static let maxPendingPerProject = 3
    static let maxPerHourPerProject = 10
    static let maxPendingGlobal = 6
    static let maxPerHourGlobal = 20

    enum ExitCode {
        static let answered: Int32 = 0
        static let expired: Int32 = 3
        static let pending: Int32 = 4
        static let limited: Int32 = 5
        static let usage: Int32 = 2
    }

    /// Instala (o actualiza) el comando y, si hay `~/.claude`, la skill, solo si faltan o son
    /// de una versión anterior. Escribe en un temporal y lo coloca con `mv` (el Mac y el
    /// iPhone pueden instalar a la vez).
    static var installCommand: String {
        // Líneas sueltas unidas con `joined` (una concatenación larga ahoga al compilador de la CI).
        let script: String = Self.script
        let skill: String = ClaudeAskSkill.content
        let header: String = "b=\"$HOME/\(binRelativePath)\"; s=\"$HOME/\(skillRelativeDir)\"; want=\(toolVersionNumber)"
        // Versión instalada (0 si no hay o no se reconoce).
        let version: String = "ver() { v=$(sed -n 's/.*argos-cli v\\([0-9][0-9]*\\).*/\\1/p' \"$1\" 2>/dev/null | head -n 1); "
            + "case \"$v\" in ''|*[!0-9]*) echo 0 ;; *) echo \"$v\" ;; esac; }"
        let binHeredoc: String = "cat > \"$b.tmp.$$\" <<'ARGOS_CLI_SCRIPT'\n" + script + "ARGOS_CLI_SCRIPT"
        let skillHeredoc: String = "cat > \"$s/SKILL.md.tmp.$$\" <<'ARGOS_CLI_SKILL'\n" + skill + "ARGOS_CLI_SKILL"
        let lines: [String] = [
            header,
            version,
            "nb=1; [ \"$(ver \"$b\")\" -ge \"$want\" ] && nb=0",
            "ns=0; [ -d \"$HOME/.claude\" ] && [ \"$(ver \"$s/SKILL.md\")\" -lt \"$want\" ] && ns=1",
            "if [ \"$nb\" = 1 ]; then",
            "mkdir -p \"${b%/*}\" || exit 1",
            binHeredoc,
            "chmod 755 \"$b.tmp.$$\" && mv -f \"$b.tmp.$$\" \"$b\" || { rm -f \"$b.tmp.$$\"; exit 1; }",
            "fi",
            "[ \"$ns\" = 1 ] || exit 0",
            "mkdir -p \"$s\" || exit 1",
            skillHeredoc,
            "mv -f \"$s/SKILL.md.tmp.$$\" \"$s/SKILL.md\" || { rm -f \"$s/SKILL.md.tmp.$$\"; exit 1; }",
        ]
        return ShellQuoting.posixShell(lines.joined(separator: "\n") + "\n")
    }
}
