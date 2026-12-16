# Prueba de concepto (fase 0)

Antes de escribir código en Argos hay que confirmar lo que el diseño **supone y no está
probado**. Todo se hace a mano en el servidor central y en uno de desarrollo, sin tocar la
app. Duración orientativa: un día de montaje y unos días de observación.

## Qué validar

| # | Pregunta | Cómo | Éxito |
|---|---|---|---|
| 1 | ¿Aguanta `/rc` en una sesión interactiva de Claude Code dentro de tmux, en el servidor, durante días? | Lanzar un puesto en tmux con `/rc` activo y usarlo desde claude.ai varias veces al día | Sigue conectado o se reconecta solo tras 72 h |
| 2 | ¿Funciona la mensajería entre sesiones locales con sesiones en tmux sin cliente conectado? | Dos sesiones interactivas en el central; una avisa a la otra | El mensaje llega y la receptora actúa |
| 3 | ¿Están disponibles los conectores de claude.ai (Gmail, WhatsApp) en una sesión de Claude Code en el servidor con la cuenta del usuario? Según la documentación, solo con sesión de claude.ai, no con API key: se prueba con ese login | Abrir sesión en el central y listar herramientas MCP | Aparecen y leen correo |
| 4 | ¿Se pueden quitar a un puesto las herramientas de **enviar** de un conector y que no las use? | `disallowedTools` más un hook `PreToolUse` que niega `send_*`; pedirle expresamente que envíe | Se niega y queda registrado |
| 5 | ¿Cuánto cuesta una ronda de recepción? | 3 días de rondas reales cada 20 min con `/clear`, lotes de los grupos de un proyecto | Coste diario medido y aceptable para el usuario |
| 6 | ¿Qué tal propone la recepción? | Revisar a mano las propuestas de esos 3 días | Pocas falsas, pocas perdidas, seguimientos unidos bien |
| 7 | ¿El fetch de WAHA con cursor es fiable? | Script `argos-intake whatsapp fetch` contra el WAHA de producción | Sin mensajes duplicados ni perdidos al reiniciar |
| 8 | ¿Va headless en tmux cada motor? | En el servidor de desarrollo: `codex exec -`, `muse exec`, `grok -p`, `opencode run`, `hermes -z`, `agy -p` con un prompt trivial y su salida JSON | Cada uno termina y su JSONL se puede interpretar; se apunta qué falla (por ejemplo, `agy` sin TTY) |
| 9 | ¿Clave restringida `command=` para `argos-hub`? | Montarla en el central y probar `push`/`pull` desde un nodo; intentar abrir shell o túnel | Solo responde a los verbos; lo demás se rechaza |
| 10 | Términos de uso | Leer los de cada suscripción que se usará sin nadie al teclado | Lista de motores aptos y en qué modalidad (suscripción o API) |

## Montaje mínimo

1. En el central, usuario `argos-office` y sesión tmux `argos-office` con dos ventanas:
   `recepcion-wa` y `coordinacion`, cada una con su carpeta, `CLAUDE.md` y `settings.json`.
2. Un `cron` cada 20 min que:
   - ejecuta el fetch de WAHA hacia `inbox/whatsapp/<ronda>.json`;
   - si hay mensajes, pega en `recepcion-wa` `/clear` y luego el prompt de la ronda (con
     `tmux load-buffer` y `paste-buffer -p`, como el despachador).
3. `argos work propose` como script provisional que escribe un JSON por propuesta en
   `work/proposals/`.
4. Coordinación revisa `work/proposals/` cuando se le avisa y escribe un resumen diario en un
   archivo.

## Lo que se decide con los resultados

- Si 1 o 2 fallan: los puestos se comunican **solo** a través del despachador y del log. El
  diseño ya lo permite: los mensajes entre sesiones eran solo el timbre.
- Si 3 o 4 fallan: Gmail se hace con un fetch propio (API de Gmail con tokens en la bóveda),
  igual que WhatsApp.
- Si 5 sale caro: rondas más espaciadas, lotes por proyecto o un modelo más barato para las
  recepciones (alias de modelo por puesto, como `model=` en los encargos).
- Si 8 falla para un motor: ese adaptador se aplaza o queda «experimental» en la interfaz.
- Con 6: se ajustan las instrucciones de Recepción antes de construir la Bandeja.
