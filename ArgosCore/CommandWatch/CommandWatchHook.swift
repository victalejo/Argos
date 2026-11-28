//
//  CommandWatchHook.swift
//  ArgosCore
//
//  Integración de shell OPCIONAL de «Avísame cuando termine» (desactivada por defecto; se
//  instala solo tras confirmar el usuario, viendo este texto tal cual). Un bloque marcado
//  al final de ~/.zshrc o ~/.bashrc (ver `ShellRcBlockKind`) que, dentro de tmux, guarda en
//  opciones del panel lo que un proceso ajeno no puede saber:
//
//  - `@argos_cw_pid`: el PID del shell que lleva el hook (el vigilante solo se fía del hook
//    si es el shell del panel, no uno anidado).
//  - `@argos_cmd`, `@argos_cmd_start`: la orden que empieza y su hora (zsh; en bash ≥ 4.4
//    solo la hora, con PS0).
//  - `@argos_exit`, `@argos_exit_at`, `@argos_exit_n`: el código de salida del último
//    comando, su hora y un contador por shell (`<pid>.<n>`), que es lo que mira el vigilante.
//
//  Con «Avisar siempre de comandos de más de N minutos» (`~/.config/argos/watch/always`),
//  al terminar uno largo llama a `watch.sh auto`, que decide y escribe el aviso.
//  No emite OSC 133 (eso es de las marcas de prompt) y no hace nada fuera de tmux.
//

import Foundation

enum CommandWatchHook {

    // Lo que se escribe en el servidor no se traduce: marcas y comentarios neutros.
    static let beginMarker = "# >>> argos cmdwatch >>>"
    static let endMarker = "# <<< argos cmdwatch <<<"
    /// Versión del bloque: al cambiar, «instalar» sustituye el viejo.
    static let version = 1

    static func block(for shell: ShellIntegrationBlock.Shell) -> String {
        let header = [
            beginMarker,
            "# v\(version) - Argos: saves each command's exit status in tmux pane options",
            "# (\"Notify me when it finishes\"). Remove it from Argos, or delete this whole block.",
        ]
        return (header + body(for: shell) + [endMarker]).joined(separator: "\n")
    }

    private static let script = "~/\(CommandWatchScript.scriptRelativePath)"
    private static let always = "~/\(CommandWatchScript.thresholdRelativePath)"

    private static func body(for shell: ShellIntegrationBlock.Shell) -> [String] {
        switch shell {
        case .zsh: return zshBody
        case .bash: return bashBody
        }
    }

    private static let guardCondition =
        "[[ -n \"${TMUX-}\" ]] && [[ -n \"${TMUX_PANE-}\" ]] && [[ \"${ARGOS_CMDWATCH-}\" != \"$TMUX_PANE\" ]]"

    /// Lo mismo en los dos shells: código, hora y contador; `@argos_cmd_start` se borra.
    private static let setExit = "tmux set -p -t \"$TMUX_PANE\" @argos_exit \"$s\" \\; set -p -t \"$TMUX_PANE\" @argos_exit_at \"$now\" "
        + "\\; set -p -t \"$TMUX_PANE\" @argos_exit_n \"$$.$_argos_cw_n\" \\; set -pu -t \"$TMUX_PANE\" @argos_cmd_start 2>/dev/null"

    private static var zshBody: [String] {
        [
            "if [[ -o interactive ]] && \(guardCondition); then",
            "  export ARGOS_CMDWATCH=\"$TMUX_PANE\"",
            "  zmodload -F zsh/datetime p:EPOCHSECONDS 2>/dev/null",
            "  autoload -Uz add-zsh-hook",
            "  typeset -g _argos_cw_n=0 _argos_cw_t=",
            "  tmux set -p -t \"$TMUX_PANE\" @argos_cw_pid \"$$\" 2>/dev/null",
            "  _argos_cw_preexec() {",
            "    _argos_cw_t=${EPOCHSECONDS:-$(date +%s)}",
            "    tmux set -p -t \"$TMUX_PANE\" @argos_cmd \"${${1//[[:cntrl:]]/ }[1,300]}\" \\; set -p -t \"$TMUX_PANE\" @argos_cmd_start \"$_argos_cw_t\" 2>/dev/null",
            "  }",
            "  _argos_cw_precmd() {",
            "    local s=$? now",
            "    [[ -n \"$_argos_cw_t\" ]] || return $s",
            "    now=${EPOCHSECONDS:-$(date +%s)}",
            "    _argos_cw_n=$(( _argos_cw_n + 1 ))",
            "    " + setExit,
            "    if (( now - _argos_cw_t >= 60 )) && [[ -r \(always) ]]; then",
            "      sh \(script) auto \"$TMUX_PANE\" \"$s\" \"$_argos_cw_t\" \"$now\" </dev/null >/dev/null 2>&1 &!",
            "    fi",
            "    _argos_cw_t=",
            "    return $s",
            "  }",
            "  precmd_functions=(_argos_cw_precmd $precmd_functions)",
            "  add-zsh-hook preexec _argos_cw_preexec",
            "fi",
        ]
    }

    private static var bashBody: [String] {
        [
            "if [[ $- == *i* ]] && \(guardCondition); then",
            "  export ARGOS_CMDWATCH=\"$TMUX_PANE\"",
            "  _argos_cw_n=0",
            "  tmux set -p -t \"$TMUX_PANE\" @argos_cw_pid \"$$\" 2>/dev/null",
            "  _argos_cw_prompt() {",
            "    local s=$? now st",
            "    now=${EPOCHSECONDS:-$(date +%s)}",
            "    _argos_cw_n=$(( _argos_cw_n + 1 ))",
            "    if [[ -r \(always) ]]; then",
            "      st=$(tmux show -pqv -t \"$TMUX_PANE\" @argos_cmd_start 2>/dev/null)",
            "      if [[ $st =~ ^[0-9]+$ ]] && (( now - st >= 60 )); then",
            "        ( sh \(script) auto \"$TMUX_PANE\" \"$s\" \"$st\" \"$now\" </dev/null >/dev/null 2>&1 & )",
            "      fi",
            "    fi",
            "    " + setExit,
            "    return $s",
            "  }",
            "  PROMPT_COMMAND=\"_argos_cw_prompt${PROMPT_COMMAND:+;$PROMPT_COMMAND}\"",
            "  if (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4) )); then",
            "    _argos_cw_ps0() { tmux set -p -t \"$TMUX_PANE\" @argos_cmd_start \"${EPOCHSECONDS:-$(date +%s)}\" >/dev/null 2>&1; }",
            "    PS0='$(_argos_cw_ps0)'\"${PS0-}\"",
            "  fi",
            "fi",
        ]
    }
}
