# Motores: varios CLI de agentes

Cada proyecto elige **qué motores puede usar** y para qué (por ejemplo, «Claude principal,
Codex para migraciones y tests»). Coordinación, o el usuario al lanzar, elige el motor de cada
tarea dentro de esa lista.

## La capa de adaptadores

Hoy todo está atado a Claude Code: `PersistentAgentScript`, `ClaudeAgentCommand`, el
`stream-json`, los hooks de Claude y `CLAUDE.md`. La 3.0 pone delante una interfaz común.
Cada motor la implementa con un **adaptador**, en Swift (lógica pura: construye comandos e
interpreta eventos) y en `sh` (en el servidor):

| Operación | Qué resuelve |
|---|---|
| `detect` | ¿Está instalado? ¿Qué versión? ¿Tiene sesión iniciada? Lo usa el Doctor |
| `launch` | Comando headless con el prompt **por stdin o archivo, nunca en argumentos**, en el worktree del encargo y con el modo de permisos traducido |
| `resume` | Continuar una sesión para el «Pedir a X que lo arregle» y las respuestas a permisos |
| `events` | Traducir su JSONL a `AgentStreamEvent` (texto, herramienta, permiso pedido, final con resultado y uso) |
| `hooks` | Instalar los hooks de Stop y permiso del motor, o detectar esos estados sin hooks |
| `permissions` | Traducir los modos de Argos (pregunta, aceptar ediciones, sin preguntar, plan) a los flags del motor, sin subir nunca el nivel |
| `instructions` | Qué archivo de instrucciones lee (CLAUDE.md, AGENTS.md…) y cómo se le pasa la memoria |
| `usage` | Tokens y coste del encargo, para presupuestos y la pantalla Oficina |

Claude Code es el primer adaptador: es lo que ya existe, reorganizado. Los demás se añaden en
la fase 5 sin tocar la oficina ni las tareas.

### Archivo de instrucciones

Casi todos leen **AGENTS.md** (Codex, Grok, opencode, Muse Code y Hermes; Muse, Hermes y
opencode también CLAUDE.md). Argos **no escribe en el repo** del proyecto para esto. Las
instrucciones de Argos (memoria del proyecto, memoria global, sección `## Resumen`) van en el
prompt del encargo o en el archivo global del motor, dentro de un bloque marcado.

### Hooks y estado

Codex, Muse Code y Grok tienen hooks parecidos a los de Claude (Stop, y PermissionRequest o
PermissionDenied). Hermes tiene los suyos con otros nombres. Con hooks, el despachador recibe
«terminó» y «espera permiso» como hoy. Sin hooks, el estado se deduce del JSONL: evento final
o proceso terminado. Los permisos en un motor sin hooks solo funcionan en modo «sin
preguntar» o «solo lectura»; la app lo indica.

## Decisiones del 2026-12-21 y orden

Victor: el reparto es **automático por carga y cuota**, con la posibilidad de limitar en la
configuración (por proyecto) con qué motores se trabaja. Los CLI se instalan en el servidor
que haga falta. OpenCode irá con **MiniMax y DeepSeek** (claves en la bóveda). Muse: Victor
inicia la sesión con OAuth.

Orden: 1) Codex en los encargos (hecho, ver abajo), 2) Motores muestra todos los CLI de cada
servidor, 3) el reparto (papeles por proyecto, automático por carga y cuota, y si un motor
se frena, a otro), 4) OpenCode y Muse, 5) revisión cruzada.

### Codex (paso 1)

- `CodexAgentScript`: el agente persistente de Codex reutiliza carpeta, FIFO, log, vigilante
  y cerrojos del de Claude. Un script de Argos (instalado con su huella en
  `~/.config/argos/engines/`) lanza un turno por mensaje (`codex exec --json`, luego `codex
  exec resume <hilo>`), deja en el log el `user` recibido, los eventos de Codex y un
  `result` como el de Claude, y avisa al despachador como el hook `Stop`/`StopFailure`.
- El texto llega en base64 (`argos_b64`) para que el script no interprete JSON. Una app sin
  motores que le escriba recibe un aviso en vez de lanzar Codex.
- `CodexEvents` traduce `item.*` a los eventos de Claude (comandos → Bash, cambios →
  Edit/Write, mensaje, razonamiento, lista de tareas).
- Permisos: «sin preguntar» → `--dangerously-bypass-approvals-and-sandbox`; «aceptar
  ediciones» → `workspace-write`; «preguntar» y «planificar» → `read-only`. `exec resume` no
  tiene `--sandbox`: se pasa `-c sandbox_mode=…`.
- Despachador: el freno de uso de Claude no frena a Codex; un encargo de Codex a la vez por
  servidor (motivo `engine`), porque dos procesos con la misma sesión de ChatGPT pueden
  estropearla al renovar el token. Una pausa por límite de Codex espera a que se reintente.
- Probado de verdad en dev-pro (codex-cli 0.178, sesión de ChatGPT) el 2026-12-21: dos
  turnos en el mismo hilo, `result` y aviso al despachador en cada uno; con «Todos los
  permisos» ejecuta comandos y crea archivos. `tool_call` (`tool: exec`) envuelve cada
  comando y se ignora (dentro llega el `command_execution`).
- **El sandbox de Codex necesita espacios de usuario sin privilegios.** En Ubuntu 24.04 con
  `kernel.apparmor_restrict_unprivileged_userns=1` y sin `bwrap` (dev-pro), en `read-only`
  y `workspace-write` cada comando falla sin salida: solo «Todos los permisos» trabaja.
  Arreglo de servidor (sin hacer): `bubblewrap` con su perfil de AppArmor.
- Pendiente: memoria del proyecto e instrucciones (AGENTS.md), modelo y esfuerzo propios,
  uso en el presupuesto, hooks de la bóveda (no existen en Codex: protegen el alcance, la
  aprobación y la auditoría).

### Motores muestra todos los CLI (paso 2)

`EngineInventory` (un solo comando por servidor, solo lectura) junto a la sonda de Claude:
- Busca `codex`, `opencode` y `muse` con una llamada por shell de login para los tres y, si
  no, en los sitios habituales (los de Codex son los mismos con los que se lanza el agente).
- **Codex**: `--version`; `login status` (ChatGPT, clave de API o sin sesión) solo si existe
  `${CODEX_HOME:-~/.codex}`, porque Codex escribe sus binarios auxiliares ahí al arrancar; en
  Linux, `codex sandbox true` dice si su aislamiento funciona. «Probar»: `codex exec` en solo
  lectura, en una carpeta temporal y con la sesión de ChatGPT, como los agentes.
- **OpenCode 2.x** guarda las credenciales en SQLite y corre como servicio
  (`opencode serve --service`). `auth list --format json` da los proveedores (`id`,
  `name`, `connections`); salen solo los `id` del primer nivel. Si el servicio no corre se
  usa `--standalone`, que no lo deja arrancado. Nunca `auth export` (imprime los secretos).
- **Muse Code** no tiene un comando de estado de sesión: se da por iniciada si existe
  `${XDG_CONFIG_HOME:-~/.config}/muse/auth.json` (nunca se lee) y se descarta otro programa
  llamado `muse`. Su cuota sale del último `run.usage` que anotó un agente (paso 4).
- Comprobado en dev-pro el 2026-12-21: 3 s, sin procesos nuevos ni archivos en el `HOME`.

### Reparto automático (paso 3a)

Decisiones de Victor (2026-12-21): se reparte para **equilibrar las cuotas**; **un freno por
motor**, configurable, al 90 % por defecto (también Claude, que estaba en el 85 %); las
tareas de la oficina entran en el reparto (3b) y un encargo puede **cambiar de motor** si el
suyo se queda sin cuota (3c).
- **Cuota**: Claude, la de su statusline (`claude-limits.json`); Codex, los `rate_limits` que
  anota en cada sesión (`~/.codex/sessions/AAAA/MM/DD/rollout-*.jsonl`, eventos
  `token_count`: `primary`/`secondary` con `used_percent` y `resets_at`). Se toma la ventana
  más llena que aún no se reinició. `EngineQuotaScript.codexUsed` lo comparten el
  despachador y Motores (dev-pro: 17 % el 2026-12-21).
- **Frenos**: `~/.config/argos/<motor>-brake` (`claude-brake` es el de siempre). Motores
  enseña un selector por motor y la cuota de Codex junto a su sesión.
- **Elección**: en el servidor, al lanzar (`pick_engine`, ver `docs/encargos.md`): el motor
  libre con menos cuota gastada, luego el de menos encargos en curso, luego Claude.
- **Por proyecto**: clave aditiva `engines` en `projects.json` (`ProjectEngines`), editada en
  Encargos («Motores del proyecto»). Con más de uno, el encargo ofrece «Automático» (el valor
  por defecto); a mano se puede elegir uno.
- **Compatibilidad**: `launch.sh` sigue siendo el de Claude (si el proyecto lo permite), así
  que un despachador anterior lanza Claude sin más.

### Tareas de la oficina (paso 3b)

«Lanzar con agente» (Oficina) tiene el mismo selector de motor, con las opciones que permite el
proyecto y «Automático» por defecto.
- **Ahora**: el encargo sale del dispositivo como los de Encargos (`WorkTaskLaunch.request`
  con `allowed`), con los scripts de cada motor que tenga el servidor.
- **A una hora, cada repetición y chats de confianza**: la plantilla que la app deja en el
  nodo (`WorkLaunchTemplate`) lleva el primer motor en las plantillas base y cada uno de los
  demás en `<motor>.launch.tpl`, `<motor>.meta.tpl` y `<motor>.send.tpl`. Solo entran los
  motores que el nodo tiene instalados al preparar la plantilla. La variante cubre todas las
  plantillas, así que lo firmado nombra también los motores. Con solo Claude la plantilla es
  la de siempre y las políticas ya firmadas siguen valiendo.
- **Nodo** (`argos-work 8`): deja en la cola `codex.launch.sh` y `codex.send.sh` junto a
  los de base, y el despachador elige al lanzar. Sabe de qué motor es cada plantilla por el
  `engine` de su meta (a Codex le pasa el texto también en `argos_b64`). Si falta una de las
  tres plantillas de un motor, rechaza la orden con `no-template`; si cambió, con
  `template-changed`.
- **Qué motor fue**: `run.requested` dice el previsto (en automático, el primero) y
  `run.started`, que escribe el nodo, el motor con el que arrancó (`engine` del meta del
  encargo). En la app manda el de `run.started` aunque la petición se ordene después.
- **Compatibilidad**: un `argos-work 7` ignora las plantillas de otros motores y lanza el de
  base. Una app anterior no lee el `engine` de `run.started`. Al preparar el nodo, la app
  instala la versión 8 y el despachador nuevo.

### OpenCode y Muse Code (paso 4)

Los dos hacen encargos como Codex: cada uno en su worktree y su rama, con un agente persistente
(misma FIFO, log y carpeta que `PersistentAgentScript`) cuyo script (`EngineAgentRunner`, con
la huella en el nombre, en `~/.config/argos/engines/`) lee cada mensaje (`argos_b64`), llama al
CLI una vez por turno en la misma sesión y escribe un `result` como el de Claude. Comprobado en
dev-pro el 2026-12-21 (OpenCode 2.6.6, Muse Code 1.5.1).
- **OpenCode**: `opencode run --format json -m <modelo> [--session ses_…]` con el mensaje por
  stdin; la sesión sale del `sessionID` de sus eventos. Modelo por defecto:
  `minimax-coding-plan/MiniMax-M4`. En `run` sin teclado **no respeta** la configuración de
  permisos (`OPENCODE_CONFIG_CONTENT` con `deny` escribió igual, con y sin `--auto`): solo
  `--agent plan` es de verdad de solo lectura. Así que con «Todos los permisos» va con
  `--auto` y con cualquier otro modo, con `--agent plan` (nunca más de lo pedido). Sus
  eventos van al log con el tipo `opencode.<tipo>` para no chocar con los de Claude.
- **Muse Code**: `muse exec --json --session-id <id del agente> --prompt-file <archivo>`;
  reusar el id sigue la conversación. «Todos los permisos» → `--yolo`; «Aceptar ediciones» →
  `--trust-workspace --approval-mode never` (su aislamiento: en dev-pro `bwrap` falla y los
  comandos no corren); los demás, además `--disable-write`. Al log van solo `tool.result` y
  `run.terminal.*` (con `"type":"muse"`); el `run.usage` de cada turno se guarda aparte en
  `~/.config/argos/engines/muse-usage.json`, que leen el despachador (`muse_used`: la ventana
  más llena que aún no se reinició) y Motores.
- **Reparto**: Muse entra con su cuota y su freno, como Codex, y solo si tiene sesión.
  OpenCode no mide cuota: en una lista con otros motores es **de reserva** (va cuando ninguno
  de los demás puede); elegido solo, va sin más.
- **Motores**: «Probar» para los dos (solo lectura, en una carpeta temporal que se borra);
  Muse enseña su sesión y su cuota, y tiene freno.
- **Nodo** `argos-work 9`: acepta plantillas de `opencode` y `muse` (antes solo `codex`).
- **Compatibilidad**: una app anterior no conoce `engine=opencode|muse` (pinta el encargo como
  de Claude) y escribe al agente sin `argos_b64`: el agente le contesta que lo abra desde una
  versión que lo conozca, sin lanzar el CLI.

## Estado de cada CLI (investigado el 2026-12-16)

Fuente: documentación oficial de cada proyecto, consultada el 2026-12-16. Lo marcado **(sin
verificar)** no se pudo confirmar en una fuente oficial y debe probarse antes de construir el
adaptador ([poc.md](poc.md)).

| Motor | Binario | Headless | Salida | Reanudar | Permisos | Hooks | Instrucciones | Autenticación en servidor |
|---|---|---|---|---|---|---|---|---|
| **Claude Code** | `claude` | `claude -p`, stdin | `--output-format stream-json` | `--resume`, `--continue` | `--permission-mode` | Sí (Stop, Notification…) | CLAUDE.md | Suscripción (token) o `ANTHROPIC_API_KEY` |
| **Codex** (OpenAI) | `codex` | `codex exec`, `codex exec -` lee stdin | `--json` (JSONL), `-o` último mensaje, `--output-schema` | `codex exec resume --last` / `<id>` | `--sandbox read-only\|workspace-write\|danger-full-access` | Sí: PermissionRequest, Stop, SessionStart… | AGENTS.md | `CODEX_API_KEY` o `codex login --device-auth` (ChatGPT) |
| **Antigravity CLI** (Google, sustituye a Gemini CLI) | `agy` | `agy -p` | `--output-format json\|stream-json` | `-c`, `--conversation <id>` | `--mode`, `permissions.allow` | Sí (nombres sin verificar) | (sin verificar) | `agy login --no-browser`; `GEMINI_API_KEY` con proveedor gemini |
| **opencode** | `opencode` | `opencode run` (stdin sin verificar) | `--format json` (NDJSON) | `--continue`, `--session <id>` | config `permission` allow/ask/deny | Plugins (eventos sin verificar) | AGENTS.md (CLAUDE.md de reserva) | Variables por proveedor; `opencode auth login` |
| **Grok Build** (xAI) | `grok` | `grok -p` (stdin sin verificar) | `--output-format json\|streaming-json` | `-r <id>`, `-c` | `--always-approve`, `--allow/--deny` | Sí: Stop, PermissionDenied, Notification… | AGENTS.md | `XAI_API_KEY` o `grok login --device-auth` |
| **Muse Code** (Meta) | `muse` | `muse exec`, `--prompt-file` | `--json` (JSONL), códigos de salida | `muse exec --session-id <uuid>` | `--approval-mode on-request\|untrusted\|never`, sandbox | Sí: PermissionRequest, Stop, StopFailure… | AGENTS.md > CLAUDE.md | `META_API_KEY` o `muse auth set` |
| **Hermes Agent** (Nous Research) | `hermes` | `hermes -z`, `--query-file -` (stdin) | `--format stream-json` | `-r <id\|latest>`, `-c` | `--yolo`; `-w` worktree propio | Sí (gateway y plugins, nombres propios) | .hermes.md > AGENTS.md > CLAUDE.md | Muchas claves de proveedor (OpenRouter, Anthropic, OpenAI, DeepSeek, xAI…) |
| **DeepSeek** | — | **No hay CLI oficial** | — | — | — | — | — | — |

Notas que afectan al diseño:
- **Gemini CLI fue sustituido** por Antigravity CLI (`agy`) el 18-jun-2026, según Google.
  Gemini CLI sigue funcionando solo con claves de pago o licencias de empresa.
  - El modo headless de `agy` **exige haber iniciado sesión antes de forma interactiva**.
  - Hay incidencias abiertas de cuelgues o salida perdida **sin TTY**. Dentro de tmux hay
    TTY, pero hay que probarlo.
  - Es de código cerrado, y en un foro oficial está abierta la duda de si la cuenta personal
    permite orquestarlo. Hay que revisar los términos antes de activarlo.
- **DeepSeek** no tiene CLI propio. Se usa como **modelo** dentro de otro motor: Hermes
  (`DEEPSEEK_API_KEY`), opencode, o Claude Code contra su endpoint compatible con Anthropic.
  La guía oficial de DeepSeek para esto devolvió 404 al consultarla, así que las variables
  exactas están sin verificar. En la interfaz aparece como «DeepSeek (vía Hermes u
  opencode)».
- **Codex**: `--full-auto` ya no existe. Necesita un repo git o `--skip-git-repo-check`. La
  configuración del proyecto solo carga si es de confianza (`--trust`).
- **Muse Code**: sin nadie al teclado hay que usar `never` o `--disable-approval`; no está
  documentado qué hace `on-request` en headless. Su mensajería entre sesiones solo conecta
  sesiones **interactivas**.
- **Grok**: su control remoto no funciona con `grok -p`. En scripts conviene
  `--no-auto-update`.
- **Hermes** es un agente general (no solo de código), con pasarela de mensajería propia. Con
  modelos de Claude solo funciona en plan Max con créditos extra.
- **opencode**: la documentación está partida entre V1 y V2, con esquemas de permisos
  distintos. Ofrece `opencode serve` (API HTTP), útil más adelante.

## Autenticación por motor

Cada motor tiene, por servidor, un **modo de autenticación**: suscripción (sesión iniciada en
el CLI) o API key (en la bóveda). Decisión del usuario: **API key en los puestos de la
oficina** (rondas continuas, lo que no es código) y **suscripción en los trabajadores**
(código, siempre con los CLI oficiales). Las reglas por proveedor y sus fuentes están
en [terms.md](terms.md).

## Elegir motor

- **Por proyecto** (usuario): qué motores están habilitados y, opcionalmente, para qué
  («principal», «migraciones», «tests», «revisión»).
- **Por tarea**: la elige el usuario al aceptar o lanzar, o Coordinación según esos papeles.
- **Revisión cruzada** (propuesta): el revisor antes del push de la 2.x puede usar otro
  motor distinto del que hizo el cambio, por ejemplo Codex revisando lo de Claude. Es útil
  justo porque fallan de formas distintas.
- **Presupuesto y cuotas**: cada motor tiene su propio límite. Si uno llega a su tope,
  Coordinación puede proponer otro motor habilitado; la tarea no se queda parada.

## Instalación y sesión

El Doctor, por servidor, muestra qué motores están instalados, con qué versión y si tienen
sesión iniciada. Desde ahí se puede instalar (comando oficial de cada uno) e iniciar sesión
con flujo de dispositivo (`--device-auth` o `--no-browser`) desde la terminal de Argos. Las
claves de API van en la **bóveda** y se inyectan con `argos-secret exec --env`, nunca en
archivos de configuración.
