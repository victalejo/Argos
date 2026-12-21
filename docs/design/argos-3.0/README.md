# Argos 3.0 — una oficina de agentes en tus servidores

Estado: **borrador de diseño** (2026-12-16). Nada de esto está implementado. Las decisiones
marcadas «(usuario)» las tomó el usuario en la conversación de diseño del 2026-12-16. Las
marcadas «(propuesta)» son del asistente y se pueden cambiar.

Maquetas: lienzo «Argos 3.0 — maquetas» (Hoy, Bandeja, Proyecto y Oficina en el Mac; Hoy y
aprobar una respuesta en el iPhone).

## El problema

Con muchos proyectos abiertos, el trabajo llega por demasiadas puertas: grupos y contactos de
WhatsApp, varias cuentas de Gmail, lo que dejan pendiente los propios agentes y lo que uno
recuerda. Las peticiones se pierden, el seguimiento está en la cabeza del usuario y cada
respuesta al cliente hay que escribirla a mano. Argos 2.x resuelve *ejecutar* (terminal,
agentes, encargos, tareas programadas), pero no *recibir, ordenar y cerrar* el trabajo.

## La idea

**Argos 3.0 es una oficina de agentes que vive en tus servidores.** Recibe todo lo que te
piden, lo convierte en tareas por proyecto, las hace (tú o un agente, con el CLI que elijas),
y cierra respondiendo a quien lo pidió. El Mac y el iPhone dejan de ser el cerebro y pasan a
ser **ventanas**: con todo apagado, la oficina sigue trabajando.

```
 WhatsApp (WAHA) ─┐                         ┌─ trabajador Claude  (dev-vps)
 Gmail (4 cuentas)┼─► Recepción ─► Coordinación ─► trabajador Codex   (dev-vps)
 Agentes / tú  ───┘   (propone)   (ordena y      └─ trabajador Gemini (iap-dev-01)
                                    asigna)                │
                         Bandeja ◄──── te necesita         ▼ resumen
                      (Mac/iPhone)                  Comunicación ─► respuesta al cliente
```

## Principios

1. **Todo corre en los servidores** (usuario). Ninguna función depende de que el Mac o el
   iPhone estén encendidos. Las apps leen, deciden y firman; no procesan.
2. **Sin backend propio** (usuario). La lógica de la oficina son sesiones de agentes de IA
   (Claude Code por defecto) con instrucciones, más scripts pequeños y deterministas para lo
   que no debe decidir un modelo: sincronizar, verificar firmas, enviar y lanzar.
3. **El estado vive en archivos, no en el contexto de un agente** (propuesta). Las sesiones se
   compactan, se reinician y se caen; el log de tareas es la fuente de verdad y cualquier
   puesto puede retomar su trabajo leyéndolo.
4. **Libertad para el usuario, límites para terceros** (usuario + propuesta). Nada frena lo
   que hace el usuario: sin topes que bloqueen, con cola en vez de rechazo y con «de
   confianza» activable donde quiera. Lo que sí está limitado es lo que puede hacer un mensaje
   de WhatsApp o un correo: proponer, nunca ejecutar por sí solo, salvo que el usuario lo
   habilite expresamente.
5. **Varios motores** (usuario). Claude Code, Codex, Antigravity/Gemini, opencode, Grok, Muse
   Code, Hermes y los que vengan, elegibles por proyecto.
6. **Se construye sobre la 2.x.** El despachador (`dispatch.sh`), los encargos, las tareas
   programadas, el revisor, los presupuestos, los agentes persistentes, los worktrees y la
   bóveda se reutilizan. La 3.0 añade una capa encima: tareas, oficina, fuentes y motores.
7. **Convenciones del repo intactas.** Formatos aditivos en `~/.config/argos/`, scripts para
   `/bin/sh` (dash) con plazo, el servidor no es de fiar, y Mac e iPhone/iPad con las mismas
   funciones. Android es un cliente ligero y no porta funciones nuevas (CLAUDE.md).

## Glosario

| Término | Qué es |
|---|---|
| **Tarea** | Un trabajo pendiente de un proyecto: título, notas, estado, fecha, quién la hace y de dónde vino. Es nueva en la 3.0. |
| **Encargo** | Una *ejecución* de un agente (concepto de la 2.x, `~/.config/argos/tasks/`). Una tarea hecha por un agente lanza uno o más encargos. |
| **Propuesta** | Una tarea, comentario o respuesta que sugiere la oficina o un agente y que espera en la Bandeja. |
| **Oficina** | El conjunto de puestos (sesiones de agente) que corren en el servidor central. |
| **Puesto** | Una sesión con un papel fijo y permisos propios: Recepción, Coordinación, Comunicación. |
| **Trabajador** | Un agente que ejecuta una tarea en el servidor de su proyecto, con el motor elegido. |
| **Motor** | Un CLI de agentes (Claude Code, Codex…) detrás de un adaptador común. |
| **Fuente** | Un canal de entrada: WhatsApp (WAHA), Gmail, agentes o manual. |
| **Central** | El servidor que guarda el log de tareas y aloja la oficina (producción, con usuarios propios). |
| **Nodo** | Cualquier servidor de proyectos que sincroniza con el central. |
| **Política** | Una regla firmada por un dispositivo del usuario («las tareas de este grupo se ejecutan solas», «enviar a Laura sin preguntar»). |

## Documentos

| Documento | Contenido |
|---|---|
| [office.md](office.md) | Puestos, permisos, ciclo de rondas, comunicación entre sesiones y supervisión |
| [tasks.md](tasks.md) | Modelo de tarea, log de eventos, sincronización con el central, bandeja y respuestas |
| [engines.md](engines.md) | La capa de motores y el estado de cada CLI investigado |
| [server-first.md](server-first.md) | Qué hay que reformular de la 2.x para que nada dependa de las apps |
| [security.md](security.md) | Modelo de amenazas, firmas y políticas |
| [secrets.md](secrets.md) | Secretos: quién usa cuáles, aprobar desde el iPhone y concesiones previas |
| [terms.md](terms.md) | Términos de uso de cada motor para usarlo sin nadie al teclado |
| [poc.md](poc.md) | La prueba de concepto que valida las incógnitas antes de construir |
| [meetings.md](meetings.md) | Reuniones de Google Meet: notas de Gemini (7a) y, más adelante, el bot (7b–7d) |

## Decisiones del usuario (2026-12-16)

- La memoria global es entre **todos sus servidores**, para uso personal.
- Tareas propias, independientes del Tablero de IA Portafolio, **siempre asociadas a un
  proyecto**, con tareas recurrentes personales.
- La sincronización entre servidores debe funcionar **siempre**, aunque no haya ninguna app
  abierta. Unos minutos de retraso son aceptables; si lo instantáneo es barato, mejor.
- Central en el **servidor de producción** (donde ya corre WAHA) o en el VPS nuevo.
- Las tareas pueden **lanzar agentes**, solas si son «de confianza» o con un «arrancar»
  manual, y pueden ser **programadas**.
- Al terminar, un **resumen** (sin diff).
- Pocas restricciones: no quiere que Argos le impida hacer cosas.
- Las propuestas de agentes y fuentes van a una **bandeja aparte**.
- **WhatsApp** (WAHA en producción) cada **20 minutos**, por grupos y contactos de cada
  proyecto. **Gmail**, todas las cuentas.
- Al terminar una tarea, **responder de forma humana** a quien la pidió.
- **Todo en Argos**, ejecutado por sesiones de agentes y **sin backend**. Varias pestañas y
  sesiones si hace falta, con `/rc` y comunicación entre sesiones de la misma máquina.
- **Multi-CLI**: Claude, Codex, Gemini, Grok, opencode, Muse Code, Hermes, DeepSeek…,
  elegibles por proyecto.

## Fases (propuesta)

El orden ataca primero «me estoy perdiendo» y deja la automatización arriesgada para cuando lo
básico esté probado.

| Fase | Entrega | Valor |
|---|---|---|
| 0 | Prueba de concepto ([poc.md](poc.md)) | Confirma lo que no sabemos antes de construir |
| 1 | Log de tareas, central y sincronización; vistas Hoy, Pendientes y Proyecto; tareas manuales y recurrentes | Una sola lista de todo, en todos los servidores |
| 2 | Fuentes WhatsApp y Gmail, Recepción y Coordinación, Bandeja de propuestas | Nada se pierde en los chats |
| 3 | Tareas que lanzan agentes (firmas, políticas, programación, resumen), sobre los encargos de la 2.x con Claude como primer motor | La oficina trabaja sola |
| 4 | Comunicación: respuestas como borrador y luego automáticas por contacto | Se cierra el ciclo con el cliente |
| 5 | Más motores: Codex, opencode, Grok, Muse Code, Hermes, Antigravity | Repartir por motor y por coste |
| 6 | Memoria global, espera instantánea, mover el central y canal de avisos | Pulido |
| 7 | Reuniones de Google Meet ([meetings.md](meetings.md)): 7a notas de Gemini → propuestas; 7b–7d escuchar, responder y hablar con un bot de Vexa autoalojado | Las reuniones también dejan tareas |

## Decisiones del 2026-12-16 (segunda ronda)

- **Avisos**: WhatsApp a su propio número y notificaciones nativas del Mac y del iPhone
  ([server-first.md](server-first.md)).
- **Gmail**: con los conectores de claude.ai.
- **Términos de uso**: Argos es solo una interfaz sobre los CLI oficiales, cada uno con la
  cuenta del propio usuario. Se revisan igualmente por motor ([terms.md](terms.md)).
- **Secretos**: las aprobaciones se piden al iPhone ([secrets.md](secrets.md)).

## Decisiones del 2026-12-16 (tercera ronda)

- **Avisos en el iPhone**: WhatsApp es el canal fiable y las notificaciones del iPhone son un
  extra. **No se recupera el relay APNs.**
- **Autenticación**: con API key en lo que no es código (los puestos de la oficina que leen
  WhatsApp y Gmail, ordenan y responden). **Para el código, 100 % los CLI con la suscripción
  del usuario** (trabajadores). Ver [terms.md](terms.md).
- **Maquetas** añadidas para Pendientes, Fuentes, Crear oficina, Motores en el Doctor,
  Proyecto → Secretos y Resumen diario.

## Decisiones del 2026-12-16 (cuarta ronda)

- **Zona horaria**: todo lo de tareas y oficina va **siempre en hora de Colombia**
  (`America/Bogota`), fijada en el código y no como ajuste. Da igual el huso del dispositivo,
  de los nodos o del central. Los scripts del servidor la ponen con `TZ=` explícito.
- **Gmail**: sigue con los conectores de claude.ai. El CLI ya está en el central, pero corre
  con API key, y los conectores solo cargan con la sesión de claude.ai: el puesto de Gmail
  necesita un `/login` del usuario una vez.

## Preguntas abiertas

Ninguna por ahora.
