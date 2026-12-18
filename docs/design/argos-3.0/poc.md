# Prueba de concepto (fase 0)

Antes de escribir código en Argos hay que confirmar lo que el diseño **supone y no está
probado**. Todo se hace a mano en el servidor central y en uno de desarrollo, sin tocar la
app. Duración orientativa: un día de montaje y unos días de observación.

## Qué validar

| # | Pregunta | Cómo | Éxito |
|---|---|---|---|
| 1 | ~~¿Aguanta `/rc` en una sesión interactiva de Claude Code dentro de tmux, en el servidor, durante días?~~ | Descartada (2026-12-16): el usuario no necesita `/rc` en la oficina | — |
| 2 | ¿Funciona la mensajería entre sesiones locales con sesiones en tmux sin cliente conectado? | Aplazada: en la prueba los puestos son ejecuciones `-p` por ronda (ver [montaje](poc/README.md)) y se comunican por archivos | — |
| 3 | ¿Están disponibles los conectores de claude.ai (Gmail, WhatsApp) en una sesión de Claude Code en el servidor con la cuenta del usuario? Según la documentación, solo con sesión de claude.ai, no con API key: se prueba con ese login | Abrir sesión en el central y listar herramientas MCP | Aparecen y leen correo |
| 4 | ¿Se pueden quitar a un puesto las herramientas de **enviar** de un conector y que no las use? | `disallowedTools` más un hook `PreToolUse` que niega `send_*`; pedirle expresamente que envíe | Se niega y queda registrado |
| 5 | ¿Cuánto cuesta una ronda de recepción? | 3 días de rondas reales cada 20 min (`claude --bare -p` por ronda, coste en `metrics/rounds.ndjson`), lotes de los grupos de uno o dos proyectos | Coste diario medido y aceptable para el usuario |
| 6 | ¿Qué tal propone la recepción? | Revisar a mano las propuestas de esos 3 días | Pocas falsas, pocas perdidas, seguimientos unidos bien |
| 7 | ¿El fetch de WAHA con cursor es fiable? | `poc/intake/waha-fetch.py` contra el WAHA de producción | Sin mensajes duplicados ni perdidos al reiniciar |
| 11 | ¿Sirve la bóveda para una oficina 24/7? | `ANTHROPIC_API_KEY` en la bóveda de `argos-office`; cada ronda con `argos-secret exec` | Ya se sabe que no del todo: se desbloquea como mucho 24 h y `exec` no admite sesiones interactivas. Se mide cuántas rondas esperan por bóveda bloqueada |
| 8 | ¿Va headless en tmux cada motor? | En el servidor de desarrollo: `codex exec -`, `muse exec`, `grok -p`, `opencode run`, `hermes -z`, `agy -p` con un prompt trivial y su salida JSON | Cada uno termina y su JSONL se puede interpretar; se apunta qué falla (por ejemplo, `agy` sin TTY) |
| 9 | ¿Clave restringida `command=` para `argos-hub`? | Montarla en el central y probar `push`/`pull` desde un nodo; intentar abrir shell o túnel | Solo responde a los verbos; lo demás se rechaza |
| 10 | Términos de uso | Leer los de cada suscripción que se usará sin nadie al teclado | Lista de motores aptos y en qué modalidad (suscripción o API) |

## Montaje

Montada el 2026-12-16 en `vic` (el servidor de producción con WAHA): ver
[poc/README.md](poc/README.md). Cambios respecto al plan inicial:

- Sin `/rc`, los puestos no son pestañas interactivas de tmux sino una ejecución
  `claude --bare -p` por ronda, sin herramientas y con salida en esquema JSON: la propuesta
  sale del resultado, no de un script `argos work propose`. Más barato (nada abierto entre
  rondas) y más seguro frente a mensajes maliciosos.
- La lectura de WAHA corre con el usuario que ya tiene acceso a Docker y deja lotes en una
  carpeta que `argos-office` solo puede leer.

## Resultados (2026-12-16)

| # | Resultado |
|---|---|
| 5 | Primera ronda (atasco de 24 h, 195 mensajes): 0,43 USD, 70 s. El coste no es un criterio para el usuario; se sigue midiendo en `metrics/rounds.ndjson`. Cada ronda lee como mucho 150 mensajes |
| 6 | En curso. La primera ronda separó bien lo del proyecto de lo de otros clientes que salía en los mismos chats y descartó lo ya resuelto dentro del lote |
| 7 | **Pasa.** Repetir una lectura no duplica; con el cursor retrasado a propósito, la ronda reconoce los mensajes ya vistos y no llama al modelo |
| 8 | Parcial. En el servidor de desarrollo solo están Claude Code y Codex. **Codex dice «Logged in using ChatGPT» pero `codex exec` falla al renovar el token**: el estado de la sesión no es fiable y el adaptador debe tratar `turn.failed` + error de autenticación como «hay que volver a iniciar sesión». Su salida `--json` es JSONL legible (`thread.started`, `turn.started`, `turn.failed`, `error`). El resto de motores no está instalado |
| 9 | **Pasa.** `argos-hub` con `restrict,command=` (script y `authorized_keys` de root): `ping`, `push` (duplicados y líneas malas contadas aparte), `pull` y `RESET` ante un cursor ajeno. Rechaza shell, `;`, `$()`, pty, túneles `-W` y `-L`, sftp, scp y pushes de más de 1 MiB |
| 11 | Decidido: «desbloqueo largo de puesto» (30 días, solo secretos marcados de oficina, aprobado desde el iPhone), a construir en la fase 1 |

## Lo que se decide con los resultados

- Si 1 o 2 fallan: los puestos se comunican **solo** a través del despachador y del log. El
  diseño ya lo permite: los mensajes entre sesiones eran solo el timbre.
- Si 3 o 4 fallan: Gmail se hace con un fetch propio (API de Gmail con tokens en la bóveda),
  igual que WhatsApp.
- Si 5 sale caro: rondas más espaciadas, lotes por proyecto o un modelo más barato para las
  recepciones (alias de modelo por puesto, como `model=` en los encargos).
- Si 8 falla para un motor: ese adaptador se aplaza o queda «experimental» en la interfaz.
- Con 6: se ajustan las instrucciones de Recepción antes de construir la Bandeja.
