package com.iaportafolio.argos.core.checkpoints

/**
 * Puntos de restauración por el canal de comandos de la conexión compartida (port de
 * `ArgosCore/Git/SSHCheckpoints.swift` y del bloque de `SSHServicing.swift`). Aparte de
 * [com.iaportafolio.argos.core.SSHServicing], como `GitOperations`, para no obligar a los dobles
 * de prueba a implementarlo. El hook de captura y su script solo se instalan cuando el usuario
 * activa la función en un proyecto ([installCheckpointHook]).
 */
interface CheckpointOperations {
    /** Ejecuta un comando de [CheckpointCommands] (plazo largo). No lanza por el código de salida. */
    suspend fun runCheckpointCommand(command: String): CheckpointCommandOutput

    /** ¿Están el hook y el script en su versión actual? */
    suspend fun checkpointHookInstalled(): Boolean

    /** Sube el script (antes que settings.json: un hook sin script no hace nada) y añade el hook. */
    suspend fun installCheckpointHook()

    /** Quita el hook de settings.json y borra el script del servidor. */
    suspend fun uninstallCheckpointHook()

    /**
     * Si el usuario ya activó los puntos en este servidor, deja el hook y el script en su versión
     * actual. Nunca los añade donde no estaban. Devuelve si escribió.
     */
    suspend fun upgradeCheckpointHookIfOutdated(): Boolean
}

/** Instalación del hook de captura en el servidor (solo al activar la función). */
interface CheckpointHookControl {
    suspend fun isInstalled(): Boolean
    suspend fun install()
    suspend fun uninstall()

    companion object {
        fun of(operations: CheckpointOperations): CheckpointHookControl = object : CheckpointHookControl {
            override suspend fun isInstalled(): Boolean = operations.checkpointHookInstalled()
            override suspend fun install() = operations.installCheckpointHook()
            override suspend fun uninstall() = operations.uninstallCheckpointHook()
        }
    }
}
