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
| Aprobaciones de la bóveda (concesiones firmadas con la clave del Mac) | Mac | Pendiente. Ver abajo |
| Sincronización de servidores y huellas TOFU por iCloud | Apps (variante App Store e iOS) | Igual: es configuración de las ventanas, no de la oficina |
| Agentes persistentes (FIFO más log) | Servidor | Igual, generalizado por motor ([engines.md](engines.md)) |
| Port forwarding | App | Igual: es interactivo por naturaleza |

## Avisos con todo apagado

El relay de push se retiró en la 2.x. Las notificaciones locales del iPhone dependen de que
iOS despierte la app, y eso no es fiable. Para avisar con las apps cerradas hacen falta
avisos que salgan del servidor. Opciones (decisión pendiente del usuario):

1. **WhatsApp a tu propio número** (propuesta): la oficina ya tiene WAHA, así que Comunicación
   envía «3 cosas te necesitan: …» al chat del usuario consigo mismo. No añade
   infraestructura y es el canal que el usuario mira. Lo emite un script con un destino fijo
   y configurado, no el agente.
2. **ntfy propio** (o Gotify) en el central, con su app. Es un servicio más que mantener.
3. **Recuperar push APNs** con un relay propio. Es lo que se retiró por su coste de
   mantenimiento.
4. **Solo al abrir la app**. No cumple «sin el PC encendido», pero vale como modo mínimo.

Sea cual sea el canal, qué se avisa y con qué frecuencia lo decide una regla (resumen cada
X horas; inmediato solo para respuestas pendientes y bloqueos), no cada puesto por su cuenta.

## La bóveda

Hoy las concesiones de uso de un secreto se firman con claves derivadas de la clave maestra,
que solo está en el dispositivo (HMAC). Un trabajador lanzado por la oficina a las 3:00 que
necesite un secreto no tiene a quién pedírselo. Opciones (propuesta):
- **Concesiones de larga duración por proyecto**, aprobadas de antemano desde la app («los
  encargos de este proyecto pueden usar `STRIPE_TEST_KEY` durante 30 días»). Usa el
  mecanismo actual con caducidad larga.
- Las claves de trabajo ya caducan a las 8 h. Una tarea programada que necesite secretos debe
  pedir **renovación anticipada**: Comunicación avisa por el canal de avisos con tiempo.
- No se cambia la criptografía de la bóveda en la 3.0. Las firmas nuevas de tareas y
  políticas usan claves asimétricas aparte ([security.md](security.md)).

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
