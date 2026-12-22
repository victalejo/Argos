# Tareas, log de eventos y sincronización

## Modelo de tarea

Una **tarea** es un trabajo pendiente de un proyecto. Siempre tiene proyecto (decisión del
usuario); lo que llega sin proyecto claro espera en la Bandeja como propuesta hasta que se le
asigna.

| Campo | Notas |
|---|---|
| `id` | ULID: ordenable por tiempo y único sin coordinación |
| `title`, `notes` | `notes` en markdown |
| `project` | La clave del proyecto en `projects.json` (servidor + ruta) |
| `state` | `pending` · `running` · `blocked` (con motivo) · `done` · `dropped` |
| `priority` | `low` · `normal` · `high` (opcional) |
| `due` | Fecha u hora límite (opcional), con zona horaria |
| `recurrence` | Opcional: `daily` · `weekly:<días>` · `monthly:<día>`, más hora y zona. Al cerrarse una recurrente se crea la siguiente |
| `assignee` | `me` o `agent` |
| `engine` | Si `agent`: motor elegido o «el del proyecto» |
| `launch` | Si `agent`: `manual` (espera tu «arrancar»), `auto` (de confianza) o `at:<hora>` (programada) |
| `trust` | Firma del dispositivo que la creó o aprobó, o la política que la cubre ([security.md](security.md)) |
| `source` | `manual` · `whatsapp` · `gmail` · `agent`, con `ref` (id de mensaje o hilo), `from` (remitente) y `quote` (cita corta) |
| `reply` | Opcional: canal, destino (siempre el origen), modo (`draft` o `auto`) y estado |
| `runs` | Encargos lanzados: servidor, id del encargo, motor, inicio, fin, resultado y **resumen** |

Fuera de la primera versión, a propósito: subtareas, etiquetas, kanban, asignar a otras
personas y estimaciones. Si hacen falta, entran como eventos nuevos sin romper nada.

### Tarea y encargo

Son dos cosas distintas:
- la **tarea** es *qué* hay que hacer y su seguimiento (puede durar días);
- el **encargo** de la 2.x es *una ejecución* de un agente.

Cuando una tarea con `assignee=agent` se lanza, el nodo de su proyecto crea un encargo con el
`dispatch.sh` existente (`target=agent`, worktree y rama propios) y una clave nueva en el
`meta` del encargo: `work_task=<id>`. Al terminar, el despachador emite `run.finished` con el
resumen. Si se reintenta, se crea otro encargo y la tarea acumula `runs`.

### Responder al agente

Cuando una ejecución acaba «por revisar» (con dudas, una pregunta o algo pendiente), el dueño
le contesta desde la tarea y **el mismo agente sigue**: es otro encargo (otra ejecución, con su
`work_run`) con el mismo `agent=`, `dir=` y `branch=` que el anterior (`reuse_worktree`). El
despachador le escribe la respuesta si el agente sigue vivo o lo relanza: `launch.sh` no rehace
un worktree que ya existe y, si el agente ya tiene conversación (`out.ndjson` no vacío), Claude
la reanuda con `--resume` en vez de empezar otra con el mismo `--session-id`; Codex sigue su
hilo solo. Así se arregla también «Reintentar» de un encargo en agente. Si el revisor había
bloqueado el anterior, el nuevo lleva `fixes=` y se revisa todo otra vez. El prompt es la
respuesta y las instrucciones fijas del resumen, de donde salen el resumen y el veredicto de la
ejecución nueva. La respuesta queda además como comentario.

Si el agente ya no está (sin su encargo en la cola, sin worktree o sin conversación), se lanza
uno nuevo: el prompt de una tarea con ejecuciones anteriores lleva lo que dijo el último agente
y en qué rama quedó su trabajo si no llegó a main, y los comentarios (entre ellos, la
respuesta). Si el encargo anterior sigue en cola o en pausa por el límite de uso, se espera.

### El resumen

Al lanzar, el prompt del encargo termina con una instrucción fija: «al acabar, escribe una
sección `## Resumen` para alguien no técnico: qué cambió, dónde verlo y qué queda pendiente».
El despachador la extrae del mensaje final del agente:
- en Claude, del `result` de `stream-json`;
- en otros motores, de su evento final ([engines.md](engines.md)).

Si no aparece, se guarda el mensaje final recortado. **No se guarda el diff** (decisión del
usuario); la rama queda enlazada en el encargo por si hace falta.

Lo que el agente deja como «pendiente» se convierte en propuestas: el agente llama a
`argos work propose`, o Coordinación lo extrae del resumen.

## Log de eventos

El estado de las tareas no se guarda como una tabla que todos editan, sino como un **conjunto
de eventos inmutables**. Es la decisión clave del diseño, porque:
- **No hay conflictos.** Mac, iPhone, puestos de la oficina y trabajadores escriben a la vez
  sin pisarse: cada uno solo *añade*.
- **Sincronizar es unir conjuntos.** Un nodo y el central intercambian los eventos que le
  faltan al otro. No hay merge, solo unión (un CRDT de crecimiento).
- **Historial y auditoría gratis.** La línea de tiempo de cada tarea y la actividad de la
  oficina salen del mismo log.

### Formato en disco

```
~/.config/argos/work/
  v                              # versión del formato (1)
  events/<yyyy-mm>/<ulid>.json   # un archivo por evento, inmutable
  state/                         # caché derivada (se puede borrar y reconstruir)
    tasks.json                   #   estado actual plegado
    cursor                       #   último evento plegado
  outbox/                        # eventos locales aún sin subir al central
  keys/devices/<id>.pem          # claves públicas de los dispositivos del usuario
  policies/<id>.json             # políticas firmadas
```

Un archivo por evento (en vez de un JSONL al que se añade) evita cerrojos entre escritores y
hace que sincronizar sea copiar los archivos que faltan.

Evento (JSON, campos desconocidos se ignoran):

```json
{"v":1,"id":"01JF…","ts":"2026-12-16T16:20:11Z","task":"01JE…",
 "kind":"task.updated","by":{"kind":"device|office|worker|script","id":"…"},
 "data":{"state":"done"},
 "sig":"…opcional: firma del dispositivo…"}
```

Tipos: `task.created`, `task.updated` (campos), `task.comment`, `proposal.created`,
`proposal.accepted`, `proposal.rejected`, `run.requested`, `run.started`, `run.finished`,
`reply.drafted`, `reply.approved`, `reply.sent`, `policy.set`, `memory.global.set`,
`office.activity`. Un tipo desconocido se ignora, así que las versiones viejas no se rompen.

**Plegado**: los eventos se ordenan por `(ts, id)` y, por campo, gana el último. Los relojes
de los servidores pueden ir desfasados. Para lo que importa, como el estado de un `run`, se
usan transiciones válidas y no solo el orden: un `run.finished` no se deshace con un
`run.started` más viejo.

**Validación**: todo lo leído del log se valida como cualquier dato del servidor (tamaños,
tipos y campos conocidos). Un evento inválido se ignora y se registra; nunca bloquea el
plegado.

## Sincronización con el central

### Quién habla con quién

- **Los nodos llaman al central.** Nunca al revés, y nunca un nodo a otro. El central no
  necesita acceso a los servidores de proyectos. Si el central cae, cada nodo sigue con su
  copia y su `outbox`.
- Cada nodo tiene una clave SSH propia que en el `authorized_keys` del usuario del central
  (desde `argos-hub 2`; antes, de una cuenta `argos-hub`) lleva:

  ```
  command="~/.config/argos/bin/argos-hub",no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding ssh-ed25519 AAAA… argos-node:<servidor>
  ```

  Con esa clave **solo se puede ejecutar `argos-hub`**: sin shell, sin túneles y sin entrar en
  producción. `argos-hub` lee la orden de `SSH_ORIGINAL_COMMAND` y acepta pocos verbos:
  - `push` (eventos por stdin, validados y con tope de tamaño);
  - `pull <cursor>` (eventos llegados después del cursor);
  - `watch <cursor>` (espera hasta que haya eventos nuevos, con plazo);
  - `ping`.
- Las **apps** hablan con el central por su conexión SSH normal (el usuario conserva todo su
  acceso) y escriben eventos firmados.

### Cuándo

- **Al escribir**: un evento local se sube en el momento (`push` en segundo plano). Si falla,
  queda en `outbox` y lo reintenta el `tick`.
- **Al recibir**:
  - **base**: `pull` en el `tick`, cada 2–3 minutos (el temporizador de la 2.x ya corre cada
    minuto en cada nodo con encargos programados);
  - **opcional**: modo **espera**. Cada nodo mantiene un `argos-hub watch` abierto. Es una
    conexión SSH ociosa que vuelve en cuanto hay eventos, sin sondeo constante y con un coste
    prácticamente nulo. Si se cae, queda el `tick`. Del lado del central es un bucle que
    duerme sobre la carpeta de eventos (con `inotifywait` si existe; si no, comprueba cada
    pocos segundos un archivo de secuencia, lo que es barato).
- Los nodos **solo bajan lo que les toca**: eventos de sus proyectos y globales. Las apps lo
  bajan todo.

### Mover el central

Desde el principio debe existir «Exportar central» (un tar del log, las claves y las
políticas) e «Importar en otro servidor», que además reescribe el destino de los nodos.
Encaja con la migración del servidor de desarrollo que está en curso.

## Bandeja

La Bandeja es la vista de las **propuestas** (`proposal.created` sin aceptar ni rechazar) y de
lo que espera al usuario: respuestas por aprobar, permisos de trabajadores y tareas bloqueadas.

Por propuesta se ve: origen (fuente, chat o cuenta, remitente), **la cita que la motivó**,
título propuesto, proyecto, quién la haría y la respuesta prevista al terminar. Acciones:
- **Aceptar y lanzar**: crea la tarea firmada y, si es de agente, `run.requested`;
- **Aceptar sin lanzar**: va a Pendientes;
- **Editar**;
- **Descartar** (opcionalmente con motivo, para que Coordinación aprenda del criterio).

El usuario puede crear desde ahí una **política** («las tareas de este grupo se ejecutan
solas»), firmada y explicada antes de guardarse ([security.md](security.md)).

La bandeja «Te necesita» de la 2.x (Mac) y su lista de atención se integran en esta Bandeja.
Los elementos actuales (permisos, CI, revisor, presupuesto…) siguen existiendo como tipos.

## Respuestas

Cuando una tarea con `reply` pasa a `done`:
1. Coordinación pide la respuesta a Comunicación.
2. Comunicación redacta un texto humano con el tono del usuario (aprendido de ejemplos que él
   aprueba) a partir de la cita original y el resumen. Nunca incluye detalles técnicos que el
   resumen no traiga, ni promete nada nuevo.
3. Según la política del contacto o proyecto:
   - **borrador** (por defecto): `reply.drafted` aparece en la Bandeja y en el iPhone, con
     «Enviar», «Pedir otro» y «No responder»;
   - **auto**: se envía sin preguntar. Solo con una política firmada por contacto o proyecto
     (decisión del usuario: sin trabas, pero activado por él).
4. El envío **solo va al origen** registrado en la tarea, y se registra como `reply.sent`:
   - **WhatsApp**: lo hace un **script** (`argos reply send <tarea>`), no el agente. El script
     toma el destino de la tarea (mismo chat), nunca de lo que diga el agente.
   - **Gmail** (conectores, decisión del usuario): Comunicación usa la herramienta de
     responder del conector. Un hook `PreToolUse` del puesto **solo la deja pasar** si el
     hilo coincide con el `reply` de una tarea con `reply.approved` (o con política `auto`), y
     una sola vez por respuesta. Cualquier otro envío, borrador o destinatario se niega.
5. **Acuse de recibo** opcional por política («recibido, queda apuntado») al aceptar la tarea.

## Memoria global

Es un evento `memory.global.set` con el texto completo (versión entera, no diferencias). Cada
nodo lo escribe en `~/.config/argos/memory/global.txt`. El hook `SessionStart` de Claude
(`SessionContextScript`) lo añade junto a la memoria del proyecto. Para otros motores, un
bloque marcado dentro de su archivo global de instrucciones (por ejemplo `~/.codex/AGENTS.md`),
**nunca** dentro del repo del proyecto. Lo edita el usuario o se propone desde un agente
(propuesta en la Bandeja).

## Lo que se ve en las apps

- **Hoy**: te necesita, en marcha, vencen hoy, hechas hoy y el resumen diario.
- **Pendientes**: todas las tareas abiertas, agrupadas por *vencidas / hoy / próximas / sin
  fecha*, con filtros por proyecto, servidor, fuente y quién la hace.
- **Proyecto → Tareas**: las del proyecto, más la configuración de su oficina (motores,
  fuentes, confianza).
- **Bandeja**: propuestas, respuestas y permisos.
- **Oficina**: puestos, trabajadores, actividad y uso.
