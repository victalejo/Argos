# Prueba de concepto de la oficina (en `vic`)

Montaje real de la [prueba de concepto](../poc.md) en el servidor de producción donde corre
WAHA. Nada de esto envía mensajes: la oficina solo **propone** tareas.

| Pieza | Usuario | Qué hace |
|---|---|---|
| `intake/waha-fetch.py` | `victalejo` (grupo `docker`) | Cada 20 min lee de WAHA los mensajes nuevos de los chats de `~/argos-office-poc/chats.json` y deja un lote en `/srv/argos-office-poc/inbox/wa-<UTC>.json`. La clave de WAHA se lee del contenedor en cada ronda; no se guarda ni se imprime. Cursor por chat: un fallo puede repetir un lote, nunca perderlo. |
| `office/bin/office-round` | `argos-office` | 5 min después, si hay lotes nuevos, ejecuta `claude --bare -p` **sin herramientas**, sin MCP ni hooks, con salida en el esquema `office/schemas/recepcion.json` y tope de gasto por ronda. Cada propuesta queda en `~/office/work/proposals/p-*.json`; las métricas (coste, tokens, segundos) en `~/office/metrics/rounds.ndjson`. |
| `office/bin/office-daily` | `argos-office` | A las 19:00 (America/Bogota), Coordinación escribe `~/office/work/summaries/<día>.md`. |

Los datos del usuario no están en el repositorio (es público): la lista de chats
(`~/argos-office-poc/chats.json`) y la descripción de cada proyecto (`~/office/projects.json`,
ver `office/projects.example.json`) solo existen en el servidor. La descripción importa: los
chats no hablan solo de su proyecto y la recepción descarta lo que no es de él.

`argos-office` no tiene sudo ni acceso a Docker; solo lee la bandeja (`/srv/argos-office-poc`,
grupo `argos-office`, `2750`).

## Clave de la API

`ANTHROPIC_API_KEY` vive en la bóveda de Argos de `argos-office` (global y sin aprobación por
uso) y cada ejecución la recibe con `argos-secret exec`. Dos consecuencias medidas en la prueba:

- **La bóveda se desbloquea como mucho 24 h** (opciones de la app: 1, 8 o 24 h). Bloqueada, la
  ronda espera y los lotes se acumulan sin perderse; Coordinación lo dice en el resumen. Para
  una oficina 24/7 hará falta otra forma de desbloqueo (por ejemplo, una concesión larga solo
  para los puestos), que es decisión de diseño pendiente.
- **`argos-secret exec` tacha la salida pasándola por una tubería**, así que una sesión
  interactiva de Claude Code no puede ir debajo: los puestos son ejecuciones `-p` por ronda,
  no pestañas de tmux. Sin `/rc` (decisión del usuario) no se pierde nada.

## Seguridad

Los mensajes de WhatsApp son datos de terceros. Por eso la recepción no tiene ninguna
herramienta: lo peor que puede hacer un mensaje malicioso es colar una propuesta falsa, que el
usuario ve antes de que nada se ejecute. Cada propuesta lleva `checks` (proyecto y mensajes
citados existen en el lote) para medir la calidad.
