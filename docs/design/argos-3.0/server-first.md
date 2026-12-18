# Server-first: qué cambia respecto a la 2.x

En la 3.0 **nada puede depender de que haya una app abierta**. Este documento repasa lo que
hoy procesa la app y dónde pasa a vivir.

| Hoy (2.x) | Dónde vive | En la 3.0 |
|---|---|---|
| Sondeo (`WorkspacePoller`): estado de Claude, sesiones, puertos, peticiones, vault, presupuesto… | App | Sigue en la app **solo para mostrar**. Lo que dispara acciones pasa al `tick` del servidor |
| Cola de encargos, tareas programadas, revisor y presupuestos (`dispatch.sh`) | Servidor | Igual. Es la base de la 3.0 y se amplía con `work_task` y los motores |
| Bandeja «Te necesita» (`AttentionList`) | App (Mac) | Se calcula a partir del log de tareas y del estado del servidor. La pinta cualquier app, también el iPhone |
| Peticiones de Claude (`argos project/task/memory/open`) | Las lee el sondeo; actúa la app al aceptar | Se convierten en **propuestas** del log. Aceptar sigue siendo una acción del usuario (firmada) |
| Avisos «terminó / espera permiso» (`AgentNotifier`, notificaciones locales, BGAppRefresh) | App | Hacen falta avisos que salgan **del servidor**. Ver abajo |
| Memoria del proyecto (`ProjectMemory`, copia en `memory/<clave>.txt`) | App escribe, hook lee | Igual. Se añade la memoria global (`global.txt`) |
| Aprobaciones de la bóveda (concesiones HMAC con la clave maestra) | Cualquier app con la clave maestra (Mac o iPhone) | Igual, con aviso y aprobación desde el iPhone aunque la app esté cerrada ([secrets.md](secrets.md)) |
| Sincronización de servidores y huellas TOFU por iCloud | Apps (variante App Store e iOS) | Igual: es configuración de las ventanas, no de la oficina |
| Agentes persistentes (FIFO más log) | Servidor | Igual, generalizado por motor ([engines.md](engines.md)) |
| Port forwarding | App | Igual: es interactivo por naturaleza |

## Avisos con todo apagado

Decisión del usuario (2026-12-16): **WhatsApp a su propio número y notificaciones nativas
del Mac y del iPhone**.

- **WhatsApp a tu número** (canal garantizado): la oficina ya tiene WAHA. Un script
  (`argos notify`), no un agente, envía al chat configurado del usuario un texto corto con
  **enlaces `argos://`** que abren la pantalla exacta: aprobar una respuesta, una propuesta o
  un secreto. Destino fijo, configurado desde la app y firmado como política. Nunca lleva
  secretos ni contenido sensible del cliente más allá del título de la tarea.
- **Notificaciones nativas**:
  - **Mac**: la app vive en la barra de menús aunque se cierre la ventana. Mientras el Mac
    está encendido, avisa con notificaciones locales a partir del log (sondeo o modo espera).
  - **iPhone**: las notificaciones locales solo salen cuando iOS despierta la app
    (BGAppRefresh), algo que no es fiable ni inmediato. Para que el iPhone avise **con la app
    cerrada** hace falta push de verdad (APNs), y eso exige un relay. El de la 2.x se retiró.
    Opciones: aceptar que en el iPhone el canal fiable sea WhatsApp y lo nativo un extra, o
    recuperar un relay propio y mínimo solo para «hay algo nuevo», sin contenido.
    **Decidido (usuario): WhatsApp es el canal fiable; las notificaciones del iPhone son un
    extra cuando iOS despierta la app. No se recupera el relay.**
- Qué se avisa y cuándo lo decide una regla común a los canales: inmediato para respuestas
  por aprobar, secretos y bloqueos; el resto, en el resumen. Se agrupan los avisos para no
  inundar el chat.

## La bóveda

Ver [secrets.md](secrets.md). En resumen: la criptografía no cambia, cualquier dispositivo
con la clave maestra (también el iPhone) aprueba, el aviso llega por WhatsApp con un enlace,
y lo programado lleva concesiones previas.

## Las apps como ventanas

- **Leen**: log de tareas, estado de la oficina y estado de los servidores, por SSH, como
  hoy.
- **Deciden**: aceptar, rechazar, aprobar, lanzar y configurar. Cada decisión es un **evento
  firmado** con la clave del dispositivo.
- **No procesan**: ninguna regla de negocio corre solo en la app. Si la app tiene lógica
  (validación, plegado del log), el servidor tiene la misma.
- **Mac e iPhone/iPad iguales**: Hoy, Bandeja, Pendientes, Proyecto y Oficina en ambos. En
  el iPhone se prioriza lo rápido: aprobar respuestas, aceptar propuestas y ver el resumen.
- **Android**: cliente ligero; no porta la oficina. Sus formatos siguen siendo aditivos, así
  que una versión publicada de Android no rompe nada al conectarse a un servidor con
  oficina.

## Compatibilidad con versiones publicadas

- Todo lo nuevo vive en carpetas nuevas (`work/`, `office/`, `bin/argos-hub`), o en claves
  nuevas del `meta` de los encargos (`work_task`, `engine`), que las versiones viejas
  ignoran.
- `dispatch.sh` lo reinstalan también versiones publicadas de la 2.x. Las funciones nuevas
  deben llamarse desde un script aparte (`work.sh`) que el despachador invoque solo si existe
  (`[ -f … ] &&`), como ya se hace con los hooks.
- Los motores no-Claude solo los lanza la 3.0. Una 2.x que vea un encargo con
  `engine=codex` lo lista, pero no lo controla. Se marca en el `meta` para que lo muestre
  como «otro motor».
