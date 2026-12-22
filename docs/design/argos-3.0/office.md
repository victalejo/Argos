# La oficina

La oficina es un grupo de **sesiones de agente con un papel fijo**, que corren en el servidor
central con el usuario de Argos en ese servidor (desde el 21-12-2026; antes, con un usuario
propio, `argos-office`). Cada sesión es un **puesto**. Argos la crea,
la mantiene viva, la muestra en pestañas y deja hablar con cualquier puesto por `/rc`.

## Puestos

| Puesto | Qué hace | Puede | No puede |
|---|---|---|---|
| **Recepción · WhatsApp** | Cada 20 min revisa los mensajes nuevos de los chats configurados y propone tareas, comentarios o seguimientos | Leer el lote de mensajes que le prepara el script de entrada; `argos work propose` | Red, shell libre, enviar, leer archivos fuera de su carpeta, ver secretos |
| **Recepción · Gmail** | Igual con los correos de todas las cuentas | Leer correos (herramientas de solo lectura); `argos work propose` | Enviar, crear borradores, shell libre |
| **Recepción · Reuniones** | Lee las notas de Gemini de las reuniones de Meet que terminaron ([meetings.md](meetings.md)) | Listar eventos y leer las notas (solo lectura) | Entrar a reuniones, cambiar eventos o archivos, shell libre |
| **Coordinación** | Quita duplicados, asigna proyecto y motor, ordena prioridades, decide qué se lanza (dentro de las políticas) y prepara el resumen diario | Leer y actualizar el log de tareas (`argos work`); pedir ejecuciones | Leer mensajes en bruto, enviar, ejecutar código de proyectos |
| **Comunicación** | Redacta respuestas humanas al terminar una tarea y las envía según la política del contacto | Leer la tarea, su origen (cita) y su resumen; `argos reply draft/send` | Shell libre, lanzar agentes, enviar a destinatarios que no sean el origen de la tarea |

Los **trabajadores** no son puestos: son los agentes de los encargos que corren en el
servidor de cada proyecto, con el motor elegido ([engines.md](engines.md)).

Por qué cuatro puestos y no uno (propuesta):
- **Seguridad**: quien lee texto de terceros no puede actuar, y quien actúa nunca ve ese texto
  en bruto ([security.md](security.md)).
- **Contexto**: cada puesto tiene instrucciones cortas y un contexto limpio. Un solo agente
  con todo acaba mezclando chats, proyectos y tonos.
- **Coste**: las recepciones duermen entre rondas. Solo Coordinación puede quedarse activa, y
  también puede trabajar por rondas.

## Dónde y cómo corren

- **Servidor**: el central, con el usuario de Argos (el mismo que ve los proyectos y la
  bóveda; decisión de Victor del 21-12-2026: un solo usuario y una sola bóveda, sin cuentas
  aparte). WAHA ya corre allí.
- **Forma**: Claude Code **interactivo** dentro de tmux (sesión `argos-office`, una ventana
  por puesto). Se elige interactivo y no `claude -p` porque:
  - `/rc` y la mensajería entre sesiones locales solo funcionan, en principio, con sesiones
    interactivas. Hay que verificarlo en la [poc.md](poc.md); en Muse Code, por ejemplo, las
    sesiones headless no aparecen en la mensajería.
  - Argos ya sabe pegar prompts en un Claude interactivo de forma segura (*bracketed paste*,
    frenos de «panel libre»): es el modo `target=terminal` de los encargos de la 2.x.
  - El usuario puede abrir la pestaña y hablar con el puesto como con cualquier terminal.
- **Configuración por puesto**: una carpeta de trabajo propia
  (`~/.config/argos/office/<puesto>/`) con su `CLAUDE.md` (las instrucciones del puesto), su
  `.claude/settings.json` (permisos: `allowedTools`, `disallowedTools`, `permissions.deny` y
  hooks) y una configuración de MCP restringida (`--strict-mcp-config` con solo lo que
  necesita).
- **Cuenta por puesto** (comprobado en la documentación de Claude Code el 2026-12-16):
  Remote Control y los conectores de claude.ai **solo funcionan con la sesión de claude.ai**
  (*«API keys are not supported»*; los conectores *«are fetched only when your active
  authentication method is a claude.ai subscription login»*). Ni `ANTHROPIC_API_KEY` ni
  `claude setup-token` sirven para eso. Por tanto, cada puesto tiene su propio
  `CLAUDE_CONFIG_DIR`:
  - **Recepción · WhatsApp**: API key (no necesita `/rc` ni conectores).
  - **Recepción · Gmail**: sesión de claude.ai (necesita los conectores).
  - **Coordinación**: sesión de claude.ai (para hablar con ella por `/rc`).
  - **Comunicación**: sesión de claude.ai si responde por Gmail; si solo usa WhatsApp, API key.
- **Mensajes entre puestos**: la mensajería entre sesiones locales (`ListAgents` /
  `SendMessage`) funciona con cualquier forma de autenticación, desde Claude Code v2.1.224.
  En sesiones sin nadie conectado hay que poner `crossSessionInbound: "accept"`; si no, el
  mensaje queda retenido.
- **Conectores que un puesto no debe tener**: `--strict-mcp-config` no está documentado como
  excluyente de los conectores de claude.ai. Se usan `disableClaudeAiConnectors: true`, o
  reglas `deny` sobre `mcp__claude_ai_<servidor>__<herramienta>` y el hook `PreToolUse`.
- **Motor de los puestos**: Claude Code por defecto. La capa de motores permite usar otro
  para un puesto si soporta interactivo, hooks y permisos equivalentes. Por la
  [investigación](engines.md), Codex y Muse Code son los candidatos más cercanos.

## Rondas

Las recepciones no se quedan pensando: **trabajan por rondas**.

1. El temporizador de la 2.x (`dispatch.sh tick`, cada minuto) decide cuándo toca la ronda de
   cada recepción. Por defecto, cada 20 minutos; configurable por fuente.
2. Antes de despertar al puesto, un **script determinista** prepara el lote:
   - **WhatsApp**: `argos-intake whatsapp fetch` llama a la API de WAHA en `localhost`, con la
     clave de WAHA desde la bóveda. Pide solo los mensajes nuevos de los chats configurados
     desde el último cursor y escribe `office/inbox/whatsapp/<ronda>.json` con chat,
     remitente, hora, texto y un id de mensaje. Los adjuntos van como referencia, sin
     descargarse en la fase 2.
   - **Gmail**: con los conectores de claude.ai (decisión del usuario), la propia recepción
     lee con herramientas de solo lectura. El cursor (último correo visto por cuenta) lo
     guarda el despachador en `office/inbox/gmail/cursor`, y la ronda se lo pasa en el prompt.
     Si la [poc.md](poc.md) demuestra que no se pueden quitar las herramientas de envío,
     hay alternativa: `argos-intake gmail fetch` con la API de Gmail, como WhatsApp.
3. Si no hay nada nuevo, **no se despierta a nadie** y la ronda cuesta cero tokens.
4. Si hay lote, el despachador limpia el contexto (`/clear`, como los encargos con
   `context=clear`) y pega el prompt de la ronda: «procesa `inbox/whatsapp/<ronda>.json`;
   estas son las tareas abiertas de los proyectos afectados: …».
5. La recepción responde con llamadas a `argos work propose` (una por tarea, comentario o
   seguimiento) y termina. El hook `Stop` marca la ronda como hecha y avanza el cursor.
   Si falla, el cursor no avanza y el lote se reintenta en la siguiente ronda.

Que el lote lo prepare un script y no el agente tiene tres ventajas: la recepción **no
necesita red ni secretos**, el cursor **no depende de la memoria del agente**, y una ronda
vacía no gasta.

**Los mensajes del dueño son contexto.** En WhatsApp y en Gmail, lo que escribe el dueño
(`from_me`) sirve para entender lo que piden los demás y para dar por resueltas propuestas, pero
nunca origina una propuesta: casi siempre informa, y Comunicación escribe desde su mismo número,
así que la oficina se alimentaría de sí misma. La instrucción de la recepción lo dice y la ronda
lo impone: descarta toda propuesta que no cite al menos un mensaje de otra persona, y su cita y
quien la pide salen de ese mensaje. Las reuniones son aparte: los próximos pasos que las notas
le apuntan al dueño sí son tareas ([meetings.md](meetings.md)).

### Agrupar mensajes

Un mensaje suelto («y lo otro también») no se entiende solo. El lote incluye, por chat, los
**N mensajes anteriores** ya procesados como contexto (marcados como tales) y las **tareas
abiertas** del proyecto, para que la recepción pueda proponer «comentario en la tarea X» en
vez de duplicarla.

### Un chat, varios proyectos

Una persona o un grupo puede hablar de varios proyectos, así que un chat (o un remitente de
Gmail) puede escuchar para más de uno. En `sources.json` cada chat guarda su lista en
`projects` (aditiva, solo con dos o más) y el primero sigue en `project`, que es lo único que
leen las versiones anteriores. Si `projects` no contiene `project`, una versión anterior movió
el chat y manda `project`.

WAHA se lee **una vez por chat** y cada mensaje lleva sus proyectos posibles; un correo que
encaja en dos proyectos forma un solo mensaje con los dos. La recepción elige el proyecto de
cada propuesta entre los de sus mensajes (dos tareas de dos proyectos son dos propuestas). Si
duda, o elige uno que no está entre ellos, la propuesta va al más probable marcada **«por
confirmar»** (`project_unsure`): la Bandeja no la deja aceptar de un toque y el editor trae ese
proyecto para confirmarlo o cambiarlo. Con un solo proyecto posible no hay nada que confirmar.

## Coordinación

Coordinación trabaja por eventos, no por reloj. La despiertan:
- propuestas nuevas de cualquier recepción o agente;
- tareas que terminan (para encadenar la siguiente o pedir la respuesta);
- la hora del resumen diario (configurable, por ejemplo a las 8:00).

Qué decide:
- **Duplicados y seguimientos**: une propuestas que son la misma tarea y convierte
  «¿cómo va X?» en un comentario de la tarea X.
- **Proyecto y motor**: para las fuentes que no fijan proyecto (Gmail), asigna uno o lo deja
  en «Sin proyecto» para la Bandeja.
- **Qué se lanza**: Coordinación **no puede saltarse las políticas**. Solo marca «lista para
  lanzar»; el nodo de destino ejecuta si la tarea o la política tienen una firma válida
  ([security.md](security.md)). Así, una Coordinación engañada no puede ejecutar nada que el
  usuario no haya autorizado.
- **Resumen diario**: qué entró, qué se hizo, qué espera respuesta y qué está vencido. Va a
  la vista Hoy y, si está configurado, al canal de avisos ([server-first.md](server-first.md)).

## Comunicación entre sesiones

- **Dentro de la oficina** (misma máquina): mensajes entre sesiones locales de Claude Code,
  por ejemplo Recepción → Coordinación con «hay 3 propuestas nuevas». Es solo un **timbre**.
  La información viaja siempre por el log de tareas, para que perder un mensaje no pierda
  trabajo. Si la mensajería local no funciona como esperamos, el timbre es el propio
  despachador, que pega «revisa propuestas» en el panel de Coordinación.
- **Con los trabajadores** (otras máquinas): solo por el log de tareas sincronizado. Un
  trabajador no habla con la oficina; escribe eventos (`run.started`, `run.finished` con el
  resumen) que llegan al central.
- **Con el usuario**: `/rc` en cualquier puesto (por ejemplo, «Coordinación, ¿qué hay
  pendiente en la App de pedidos?») y las pestañas de Argos.

## Supervisión

Argos (las apps y un vigilante en el servidor) es el supervisor de la oficina:
- **Vigilante en el servidor**: el `tick` comprueba que cada puesto está vivo (panel de tmux,
  proceso, `@argos_claude`). Si un puesto se cae, lo relanza con su configuración y anota el
  reinicio en la actividad. Tres caídas seguidas lo dejan en pausa y avisan.
- **Contexto limpio**: cada ronda empieza con `/clear`. Coordinación, si trabaja de forma
  continua, se reinicia a una hora fija o al pasar un tamaño de contexto.
- **Pausar todo**: un interruptor detiene rondas y lanzamientos. Lo que está en marcha
  termina; no se corta.
- **Actividad**: cada decisión de un puesto (propuso, unió, lanzó, redactó, envió) queda como
  evento con autor. Es el registro de auditoría y lo que muestra la pantalla Oficina.
- **Coste**: uso por puesto y por motor en la pantalla Oficina, con los presupuestos de la
  2.x aplicados también a los puestos.

## Instalación

«Crear oficina» desde la app, sobre un servidor elegido como central:
1. Todo corre con el usuario de Argos en el central, sin sudo ni cuentas aparte: la oficina,
   su bóveda y el central de tareas (`argos-hub`, al que los nodos entran con una clave que
   solo ejecuta ese script).
2. Instala scripts, carpetas de puestos, temporizador y hooks.
3. Inicia sesión del motor de cada puesto (`claude` con la cuenta del usuario).
4. Configura las fuentes: URL y clave de WAHA en la bóveda; cuentas de Gmail.
5. Prueba cada puesto con una ronda en seco.

Desinstalar quita todo lo anterior y deja el log de tareas exportado.
