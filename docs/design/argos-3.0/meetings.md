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

## 7b–7d: pendiente de decidir

- **Bot**: Playwright propio o un bot autoalojado (p. ej. Vexa, Apache 2.0). Inclinación:
  Playwright propio.
- **Identidad**: cuenta de Google propia del bot o invitado que hay que admitir.
- **Prioridad** frente a la fase 5 (motores).
- **7d** rompe el «sin backend»: un proceso en tiempo real por reunión. Hay que aceptarlo
  expresamente.
