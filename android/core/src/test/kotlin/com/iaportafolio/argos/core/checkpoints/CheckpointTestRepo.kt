package com.iaportafolio.argos.core.checkpoints

import com.iaportafolio.argos.core.ShellQuoting
import com.iaportafolio.argos.core.status.CheckpointHookInstaller
import java.io.File
import java.nio.file.Files

/**
 * Repositorio git temporal (con su propio `$HOME`) para ejecutar DE VERDAD el script de los puntos
 * con `/bin/sh` (port de `CheckpointTestSupport.swift`). Cada script de preparación comprueba con
 * `pwd -P` que corre dentro de su carpeta temporal antes de tocar nada.
 */
class CheckpointTestRepo(name: String = "mi proyecto", enabled: Boolean = true) : AutoCloseable {

    val base: File = Files.createTempDirectory("argos-cp-").toFile().canonicalFile
    val home: File = File(base, "home").apply { mkdirs() }
    val repo: File = File(base, name).apply { mkdirs() }

    data class Run(val exitCode: Int, val stdout: String, val stderr: String)

    init {
        git("init -q && git config user.email t@t && git config user.name Test && git config commit.gpgsign false")
        if (enabled) git("config argos.checkpoints true")
    }

    override fun close() {
        base.deleteRecursively()
    }

    private fun environment(builder: ProcessBuilder) = builder.environment().apply {
        clear()
        put("HOME", home.path)
        put("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
        put("LANG", "C.UTF-8")
        put("GIT_CONFIG_NOSYSTEM", "1")
    }

    fun exec(arguments: List<String>, stdin: String? = null, cwd: File = repo): Run {
        val builder = ProcessBuilder(arguments).directory(cwd)
        environment(builder)
        val errors = File.createTempFile("stderr", ".txt", base)
        builder.redirectError(errors)
        try {
            val process = builder.start()
            process.outputStream.use { out -> stdin?.let { out.write(it.toByteArray(Charsets.UTF_8)) } }
            val stdout = process.inputStream.readBytes().toString(Charsets.UTF_8)
            val code = process.waitFor()
            return Run(code, stdout, errors.readText())
        } finally {
            errors.delete()
        }
    }

    /** Script de preparación en el repo: falla si no está dentro de [base] o si sale con error. */
    fun sh(script: String): Run {
        val guard = "case \"\$(pwd -P)\" in ${ShellQuoting.singleQuoted(base.path)}/*) ;; *) echo fuera >&2; exit 99 ;; esac; "
        val result = exec(listOf("/bin/sh", "-c", guard + script))
        check(result.exitCode == 0) { "script de prueba: $script\n${result.stderr}" }
        return result
    }

    fun git(arguments: String): Run = sh("git $arguments")

    /** Un modo del script, como lo lanza la app. */
    fun checkpoint(vararg arguments: String): Run =
        exec(listOf("/bin/sh", "-c", CheckpointScript.source, CheckpointScript.PROCESS_NAME) + arguments)

    /** Simula el hook `UserPromptSubmit`: el comando instalado con `/bin/sh -c` y el JSON por stdin. */
    fun hook(prompt: String = "Arregla el bug", session: String = "sesion-1"): Run {
        installScript()
        val json = "{\"cwd\":${quoteJson(repo.path)},\"hook_event_name\":\"UserPromptSubmit\"," +
            "\"permission_mode\":\"default\",\"prompt\":${quoteJson(prompt)},\"session_id\":${quoteJson(session)}," +
            "\"transcript_path\":\"/x/t.jsonl\"}"
        return exec(listOf("/bin/sh", "-c", CheckpointHookInstaller.COMMAND), stdin = json)
    }

    fun installScript() {
        val file = File(home, CheckpointScript.INSTALLED_RELATIVE_PATH)
        file.parentFile.mkdirs()
        file.writeText(CheckpointScript.source)
    }

    fun write(relativePath: String, content: String) {
        val file = File(repo, relativePath)
        file.parentFile.mkdirs()
        file.writeText(content)
    }

    fun read(relativePath: String): String? = File(repo, relativePath).takeIf { it.exists() }?.readText()

    fun exists(relativePath: String): Boolean = File(repo, relativePath).exists()

    /** Runner del modelo: el comando tal como iría por SSH, con `/bin/sh -c` desde `$HOME`. */
    val runner: suspend (String) -> CheckpointCommandOutput = { command ->
        val result = exec(listOf("/bin/sh", "-c", command), cwd = home)
        CheckpointCommandOutput(result.stdout, result.stderr, result.exitCode)
    }

    private fun quoteJson(value: String): String =
        "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n") + "\""
}

/** Doble del hook de captura. */
class FakeCheckpointHooks : CheckpointHookControl {
    var installed = false
    var installs = 0
    var uninstalls = 0

    override suspend fun isInstalled(): Boolean = installed

    override suspend fun install() {
        installs++
        installed = true
    }

    override suspend fun uninstall() {
        uninstalls++
        installed = false
    }
}
