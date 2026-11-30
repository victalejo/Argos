package com.iaportafolio.argos.data

import android.content.Context
import android.content.SharedPreferences
import androidx.core.content.edit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/** Preferencias del terminal (equivalen a `@AppStorage("terminal.fontSize")` de iOS). */
data class TerminalSettings(
    val fontSizeSp: Int = DEFAULT_FONT_SIZE_SP,
    /** Mantener la pantalla encendida mientras el terminal está a la vista. */
    val keepScreenOn: Boolean = true,
    /** Seguir conectado en segundo plano con un servicio en primer plano. */
    val keepAliveInBackground: Boolean = true,
    /**
     * Pedir al teclado que no aprenda lo tecleado (IME_FLAG_NO_PERSONALIZED_LEARNING). Gboard y
     * otros lo muestran como modo incógnito, así que es opcional y viene desactivado.
     */
    val privateKeyboard: Boolean = false,
) {
    companion object {
        // 14sp: a 12 el texto del terminal se leía pequeño y sucio en el teléfono.
        const val DEFAULT_FONT_SIZE_SP = 14
        const val MIN_FONT_SIZE_SP = 6
        const val MAX_FONT_SIZE_SP = 32

        fun clampFontSize(sp: Int): Int = sp.coerceIn(MIN_FONT_SIZE_SP, MAX_FONT_SIZE_SP)
    }
}

interface TerminalSettingsStore {
    val settings: StateFlow<TerminalSettings>
    fun setFontSize(sp: Int)
    fun setKeepScreenOn(enabled: Boolean)
    fun setKeepAliveInBackground(enabled: Boolean)
    fun setPrivateKeyboard(enabled: Boolean)
}

/** [TerminalSettingsStore] sobre `SharedPreferences` (no son secretos). */
class SharedPreferencesTerminalSettings(context: Context) : TerminalSettingsStore {
    private val prefs: SharedPreferences = context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    private val state = MutableStateFlow(
        TerminalSettings(
            fontSizeSp = TerminalSettings.clampFontSize(prefs.getInt(KEY_FONT_SIZE, TerminalSettings.DEFAULT_FONT_SIZE_SP)),
            keepScreenOn = prefs.getBoolean(KEY_KEEP_SCREEN_ON, true),
            keepAliveInBackground = prefs.getBoolean(KEY_KEEP_ALIVE, true),
            privateKeyboard = prefs.getBoolean(KEY_PRIVATE_KEYBOARD, false),
        ),
    )
    override val settings: StateFlow<TerminalSettings> = state.asStateFlow()

    override fun setFontSize(sp: Int) {
        val clamped = TerminalSettings.clampFontSize(sp)
        if (clamped == state.value.fontSizeSp) return
        state.update { it.copy(fontSizeSp = clamped) }
        prefs.edit { putInt(KEY_FONT_SIZE, clamped) }
    }

    override fun setKeepScreenOn(enabled: Boolean) {
        state.update { it.copy(keepScreenOn = enabled) }
        prefs.edit { putBoolean(KEY_KEEP_SCREEN_ON, enabled) }
    }

    override fun setKeepAliveInBackground(enabled: Boolean) {
        state.update { it.copy(keepAliveInBackground = enabled) }
        prefs.edit { putBoolean(KEY_KEEP_ALIVE, enabled) }
    }

    override fun setPrivateKeyboard(enabled: Boolean) {
        state.update { it.copy(privateKeyboard = enabled) }
        prefs.edit { putBoolean(KEY_PRIVATE_KEYBOARD, enabled) }
    }

    private companion object {
        const val FILE = "terminal"
        const val KEY_FONT_SIZE = "terminal.fontSize"
        const val KEY_KEEP_SCREEN_ON = "terminal.keepScreenOn"
        const val KEY_KEEP_ALIVE = "terminal.keepAliveInBackground"
        const val KEY_PRIVATE_KEYBOARD = "terminal.privateKeyboard"
    }
}
