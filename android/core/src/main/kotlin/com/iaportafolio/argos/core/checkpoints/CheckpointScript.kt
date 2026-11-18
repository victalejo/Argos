package com.iaportafolio.argos.core.checkpoints

/**
 * Script POSIX de los puntos de restauración por turno (port de `ArgosCore/Git/CheckpointScript.swift`).
 * El MISMO texto se instala en el servidor (`~/.config/argos/claude-checkpoint-v1.sh`, que ejecuta el
 * hook `UserPromptSubmit` de Claude Code) y viaja entero en cada comando de la app
 * (`sh -c '<script>' argos-checkpoint <modo> …`).
 *
 * El texto vive en el recurso `argos-checkpoint/claude-checkpoint-v1.sh`, copia byte a byte de la
 * salida de Swift (golden `checkpoint-script`): Mac, iPhone/iPad y Android comparten servidor, así
 * que toda la lógica delicada (límites, cerrojo, plazo, verificación por hash) es la misma.
 */
object CheckpointScript {

    /** Versión del script: va en el nombre del archivo instalado (y en el comando del hook). */
    const val VERSION = 1

    /** Ruta del script en el servidor, relativa a `$HOME`. */
    const val INSTALLED_RELATIVE_PATH = ".config/argos/claude-checkpoint-v$VERSION.sh"

    /** Puntos que se conservan por repositorio (y worktree). */
    const val MAX_CHECKPOINTS = 30

    /** Repositorio aparte de los puntos, dentro del directorio git del worktree. */
    const val STORE_NAME = "argos-checkpoints.git"

    /** Prefijo de las refs DENTRO del repositorio de puntos. */
    const val REF_PREFIX = "refs/checkpoints/"

    /** `$0` del script cuando la app lo ejecuta con `sh -c`. */
    const val PROCESS_NAME = "argos-checkpoint"

    private const val RESOURCE = "/argos-checkpoint/claude-checkpoint-v$VERSION.sh"

    val source: String by lazy {
        checkNotNull(CheckpointScript::class.java.getResource(RESOURCE)) { "falta el recurso $RESOURCE" }
            .readText(Charsets.UTF_8)
    }
}
