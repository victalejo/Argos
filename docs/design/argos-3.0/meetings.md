# Reuniones de Google Meet (fase 7)

Objetivo: que Argos saque tareas de las reuniones de Meet y, más adelante, que participe en
ellas: responder en el chat y hablar. Va por pasos, de menos a más riesgo.

| Paso | Entrega | Necesita |
|---|---|---|
| **7a** | Después de la reunión: leer las notas de Gemini y proponer tareas en la Bandeja | Nada nuevo: los conectores de claude.ai de la oficina |
| 7b | Durante la reunión: un bot que escucha (transcripción en vivo) | Un bot propio de Argos que entra a la reunión |
| 7c | Responder en el chat de la reunión | 7b y una política firmada `trust.meeting` |
| 7d | Hablar por voz | 7b y un proceso en tiempo real por reunión (excepción al «sin backend») |

**Argos y el Tablero no tienen relación**: no se reutiliza su bot, su código, sus API ni su
infraestructura. El bot de 7b, si se hace, es de Argos.

## 7a: las notas de Gemini, después de la reunión

### Lo que confirmó la prueba (2026-12-21)

- `list_events` del conector de Google Calendar devuelve en `attachments` las «Notas de
  Gemini» (un Google Doc, `docs.google.com/document/d/<id>/…?usp=meet_tnfm_calendar`) y la
  grabación, además de `conferenceUrl`, asistentes, organizador y horas con desfase.
- Las notas aparecen también cuando organizó otra persona de la organización (se comparten con
  los asistentes).
- `read_file_content` del conector de Google Drive las lee: resumen, detalles, «Próximos
  pasos» (con responsable) y, en otra pestaña, la transcripción.
- Sin notas de Gemini (Gemini apagado, reunión de otra organización sin compartir) no hay nada
  que leer: 7a solo cubre las reuniones con notas.

La Meet REST API (`conferenceRecords`, transcripciones) también da las notas después de la
reunión, pero necesita OAuth propio; los conectores ya están en la sesión de la oficina. La
Meet Media API (en vivo) cierra el 2027-01-15: 7b no puede apoyarse en ella.

### Cómo funciona

Un puesto nuevo, **Recepción · Reuniones** (`argos-office-meet`, cron a los 3, 23 y 43
minutos, con el usuario de la oficina y su sesión de claude.ai), en dos pasos de Claude Code,
cada uno con lista permitida y `--permission-mode dontAsk`:

1. **Listar** (solo `list_events` de cada calendario): las reuniones que terminaron entre hace
   12 horas (o una hora antes de la última pasada buena; tres días como mucho) y hace 10
   minutos, con enlace de Meet y notas de Gemini.
2. **Leer** (solo `read_file_content` del Drive de la misma cuenta): resumen, detalles y
   próximos pasos de las reuniones que son de un proyecto. Cinco por pasada como mucho.

Unas notas con su transcripción pasan de 50 000 caracteres y Claude Code guarda esa respuesta
en un archivo: el modelo solo vería el principio. Por eso cada paso tiene `Read`, pero solo de
los archivos que guardó **su propia sesión** (`--session-id` nuevo en cada paso y la regla
`Read(~/.claude/projects/*/<sesión>/tool-results/**)`), y Claude corre desde una carpeta vacía:
Claude Code deja leer sin permiso lo que cuelga del directorio de trabajo, y el cron arranca en
el `$HOME` de la oficina (comprobado en el central: desde `$HOME` leía cualquier archivo; desde
la carpeta vacía, lo deniega todo salvo esos resultados). Si solo vio un trozo, la reunión
vuelve como no leída y se reintenta.

**A qué proyecto va** lo decide el script, no el modelo, con las reglas de Fuentes de cada
proyecto: palabras del título (gana la frase más larga), asistentes u organizador, o su
dominio. Lo que no es de ningún proyecto no se lee.

Lo leído se valida y queda en un lote `mt-<UTC>.json` en la bandeja de la oficina, con el
formato de los de WhatsApp y Gmail: un mensaje con el resumen y los detalles y uno por cada
próximo paso (`from_me` si su responsable es una de las cuentas de la oficina). La ronda de la
Recepción lo convierte en propuestas firmadas por `recepcion-meet`, con `source.kind = meet`,
el título de la reunión como `chat` y el código de Meet como `chat_id`.

Reglas de la Recepción para las reuniones: propone los pasos del dueño y de su lado, los de
otra persona solo si el dueño queda esperándolos (como seguimiento), nada genérico tipo
«revisar las notas», y **lo dicho en una reunión nunca da nada por resuelto** (la ronda lo
impide además en el script: para resolver solo valen mensajes del dueño en un chat o un
correo).

Lo que no se pudo leer se reintenta y a la tercera se da por visto; lo leído no se repite
(`state/meet-seen`). `argos-office-meet dry-run` lista y cuenta sin leer notas;
`argos-office-meet accounts` vuelve a averiguar la cuenta de cada calendario y Drive
(`OFFICE_MEET_ACCOUNTS` la fija a mano).

### Límites conocidos

- Título, asistentes y responsable de cada paso salen de lo que copia el modelo; un documento
  malicioso podría hacerle inventar algo. Lo peor es una propuesta falsa o en otro proyecto,
  que el usuario ve en la Bandeja antes de que pase nada.
- Un calendario sin su Drive conectado en claude.ai no se puede leer: el estado lo dice.
- Android no lo porta (goldens `office-meet-*` en `pendingAndroidPort`).

## 7b–7d: decidido (2026-12-21)

- **Bot**: Vexa autoalojado (Apache 2.0), no Playwright propio. Vexa ya trae, sobre Google Meet,
  la entrada con cuenta iniciada (`BOT_AUTHENTICATED`: el perfil del navegador se guarda una
  vez con `make login` y el bot se niega a entrar como invitado si la sesión caducó), la
  transcripción en vivo por WebSocket, el chat (`POST /bots/google_meet/<código>/chat`) y la
  voz (`POST …/speak`, con un proveedor de TTS). 7b solo escucha; 7c y 7d usan el mismo bot.
- **Identidad**: una cuenta de Google propia del bot, creada por el dueño, con el idioma de la
  cuenta en inglés (Vexa lee en inglés las pantallas de Meet).
- **Prioridad**: las reuniones van antes que la fase 5 (motores).
- **Backend**: aceptado. «Sin backend» quería decir sin un servicio central de Argos; el bot
  corre en un servidor propio, como la oficina.

Decidido después (2026-12-21): Vexa **Compose** en dev-pro (Vexa Lite no admite el bot con
cuenta iniciada, y Compose no cabe en vic) y transcripción con **Groq** (`whisper-large-v3-turbo`):
el audio de las reuniones con el bot sale a Groq. Vexa 0.12 **no implementa** el chat
(`POST …/chat` responde «Not implemented»): 7c tendrá que esperar a una versión que lo traiga
o escribir en el chat de otra forma.

## 7b: el bot entra y transcribe

### Cómo funciona

- **Interruptor por proyecto** (`meet.bot` en `sources.json`, aditivo, apagado por defecto):
  en Fuentes, «El bot entra a estas reuniones». Solo cuenta si el proyecto tiene reglas de
  reuniones. `argos-office-fetch 9` lo copia a `mail-sources.json`.
- **`argos-office-meet 4`**: si hay servidor del bot (`OFFICE_MEETBOT_HOST`) y algún proyecto
  con el bot, la lista pide también las reuniones que empiezan entre hace 30 minutos y dentro
  de 35 (`proximas`) y deja las de esos proyectos en `state/meet-upcoming.json`. No lee las
  notas de una reunión que tiene el bot (`state/meetbot/sent/` o `done/`). Un paso nuevo, antes
  de la lista, lee las transcripciones del bot (`state/meetbot/done/`, dos por pasada) con
  Claude **sin herramientas ni conectores** (`--tools "" --strict-mcp-config`, desde una
  carpeta vacía): resumen, detalles y próximos pasos con el mismo esquema que las notas, al
  mismo lote `mt-<UTC>.json`. Si una transcripción no se puede leer tres veces, pasa a
  `failed/` y vuelven las notas de Gemini.
- **`argos-office-meetbot`** (cron cada minuto, usuario de la oficina, sin Claude): manda el bot
  a la primera reunión que empieza (de un minuto antes a 15 después), **uno a la vez** (Vexa no
  deja dos con la misma cuenta), la sigue hasta que acaba y deja su transcripción en `done/`.
  Pasada la hora del evento más 30 minutos, le pide salir una vez. Si no lo admiten o falla,
  `failed/`. En pausa no entra a reuniones nuevas, pero sigue las que tiene. Su estado
  (`meetbot-status.json`) cuenta en el puesto «Recepción de reuniones».
- **`argos-vexa-gate`** en dev-pro: la oficina llega por SSH con una clave propia cuyo comando
  forzado es la puerta (`restrict,command="sh $HOME/.config/argos/vexa/argos-vexa-gate"`). Solo
  admite `health`, `join <código>`, `meeting <id>` y `leave <código>`, con el código de Meet
  validado. La clave del API de Vexa no sale de dev-pro (`~/.config/argos/vexa/api-key`, 0600)
  ni va en la línea de comandos de `curl`; el nombre del bot y el idioma los fija dev-pro
  (`gate.env`) y no graba. Devuelve el estado y lo dicho, sin las palabras sueltas ni los datos
  de la sesión.

### Puesta en marcha

1. dev-pro: Vexa Compose (`make -C deploy/compose up`, todo en 127.0.0.1), clave del API con
   alcance `bot,tx` y la de Groq en `~/.config/argos/vexa/` (la escribe el dueño).
2. Cuenta de Google del bot (en inglés) y `make login` para guardar su sesión; en `.env`,
   `BOT_AUTHENTICATED=true` y las credenciales de solo lectura del perfil.
3. vic: clave SSH de la oficina en `~/.config/argos/office/meetbot/`, su línea en
   `authorized_keys` de dev-pro y la huella de dev-pro en `meetbot/known_hosts`.
4. `office.env`: `OFFICE_MEETBOT_HOST=<usuario>@<dev-pro>`; instalar los scripts y la puerta.

### Límites conocidos

- Una reunión que se crea con menos de 20 minutos de margen puede no verse a tiempo (la lista
  pasa cada 20 minutos); entonces quedan las notas de Gemini.
- Al apagar el bot en un proyecto, la lista de próximas tarda hasta 20 minutos en olvidarlo.
- Lo que se dice en la reunión puede intentar dirigir al modelo; sin herramientas, lo peor es
  una propuesta falsa en la Bandeja.
- Android no lo porta (goldens `office-meetbot-script`, `office-vexa-gate-script` y
  `office-meet-transcript-prompt` en `pendingAndroidPort`).
