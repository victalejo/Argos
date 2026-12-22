# Changelog

Formato basado en [Keep a Changelog](https://keepachangelog.com/es/1.1.0/).
El detalle por commit vive en el historial git (Conventional Commits):
`git log --oneline`.

## [Unreleased]

### Añadido
- **OpenCode y Muse Code también hacen encargos.** Además de Claude Code y Codex, un encargo
  «en un agente aparte» puede ir con OpenCode (con MiniMax) o con Muse Code (con tu cuenta de
  Meta): cada uno en su rama, se sigue en Agentes y avisa al acabar, como los demás. En
  «Automático», Muse entra en el reparto según su cuota y tiene su freno en Motores; OpenCode,
  que no dice cuánta cuota lleva, va solo cuando los demás motores están frenados u ocupados.
  OpenCode sin «Todos los permisos» solo lee (no tiene un modo de «solo editar»). En Motores,
  los dos tienen «Probar» y Muse enseña si tiene sesión y su cuota.
- **Reparto automático de encargos entre motores.** Un encargo «en un agente aparte» va por
  defecto con «Motor: Automático»: al lanzarlo, el servidor elige entre Claude Code y Codex el
  que tenga menos cuota gastada y esté libre, para que las dos cuotas duren. En cada proyecto
  (Encargos → «Motores del proyecto») decides con qué motores puede trabajar, y puedes seguir
  eligiendo uno a mano. Las tareas de la Oficina también: «Lanzar con agente» ofrece los
  mismos motores, también al programarlas a una hora, al confiar en sus repeticiones o en un
  chat, y la tarea dice con qué motor arrancó. Motores enseña cuánta cuota lleva gastada Codex
  y tiene un freno por motor: con un motor por encima de su freno, sus encargos esperan y los
  automáticos van al otro.
- **Responder al agente.** Cuando una tarea queda «por revisar» porque el agente pregunta algo o
  dejó algo pendiente, ahora le contestas desde la propia tarea («Responder y que siga») y el
  mismo agente sigue en su rama, con todo lo que ya sabía; o la das por buena con «Está bien:
  dar por hecha». «Pedir un cambio a Claude…» hace lo mismo. Si ese agente ya no está, se
  lanza uno nuevo que lee lo que dijo el anterior y tu respuesta.
- **Tareas desde las reuniones de Google Meet.** Cuando termina una reunión con notas de
  Gemini, la oficina las lee y propone en la Bandeja los próximos pasos que te tocan, con la
  reunión como origen. Eliges qué reuniones son de cada proyecto en Fuentes (palabras del
  título o asistentes). Usa la misma sesión de claude.ai que Gmail, solo lee y no entra a las
  reuniones. Nueva pestaña «Reuniones» en la Bandeja y origen «Reunión» en Pendientes.
- **Motores muestra todos los CLI de cada servidor.** Además de Claude Code, Oficina → Motores
  dice si están Codex, OpenCode y Muse Code, su versión y con qué sesión: Codex, si usa tu
  cuenta de ChatGPT o una clave de API (y si su aislamiento funciona en ese servidor); OpenCode,
  qué proveedores tiene configurados (solo sus nombres). Codex tiene su «Probar», como Claude.
  Solo lee: no instala nada ni escribe en el servidor.
- **Codex como motor de encargos.** Al encargar algo «en un agente aparte» eliges el motor:
  Claude Code o Codex (el `codex` de tu servidor, con tu sesión de ChatGPT). El agente de
  Codex trabaja en su rama como el de Claude, se sigue en Agentes con sus comandos, cambios
  de archivos y respuesta, y al acabar avisa igual. Codex no pregunta: con «Todos los
  permisos» en el proyecto actúa libre; con «Aceptar ediciones», solo escribe en su carpeta;
  con «Preguntar siempre» o «Solo planificar», solo lee. Va un encargo de Codex a la vez por
  servidor y el freno de uso de Claude no lo detiene. Fuera de «Todos los permisos», Codex
  necesita su aislamiento en el servidor (en Linux, `bubblewrap`): sin él, sus comandos fallan.

### Cambiado
- **El freno de encargos por uso pasa al 90 % por defecto** (antes, el 85 %), ahora también
  para Codex. Si lo cambiaste en Motores, se respeta tu valor.
- **Un chat puede escuchar para varios proyectos.** Una persona o un grupo que te habla de
  varios proyectos ya no tiene que estar en uno solo: en Fuentes eliges todos los suyos, y lo
  mismo con los remitentes de Gmail. La recepción propone cada tarea en su proyecto y, si
  duda, en el más probable marcado «por confirmar»: la Bandeja te pide confirmarlo (o
  cambiarlo) antes de aceptar. Elegir un chat para un proyecto ya no lo quita de los demás.
- **La oficina y el central de tareas corren con tu usuario.** Ya no hay usuarios aparte en el
  servidor central: la oficina usa la bóveda de ese servidor (la que abres desde Argos) y
  «Configurar central…» ya no pide sudo ni crea cuentas; los demás servidores entran con una
  clave que solo puede subir y bajar tareas. El aviso de bóveda bloqueada de Oficina tiene
  «Abrir bóveda».

### Corregido
- **Los encargos ya no se quedan «trabajando» para siempre.** En servidores Linux, el
  temporizador de las tareas programadas cerraba el agente de un encargo a los pocos segundos
  de lanzarlo, y el encargo seguía como «trabajando» y frenaba la cola de su proyecto. Ahora
  el agente sigue vivo (el servidor se corrige solo en la siguiente vuelta) y, si el agente
  de un encargo se cierra sin terminar por lo que sea, el encargo pasa a fallido con ese
  motivo, puedes reintentarlo y la cola sigue.
- **Tus propios mensajes ya no crean tareas.** En WhatsApp y Gmail, lo que escribes tú (y lo
  que Comunicación envía en tu nombre) le sirve a la oficina de contexto y para dar por hecho lo
  que ya cerraste, pero ya no se convierte en propuestas: antes un aviso tuyo («subida a las
  tiendas, falta pasarla a producción») acababa en la Bandeja. Los próximos pasos que te tocan
  en una reunión de Meet siguen proponiéndose.
- **«Reintentar» un encargo en un agente aparte ya funciona.** Volvía a crear su carpeta y su
  conversación, fallaba y el encargo se quedaba en la cola bloqueando los siguientes; ahora
  sigue donde estaba.
- **Los resúmenes de los agentes se leen sin símbolos.** En Hoy, en Respuestas y en las
  ejecuciones de una tarea ya no salen los asteriscos ni las almohadillas del Markdown.
- **«Conectar servidores» en Oficina ya no se queda sin hacer nada.** Con todos tus servidores
  conectados y ninguno con la oficina, el botón no tenía nada que conectar. Ahora Oficina,
  Fuentes y Avisos lo dicen y, mientras se conectan, también.

## [3.2.0] - 2026-12-21

### Añadido
- **Freno de encargos por servidor (Oficina → Motores).** Eliges desde qué uso de Claude
  (ventana de 5 horas o semanal) dejan de arrancar encargos nuevos en cada servidor: 70, 80,
  85, 90 o 95 %, o «No frenar». Se guarda en el servidor, así que vale para todos tus
  dispositivos; por defecto sigue en el 85 %.

### Corregido
- **Las tareas que lanza la oficina ya no se detienen a los pocos segundos.** Un encargo en
  agente sin tiempo máximo (los de la oficina y los que pide Claude) se daba por vencido en
  la siguiente vuelta del despachador y quedaba fallido por «pasar de su tiempo máximo».
- **Fuentes y Avisos ya encuentran la oficina.** Argos conecta al abrirse el servidor donde
  vio la oficina la última vez (el central suele no tener proyectos y se quedaba sin
  conectar, con «Fuentes…» y «Guardar» desactivados). Mientras no la encuentra, Oficina,
  Fuentes y Avisos ofrecen «Conectar servidores».

## [3.1.0] - 2026-12-18

### Añadido
- **Avisos por WhatsApp (Oficina → Avisos).** La oficina te escribe desde su número de
  WhatsApp cuando algo te necesita: una respuesta lista para aprobar, una tarea bloqueada, un
  secreto que pide un agente en cualquiera de tus servidores o un problema de la oficina (la
  bóveda bloqueada, la sesión de Gmail caducada o un puesto que falla seguido). Llegan
  agrupados, cada cosa una vez, sin secretos ni el texto de los mensajes, y con el resumen de
  las 8:00 y las 19:00 (hora de Colombia) si lo quieres. El número se guarda firmado por tu
  dispositivo, solo puede ser una persona y se prueba con «Enviar prueba».
- **Enlaces que abren Argos.** Cada aviso trae un enlace (`argos.victalejo.dev/a/…`) que en
  el iPhone/iPad abre la pantalla exacta: la respuesta, la tarea, la bóveda con el secreto
  pedido, Hoy o la Oficina. En el Mac, la página del enlace abre la app.

### Cambiado
- **Mac: una sola barra lateral.** Arriba, Hoy, Bandeja (con lo que te espera), Pendientes,
  Oficina y Confianza; debajo, los proyectos de todos tus servidores, cada servidor con su
  estado y su menú (editar, enviar al iPhone, Doctor, bóveda…) en la cabecera. Desaparece la
  columna de servidores y la ventana «Tareas»: todo se abre en la ventana de Argos. ⌘N crea
  una tarea (en un proyecto, con el proyecto ya puesto) y «Nuevo proyecto» pasa a ⇧⌘N; ⇧⌘L
  lleva a Hoy.
- **Mac: cada proyecto con sus pestañas.** Tareas · Agentes · Terminal · Archivos · Cambios ·
  Secretos · Memoria. Las sesiones sueltas mantienen las de siempre.
- **iPhone/iPad: pestañas Hoy · Bandeja · Proyectos · Oficina.** Hoy pasa entre Hoy,
  Pendientes y Hechas; Bandeja lleva el número de lo que espera; Proyectos es la navegación
  de siempre (los avisos, Spotlight y los enlaces llevan allí).
- **Confianza (Mac e iPhone/iPad).** Todo lo que se hace sin preguntarte en una sola lista:
  chats que se lanzan solos, respuestas sin borrador o con acuse y tareas que se lanzan solas,
  con el dispositivo que firmó cada regla y cómo quitarla.
- **Oficina (Mac e iPhone/iPad).** El estado del central y de la oficina y qué escucha cada
  proyecto, en una pantalla.
- **Nueva imagen.** Acento turquesa en botones y enlaces, y el ojo de Argos en la barra de
  menús: con un punto naranja cuando algo te espera.
- **Hoy, de un vistazo.** La fecha en hora de Colombia, las cifras del día (lo que te
  necesita, los agentes trabajando, lo que vence hoy y lo hecho), «Te necesita» (permisos y
  secretos que piden los agentes, tareas bloqueadas, respuestas por enviar, propuestas y
  tareas por revisar), «En marcha» (también lo programado para hoy) y «Para hoy». El resumen
  de la oficina se abre con «Resumen del día».
- **Bandeja.** Todo lo que te espera en una sola lista, lo más reciente arriba, con pestañas
  Todo · WhatsApp · Gmail · Agentes · Respuestas · Bloqueadas. En el Mac el detalle se ve al
  lado y pasa a lo siguiente al resolver algo. La propuesta dice de dónde sale y cómo se hará
  (proyecto, quién, cuándo y la respuesta al terminar); en el Mac, ↵ acepta y ⌘⌫ descarta.
- **Pendientes.** Vencidas · Hoy · Próximas · Sin fecha, con búsqueda y filtros por proyecto,
  servidor, origen y quién la hace. En el Mac es una tabla (doble clic abre la tarea).
- **Detalle de una tarea.** Arriba el estado y lo principal (hecha o reabrir, lanzar o
  «Pedir un cambio a Claude»), el resumen del agente, la línea de tiempo (de dónde salió,
  cada ejecución, comentarios y la respuesta) y los detalles, al lado en un Mac ancho.
- **Nueva tarea.** Qué hay que hacer, proyecto, quién la hace (tú o Claude Code), cuándo (sin
  fecha, una vez o se repite) y, si la hace Claude, lanzarla al crearla. ⌘↵ la crea.

- **Oficina, de un vistazo.** Cada puesto (Recepción de WhatsApp y de Gmail, Coordinación y
  Comunicación) dice cómo va y cuándo vuelve a pasar; arriba se avisa de lo que pide algo
  (bóveda bloqueada, sesión de Gmail caducada, WhatsApp que no responde, un puesto que no pasa).
  Debajo, los agentes que trabajan, el uso de Claude y lo último que hizo la oficina.
- **Pausar la oficina.** «Pausar todo» detiene la lectura de correo, las propuestas, los
  borradores y todos los envíos hasta que la reanudes; WhatsApp se sigue leyendo para no perder
  mensajes y los agentes que ya trabajan siguen.
- **Fuentes (Mac e iPhone/iPad).** Qué escucha toda la oficina en una pantalla: cada chat de
  WhatsApp con su proyecto, que cambias o quitas desde la propia lista (buscando también los
  chats que aún no se escuchan), y las reglas de Gmail por proyecto (remitentes y etiquetas).
  Si otro dispositivo cambió las fuentes mientras tanto, no se pisan: ves las de ahora.
- **Motores (Mac e iPhone/iPad).** Qué hay de Claude Code en cada servidor: versión, cómo
  inicia sesión (sin mostrar la cuenta), si están los hooks de Argos y de la bóveda y, con
  «Probar», si responde sin teclado. La última prueba se recuerda en el dispositivo.
- **Confianza: dispositivos que firman.** Cada dispositivo cuya firma aceptan tus servidores,
  desde cuándo y en cuáles, con «Revocar…» para quitar su clave de todos a la vez. Las reglas
  se ven como tabla en el Mac.
- **Secretos por proyecto.** La pestaña Secretos de un proyecto (y su botón en el iPhone) muestra
  solo los secretos globales y los de su carpeta, con sus solicitudes y su actividad. Al aprobar
  un secreto eliges una vez, 1 hora o 30 días, y cada secreto dice qué concesión tiene; puedes
  retirarla antes de que caduque.

### Corregido
- La respuesta sugerida de una propuesta ya no dice que Argos no envía respuestas.
- Las tareas creadas en el Mac o en el iPhone llegan al servidor en seguida: antes tardaban
  casi un minuto y quedaba el aviso «El servidor no respondió a tiempo». Lo mismo al guardar
  las fuentes de la oficina.
- En el iPhone y el iPad, Hoy, Bandeja y Oficina se actualizan aunque no tengas abierta la lista
  de proyectos de un servidor.
- Un error al leer las tareas ya no se queda en pantalla cuando el servidor vuelve a responder.
- Los puntos de restauración y la revisión de encargos ya no dejan procesos `sleep` en el
  servidor.
- La lista de dispositivos de confianza de un servidor cuyo shell es zsh ya no da error cuando
  todavía no ha firmado ningún dispositivo.

## [3.0.0] - 2026-12-17

### Añadido
- **Mac e iPhone/iPad: Tareas (primer paso de Argos 3.0).** Una lista de tareas propia,
  ligada a tus proyectos y la misma en todos tus dispositivos: Hoy (lo que vence o ya
  venció y lo que está en marcha), Pendientes por proyecto, cada proyecto y Hechas. Cada
  tarea tiene notas, prioridad, fecha límite con o sin hora, repetición (cada día, ciertos
  días de la semana o un día del mes: al cerrarla se crea la siguiente), estados (en
  marcha, bloqueada con motivo, hecha, descartada) y comentarios. Se guardan en los
  servidores, no en el dispositivo: lo que cambias sin conexión se entrega en cuanto un
  servidor responde. Con «Configurar central…» un servidor guarda la copia de todas y los
  demás se sincronizan con él cada dos minutos por SSH, aunque no tengas ninguna app abierta.
  En el Mac, menú Visualización → Tareas (⇧⌘L) o «Tareas del proyecto» en el menú de cada
  proyecto; en iPhone/iPad, «Tareas» al principio de la lista de servidores.
  Todas las fechas y horas de las tareas van en hora de Colombia.
- **Mac e iPhone/iPad: Bandeja de propuestas.** Lo que la oficina saca de tus chats llega
  a «Bandeja» en Tareas como propuesta, con la cita literal del mensaje, quién lo pidió y
  una respuesta sugerida para copiar o compartir. Nada se convierte en tarea hasta que la
  aceptas (tal cual o editándola); un seguimiento de una tarea se añade como comentario y
  descartar admite un motivo.
- **Mac e iPhone/iPad: fuentes de la oficina.** En el menú de cada proyecto, «Fuentes de la
  oficina…» elige qué chats de WhatsApp escucha la oficina para ese proyecto (por su nombre,
  de tu sesión de WhatsApp en el central) y cómo se describe, para que solo proponga lo
  suyo. La oficina los lee cada 20 minutos.
- **Mac e iPhone/iPad: resumen del día y duplicados.** A las 19:00 (hora de Colombia) la
  oficina deja en Hoy el resumen del día: qué entró por proyecto, qué se hizo, qué vence y
  qué espera respuesta, y cómo fue la oficina (si no pudo escribirlo, por ejemplo con la
  bóveda bloqueada, lo dice). Además une las propuestas que piden lo mismo: la repetida queda
  dentro de la otra en la Bandeja, con el motivo, y nada se acepta ni se descarta solo.
- **Mac e iPhone/iPad: la oficina da por resuelto lo que ya hiciste.** Si escribes en un chat
  que algo ya está hecho o en producción, la propuesta sale sola de la Bandeja (con sus
  seguimientos). Solo cuentan tus mensajes. Al final de la Bandeja ves lo resuelto esta semana,
  con lo que dijiste, y puedes devolverlo con un toque si la oficina se equivocó.
- **Mac e iPhone/iPad: la oficina lee tu Gmail.** En «Fuentes de la oficina…» cada proyecto
  puede tener remitentes o dominios (`persona@cliente.com`, `@cliente.com`) y etiquetas de
  Gmail. Cada 20 minutos la oficina busca en tus buzones los correos de o para ellos, o con
  esas etiquetas, y los trata como los chats: propone lo que sea trabajo del proyecto y da por
  resuelto lo que tú respondas que ya está. Solo lee: no responde, no etiqueta ni archiva.
  Usa la sesión de claude.ai del usuario de la oficina en el central (sus conectores de Gmail).
- **Mac e iPhone/iPad: lanzar una tarea con un agente.** En el detalle de una tarea,
  «Lanzar con agente…» (y en la Bandeja, «Aceptar y lanzar con agente…») encarga la tarea a
  Claude en el servidor de su proyecto, en un worktree y una rama propios: sigue trabajando
  aunque cierres la app, hace commit al terminar y, si lo eliges (activado por defecto), sube
  a main solo si el revisor automático lo aprueba. El encargo lleva la tarea, sus notas, la
  cita de quien la pidió y los últimos comentarios. La tarea pasa a «En marcha» y su sección
  «Ejecuciones» muestra cada intento con el resumen que escribe el agente al acabar. El
  resultado vuelve solo, aunque no tengas ninguna app abierta: si el agente la terminó y lo
  comprobó (y se subió, si lo pediste), la tarea queda hecha; si tiene dudas, falla o el
  revisor la frena, queda en el nuevo estado «Por revisar». Si la cambias a mano mientras
  tanto, Argos no la toca. Con la oficina, lo que el agente dice en su resumen que queda
  pendiente llega a la Bandeja como propuesta, con la frase de la que sale.
- **Mac e iPhone/iPad: lanzar una tarea a una hora.** En «Lanzar con agente», «A una hora»
  (hora de Colombia, hasta 14 días) deja que el servidor del proyecto la lance solo, aunque
  tengas la app cerrada. Este dispositivo firma la orden con una clave que nunca sale de él
  (Secure Enclave) y el servidor solo acepta firmas de los dispositivos registrados en él: ni
  el central puede inventarse una. Si algo no cuadra (firma, orden caducada, plantilla del
  proyecto), no la lanza: la tarea queda bloqueada con el motivo. Las programadas se pueden
  cancelar hasta que empiecen, y «Dispositivos que pueden lanzar…» quita la clave de un
  dispositivo perdido o vendido.
- **Mac e iPhone/iPad: tareas que se repiten y se lanzan solas.** En una tarea recurrente,
  «Lanzar con agente» → «Cada repetición» (tras confirmar con Face ID, Touch ID o el código)
  hace que el servidor del proyecto lance cada repetición a su hora, aunque tengas la app
  cerrada. Lanza siempre el título y las notas que firmaste: si los cambias, deja de lanzarla
  y te lo dice hasta que vuelvas a confiar. «Dejar de lanzarla sola» lo quita en cualquier
  momento.
- **Mac e iPhone/iPad: chats de WhatsApp de confianza.** En una propuesta de la Bandeja que
  viene de WhatsApp, «Aceptar y lanzar solo lo de este chat…» hace que el servidor del proyecto
  acepte y lance con un agente el trabajo nuevo que la oficina proponga desde ese chat, sin pasar
  por la Bandeja. Antes de firmarlo (con Face ID, Touch ID o el código) la app avisa del riesgo:
  cualquiera en ese chat, o quien controle el central, podrá hacer que un agente trabaje en el
  proyecto sin que lo revises. Las preguntas y los seguimientos siguen llegando a la Bandeja, y
  «Dejar de lanzar solo lo de este chat», en la propuesta o en la tarea, lo quita.
- **Mac e iPhone/iPad: responder a quien pidió la tarea.** Cuando una tarea que llegó por
  WhatsApp queda hecha, la oficina redacta en unos minutos un mensaje corto para esa persona,
  con lo que contó el agente y en tu tono (copia el de tus respuestas anteriores). Lo ves en
  «Respuestas por enviar», arriba de la Bandeja: lo envías tal cual o editado, pides otro con
  una indicación («más corto», «de usted») o decides no responder. Sale desde tu WhatsApp, al
  mismo chat y como respuesta al mensaje original, y solo si ese chat sigue entre las fuentes
  del proyecto. Nada se envía sin que pulses «Enviar», y cada borrador se envía una sola vez.
  En el detalle de la tarea ves lo que se respondió y puedes pedir una respuesta si no la hay.
  Para enviar, el servidor de la oficina tiene que estar en ese dispositivo.
- **Mac e iPhone/iPad: responder solo en un chat.** Desde una tarea de WhatsApp o su respuesta,
  «Responder solo en este chat…» hace que las respuestas de ese chat salgan a los pocos minutos
  sin que las revises y, si escribes un acuse de recibo («Recibido, ya lo reviso»), que se
  envíe al aceptar una tarea de ese chat, también si se acepta sola. Antes de activarlo, Argos
  te dice el riesgo y te pide Face ID, Touch ID o el código del dispositivo; la orden queda
  firmada y la comprueba el servidor que lee WhatsApp con las claves de tus dispositivos, así
  que nadie más puede activarlo. Solo cubre lo que llega desde ese momento, y quitarlo es un
  toque.
- **Mac e iPhone/iPad: responder también a los correos.** Cuando una tarea que llegó por Gmail
  queda hecha, Comunicación redacta la respuesta con tono de correo y la revisas como las de
  WhatsApp. Al enviarla, la oficina la manda en uno o dos minutos desde el buzón donde llegó, en
  el mismo hilo, solo a quien la envió y con tu firma de Gmail; mientras tanto ves «Se enviará en
  unos minutos». La oficina solo puede enviar exactamente el texto que aprobaste. Si no puede
  enviarla, la respuesta vuelve a la Bandeja con el motivo para que la reintentes.
- **Tareas: la siguiente repetición también cuando la cierra un agente.** Si un agente
  termina y comprueba una tarea recurrente, el servidor crea la siguiente repetición, como
  cuando la cierras tú.
- **iPhone/iPad: desbloqueo largo de la bóveda para la oficina.** Los secretos se pueden
  marcar como «de oficina» y, si todos los de una bóveda lo son, el iPhone puede dejarla
  desbloqueada 30 días (con Face ID) para que los agentes de la oficina trabajen sin ti. Con
  algún secreto de proyecto en esa bóveda no se permite.
- **iPhone/iPad: bandeja «Te necesita».** Como en el Mac, una lista con lo que te espera
  en los servidores conectados: Claude pidiendo permiso o preguntando, agentes del servidor
  que piden permiso o terminaron, CI fallidos y encargos en pausa por presupuesto. Aparece
  al principio de la lista de servidores cuando hay algo pendiente y cada elemento se abre
  en su sitio. El icono de la app muestra cuántos esperan tu respuesta (se puede quitar en
  Ajustes → Avisos).
- **Mac e iPhone/iPad: presupuestos de todos los proyectos de un vistazo.** «Uso y límites
  de Claude» pasa a llamarse «Consumo de Claude» y añade la sección «Presupuestos»: cada
  proyecto con tope, lo que lleva gastado en la ventana de 5 h y en el día, y si su cola
  está en pausa. «Editar» abre los encargos del proyecto, donde se cambia el tope.

### Cambiado
- **Mac e iPhone/iPad: «Contexto al arrancar Claude» tiene su propia entrada** en el menú
  del servidor (antes estaba dentro de «Uso y límites de Claude»).

### Retirado
- **Informe semanal.** Desaparece de «Consumo de Claude» (antes «Uso y límites de
  Claude»). El uso por proyecto y los límites siguen ahí.
- **Historial de recursos (6 h / 24 h / 7 días).** El monitor de recursos sigue mostrando
  el estado actual y los procesos de Claude huérfanos. Argos deja de tomar muestras y borra
  del servidor lo que había guardado (`~/.config/argos/metrics/`).
- **iPhone/iPad: atajo «Dictar a Claude» y botón «Redactar con Claude».** Para encargar
  algo por voz usa «Pedir a Claude» (Siri ya transcribe lo que dices).
- **iPhone/iPad: avisos push con relay propio.** Siguen los avisos locales y la Live
  Activity. Si los tenías activos, Argos quita sola el hook de cada servidor la próxima vez
  que abras la app y da de baja el dispositivo en tu relay; después puedes borrar tu
  Worker de Cloudflare.

## [1.18.8] - 2026-12-14

### Añadido
- **Mac e iPhone/iPad: elige dónde se abre cada proyecto.** En el formulario del proyecto,
  «Abrir en» decide si empieza en el terminal (con su comando de arranque), en Archivos, en
  Cambios, en el agente o en la última pestaña que usaste en él. Sin elegir nada sigue el
  ajuste general («Agente» en los Ajustes del Mac, «Al abrir un proyecto» en iPhone/iPad),
  que por defecto vuelve a la última pestaña usada, también tras reiniciar la app. En el Mac,
  si Argos ya vio que el servidor no tiene Claude Code instalado o con sesión, el proyecto se
  abre en el terminal en vez de en una tarjeta de error. La elección se guarda en cada
  dispositivo.

### Corregido
- **Mac e iPhone/iPad: el terminal ya no pierde salida ni se traba con ráfagas.** Cuando llegaba mucha
  salida de golpe (p. ej. Claude Code redibujando), Argos descartaba trozos y la pantalla
  podía quedar con basura hasta el siguiente repintado. Ahora no se pierde nada, y la
  salida se junta y se pinta por tandas fuera del camino de las teclas, así que escribir y
  desplazarse siguen fluidos mientras llega texto.
- **Mac e iPhone/iPad: el terminal pinta mucho más rápido cuando tmux desplaza texto.** Argos ya no le
  anuncia a tmux que admite márgenes laterales; con ellos tmux desplazaba de una forma que
  el terminal resolvía casilla a casilla. Con salida abundante tarda casi la mitad y las
  teclas vuelven antes.
- **Mac e iPhone/iPad: lo que escribes aparece enseguida aunque haya salida a chorro.**
  Mientras un programa escupía texto sin parar (Claude Code trabajando, un `build` largo),
  las teclas esperaban detrás de segundos de salida atrasada o ni llegaban a verse. Ahora
  Argos frena la lectura cuando va por detrás, como un terminal nativo, y tmux se salta lo
  intermedio para mostrar directamente el estado actual.
- **iPhone/iPad: desplazar el historial con el dedo funciona aunque tmux tenga el ratón
  desactivado.** Con `mouse off` en tu configuración de tmux el arrastre no hacía nada;
  ahora sube y baja por el historial (modo copia de tmux), una línea por fila recorrida,
  sin cambiar tu configuración. Al volver al final se sale solo del modo copia.

## [1.18.7] - 2026-12-07

### Corregido
- **Mac e iPhone/iPad: «El servidor rechazó abrir un canal SSH nuevo» ya no se queda atascado.** Si el servidor sigue rechazando canales tras los reintentos aunque Argos casi no tenga ninguno en uso (canales perdidos en la conexión compartida), Argos la cierra y abre otra sola, en vez de repetir el error hasta reiniciar.

### Añadido
- **Mac y iPhone/iPad: Claude puede pedirle cosas a Argos.** En cada servidor Argos instala el
  script `argos` y una skill de Claude con cuatro pedidos: crear un proyecto
  (`argos project create "Tienda" --group tienda --git`), dejar un encargo en un proyecto
  (`argos task add "…" --project api`, que corre en un agente aparte y en su propia rama),
  anotar en la memoria de un proyecto (`argos memory add trap "…"`) y pedirte que abras un
  proyecto (`argos open`). Argos te lo muestra («Claude quiere dejar un encargo en…») con el
  texto completo y solo lo hace si aceptas; nada toca `projects.json` sin tu confirmación y
  cada pedido caduca a los 10 minutos.

## [1.18.6] - 2026-12-06

### Añadido
- **iPhone y iPad: widgets y Live Activity.** El widget «Agentes» (pantalla de inicio y de
  bloqueo) muestra cuántos agentes trabajan, cuáles te necesitan y el último CI vigilado. En
  Ajustes → Avisos se puede activar una Live Activity en la pantalla de bloqueo y la Dynamic
  Island con lo mismo. Solo llevan nombres de proyecto y servidor (nunca contenido de
  Claude), que se ocultan si usas el bloqueo con Face ID. Se actualizan con Argos abierta;
  después se marcan «sin actualizar» (iOS corta el SSH en segundo plano).
- **Mac, iPhone y iPad: informe semanal.** En «Uso y límites de Claude», un resumen corto de
  los últimos 7 días: qué proyectos avanzaron (commits de todas las ramas y encargos
  terminados), qué costó más en tokens (en precios de API), qué agentes se atascaron y qué
  encargos quedaron bloqueados (por el revisor, los límites o el presupuesto), con el detalle
  debajo y un botón para compartirlo. Se calcula en el dispositivo con lo que ya hay en el
  servidor, sin IA y sin enviar nada fuera.

## [1.18.5] - 2026-12-06

### Añadido
- **Mac, iPhone y iPad: vista previa integrada de los puertos.** Al abrir un puerto reenviado
  (o aceptar «Claude quiere mostrarte el puerto N»), la web del servidor se abre dentro de
  Argos —en una ventana en el Mac, a pantalla completa en iPhone y iPad— con atrás, adelante,
  recargar y «Abrir en el navegador». No guarda cookies ni caché, solo navega al puerto del
  túnel (nunca a otros servicios de tu dispositivo) y los enlaces a otras webs se abren en el
  navegador solo si los tocas.

### Añadido
- **iPhone y iPad: avisos push reales (opcionales).** En Ajustes → Avisos, «Avisos push»
  (desactivado por defecto) registra el dispositivo en un relay que despliegas tú (un Worker
  de Cloudflare, en `relay/`) y pone un hook de Claude en los servidores que elijas: el aviso
  «proyecto X te necesita» o «terminó» llega al instante, aunque Argos esté cerrado y sin
  esperar a iOS. Por el relay y por Apple solo pasa el tipo de aviso y, si quieres, el nombre
  del proyecto: nunca el contenido de Claude. Es la única excepción al «Argos solo habla con
  tus servidores», y solo si la activas. Necesita la capacidad Push Notifications en el App ID.
- **Memoria de proyecto.** En Encargos, cada proyecto tiene ahora notas (comandos de build y
  pruebas, convenciones y trampas conocidas) que se guardan en el servidor y que Claude
  recibe al arrancar en ese proyecto —también los agentes y los de un worktree—, junto con
  el contexto de Argos. Cuando Claude tropieza dos veces con lo mismo (el mismo comando
  falla con el mismo error), Argos te propone añadir una nota de «trampa conocida» que tú
  editas antes de guardar; lo que descartas no se vuelve a proponer.

## [1.18.4] - 2026-12-06

### Añadido
- **iPhone, iPad y Mac: dictado a encargo.** Nuevo atajo de Siri «Dictar a Claude en ‹proyecto›»:
  hablas («arregla el test que falla en el módulo de pagos») y Argos lo redacta como un encargo
  claro con Claude en el servidor y lo manda al agente del proyecto, sin abrir la app y con el
  modo que elijas (preguntar, aceptar ediciones, solo planificar o sin preguntar). Si el agente
  actúa sin preguntar, la confirmación enseña el texto ya redactado; si no se puede redactar, se
  manda lo dictado tal cual, limpio. El modo elegido nunca cambia el de un agente que ya
  trabaja: se usa uno que ya lo tenga o se crea uno nuevo. En «Encargos» (Mac, iPhone y iPad)
  hay además «Redactar con Claude» para el borrador dictado con el teclado, con «Deshacer redacción».

## [1.18.3] - 2026-12-06

### Añadido
- **Mac, iPhone y iPad: «Deshacer lo que hizo» un agente, en un clic.** Si el proyecto tiene
  activados los puntos de restauración, el servidor hace una marca del estado de la carpeta
  justo antes de que arranque cada encargo y otra al terminar (con el commit del agente), en
  el almacén privado de puntos (`argos-checkpoints.git`, nada en `refs/`). En «Encargos», los
  que ya empezaron tienen «Deshacer lo que hizo»: enseña qué archivos cambiarían y, al
  confirmar, deja la carpeta como estaba al empezar, con la misma copia previa y las mismas
  protecciones de siempre (no pisa lo que no pueda guardar, no toca archivos ignorados y no
  mueve la rama ni los commits). Se conservan las marcas de los 40 encargos más recientes y
  no cuentan en el límite de puntos por turno.
- **Mac: buscador en la bóveda de secretos.** La hoja «Bóveda de secretos» ahora lleva una
  caja para filtrar la lista por nombre o descripción del secreto, sin tocar nunca sus valores.

## [1.18.2] - 2026-11-30

### Añadido
- **Los agentes también pueden guardar secretos en la bóveda.** Con la bóveda desbloqueada,
  Claude guarda un token que obtiene de una API, un archivo o la salida de un comando
  (`comando | argos-secret save NOMBRE`, o `save NOMBRE --file ARCHIVO`) sin que el valor pase
  por sus argumentos ni salga en su respuesta. Queda marcado como «creado por un agente», en el
  proyecto actual o global (`--global`). Solo puede sustituir (`--replace`) los secretos que creó
  un agente: los tuyos solo se cambian desde Argos.

## [1.18.1] - 2026-11-30

### Añadido
- **Mac: la bóveda de secretos, a un clic.** Nuevo botón con una llave en la barra de la
  ventana y «Bóveda de secretos…» en el menú Visualización (⇧⌘B): abre la del servidor
  seleccionado, y dentro de la bóveda un selector cambia a la de cualquier otro servidor
  conectado sin cerrarla.

## [1.18.0] - 2026-11-30

### Añadido
- **Bóveda de secretos para Claude y otros agentes (Mac, iPhone, iPad y Android).** Guarda contraseñas
  y tokens en la bóveda de cada servidor (menú del servidor → «Bóveda de secretos») y los agentes los
  usan por nombre sin ver nunca su valor: Claude escribe `{{secret:NOMBRE}}` en sus comandos
  y Argos lo inyecta al ejecutarlos, o usa `argos-secret` para pasarlo por una variable,
  por stdin o a un `.env`, e incluso crear uno aleatorio sin verlo. Lo que devuelven esos
  comandos llega con el valor tachado, y Claude no puede leer la bóveda ni los `.env` que
  escribe con ella. Cada secreto vale en todo el servidor o solo en los proyectos que
  elijas, y puede pedir tu aprobación: aparece en «Te necesita» para permitirlo una vez o
  durante una hora (con Touch ID). Los valores se cifran en tu dispositivo con tu frase maestra, que
  nunca sale de tus dispositivos; los agentes solo pueden usarlos mientras la bóveda está
  desbloqueada (8 horas por defecto) y cada uso queda registrado. Necesita `openssl` en el
  servidor. En el iPhone/iPad se abre con Face ID y las solicitudes de aprobación se responden
  dentro de la propia bóveda. En Android se abre con la frase maestra cada vez (aún no se
  recuerda en el dispositivo) y también ahí se responden las solicitudes.
- **Insertar secreto en el terminal (Mac, iPhone y iPad).** Cuando sudo, ssh o una base de
  datos te piden una contraseña, elige un secreto de la bóveda y, tras Touch ID o Face ID,
  Argos lo teclea por ti sin mostrarlo.

### Cambiado
- **Android: terminal más legible.** Usa JetBrains Mono (antes la mono del sistema, que en
  algunos teléfonos descuadraba las columnas) y el texto empieza a 14 en vez de 12. Las
  pestañas de las ventanas de tmux se distinguen mejor y muestran su punto de color.
- **Android: subir archivos, junto a «Pegar».** El botón para subir una foto o un archivo
  del teléfono al servidor está ahora al lado de Pegar en la barra del terminal.

### Corregido
- **Android: la barra de ventanas de tmux podía no aparecer.** Si el servidor tardaba en
  listar las ventanas, la barra (y su «+» para crear ventanas) no salía; ahora siempre está,
  con «cargando» o el error y «Reintentar».
- **Android: el teclado del terminal se abría en modo incógnito.** Ahora abre el teclado
  normal (sigue sin autocorrección ni predicciones, que rompen lo que tecleas). Si prefieres
  que el teclado no aprenda lo que escribes (contraseñas, tokens), activa «Teclado privado»
  en el menú ⋮ del terminal.

## [1.17.0] - 2026-11-28

### Añadido
- **Contexto de Argos al arrancar Claude (Mac e iPhone/iPad).** Cuando abres Claude Code en
  un proyecto del servidor, recibe un resumen breve de lo que pasa ahí: cómo acabó el último
  CI de la rama (si `gh` está instalado), los cambios sin commit y lo que va por delante o
  por detrás del remoto, los servidores de desarrollo abiertos en el proyecto, cuántos
  encargos hay en cola o bloqueados, cuántos Claude más trabajan en el mismo repositorio o
  sus worktrees y lo que queda de tus límites y del presupuesto del proyecto. Se activa al
  activar el indicador de Claude en un servidor nuevo; donde ya lo tenías, «Uso y límites de
  Claude» te lo ofrece. Ahí también puedes quitarlo y ver lo que verá Claude en cada
  proyecto. Solo lee, tarda como mucho unos 3 segundos y solo da recuentos y nombres de
  rama: ni secretos ni textos del servidor.

## [1.16.0] - 2026-11-27

### Añadido
- **Biblioteca de encargos: ves el texto antes de enviarlo.** Si el encargo lleva variables
  (`{rama}`, `{ultimo_commit}`…), «Enviar ya» y «Añadir a la cola» enseñan primero el texto
  ya relleno con lo que dice git, y no sale nada hasta que pulsas Enviar. Además, la rama y
  los nombres de archivo solo llevan letras, números y `. _ / @ + -` (lo demás sale como
  «?»), y el último commit es su hash y un asunto corto en una sola línea.
- **Historial de recursos del servidor (Mac e iPhone/iPad).** En «Recursos del servidor»,
  «Guardar historial» deja al servidor tomando una muestra por minuto (memoria, swap, CPU,
  carga y cuánta memoria ocupan los procesos de Claude con sus MCP), aunque no tengas la app
  abierta. Gráficas de 6 h, 24 h y 7 días, con una marca roja cada vez que el sistema se
  quedó sin memoria (si el servidor deja leerlo sin sudo) y los procesos que más memoria
  usan ahora. Ocupa unos cientos de KB, se limpia solo y se puede quitar cuando quieras (el
  temporizador del servidor se queda: lo usan también los encargos y los presupuestos). Si
  después abres una versión anterior de Argos que reinstale el despachador de encargos, el
  historial deja de avanzar hasta que lo vuelvas a abrir con esta versión.
- **Cerrar procesos de Claude huérfanos.** En «Recursos del servidor», «Huérfanos» lista los
  `claude` que ya no cuelgan de ningún panel de tmux ni son agentes de Argos (quedan tras
  cerrarse mal un terminal o tras un OOM), con su memoria, antigüedad, carpeta y orden;
  marca los que quieras cerrar y confirma. Nunca toca los de tmux, screen, zellij, una
  sesión SSH abierta, VS Code Remote, los agentes ni los que lanza Argos para encargos y
  revisiones.

### Corregido
- **«Copiar la salida del último comando» con Claude Code** ya no dice «No se encontró la
  última respuesta de Claude» con las versiones actuales: copia la respuesta entera desde
  la conversación guardada de Claude en el servidor. Si no la encuentra, copia la parte
  visible en pantalla y lo avisa.

## [1.15.0] - 2026-11-27

### Añadido
- **Biblioteca de encargos**: guarda prompts para reutilizarlos, de cada proyecto o comunes a
  todo el servidor (en Mac: menú del proyecto → «Biblioteca de encargos…»; en iPhone/iPad:
  el botón de libros del proyecto). Créalos, edítalos, bórralos y ordénalos; envíalos ya a
  la terminal, añádelos a la cola, elígelos al escribir un encargo, una tarea programada o a
  un agente, o pídelos con Siri y Atajos («Pedir a Claude» → «Encargo guardado»). Rellenan
  solos `{rama}`, `{ultimo_commit}`, `{archivos_cambiados}` y `{fecha}` con lo que diga git
  en el servidor, pueden llevar el modelo y el esfuerzo que prefieras, y la biblioteca
  empieza con unos ejemplos que puedes cambiar. Se guardan en el servidor: los ves en todos
  tus dispositivos.
- **Modelo y esfuerzo por encargo (Mac e iPhone/iPad).** Al añadir un encargo o una tarea
  programada eliges el modelo (Haiku, Sonnet u Opus) y el esfuerzo: Haiku para «actualiza
  las dependencias», Opus para «rediseña esto»; una plantilla de la biblioteca los rellena
  sola. La lista de encargos enseña el modelo de cada uno. En la terminal, la ventana usa
  ese modelo mientras dura el encargo y al terminar vuelve al que tenías.

## [1.14.0] - 2026-11-27

### Añadido
- **Presupuesto por proyecto (Mac e iPhone/iPad).** En «Encargos», apartado «Presupuesto»:
  «este proyecto no gasta más del 20 % de la ventana de 5 h» y/o «como mucho 5 USD al día»
  (coste equivalente con precios de la API). La cola de encargos y las tareas programadas
  del proyecto no empiezan un encargo nuevo mientras pase de su tope: queda en cola con el
  motivo («Pausado por presupuesto: 18 % de 20 % de la ventana, se libera a las 15:00»),
  empieza solo al liberarse y se avisa una vez en la bandeja «Te necesita» y con una
  notificación. Lo que ya está en marcha no se corta y lo que lanzas a mano en el terminal
  no se frena. El tope de la ventana necesita los límites de Claude activados. Actualiza
  Argos en todos tus dispositivos: una versión anterior que encole encargos en el mismo
  servidor reinstala un despachador sin presupuesto (la pantalla te avisa si pasa).

### Corregido
- **Revisor automático antes del push, más difícil de engañar.** Solo aprueba con un
  veredicto claro en su respuesta (uno ambiguo, repetido o disfrazado ya no cuenta como
  aprobado, y cualquier gravedad que no sea baja o media bloquea), y ya no lee la
  configuración de Claude que traiga el propio cambio que revisa (ajustes, hooks o
  servidores MCP del repositorio; tampoco puede suplantar el lector de su respuesta).
- **El uso de Claude vuelve a bajar cuando Anthropic lo rebaja** (por ejemplo, tras usar un
  reinicio) aunque no cambie la fecha de reinicio: ya no se queda en el 95 %.

## [1.13.1] - 2026-11-27

### Corregido
- **iPhone: los proyectos vuelven a abrirse al tocarlos** (iOS 27). La 1.13.0 no bastaba:
  el proyecto arrancaba en el servidor pero la pantalla se quedaba en la lista.

## [1.13.0] - 2026-11-27

### Añadido
- **Revisor automático antes del push (Mac e iPhone/iPad).** Todo encargo que sube a main
  (encargos con push y tareas programadas) pasa antes por Claude Sonnet en tu servidor, en
  solo lectura: mira el cambio completo y lo que se pidió, y si ve un problema de seguridad o
  secretos, algo destructivo, un fallo claro (tests borrados, cambios fuera del encargo) o
  cualquier hallazgo grave, **no sube nada**: el commit queda en su rama y el encargo, en
  pausa con el informe. En «Encargos» y en la bandeja «Te necesita» del Mac eliges «Subir
  igualmente» o «Pedir a Claude que lo arregle» (en la misma rama, y el arreglo se vuelve a
  revisar). Si el revisor no responde a tiempo o su respuesta no se entiende, tampoco sube.

### Corregido
- **iPhone: tocar un proyecto no hacía nada.** Tras volver atrás desde un proyecto, la app
  podía creer que seguía en el terminal y ningún proyecto se abría al tocarlo.

## [1.12.0] - 2026-11-27

### Añadido
- **Vista previa de lo que subes al terminal**: la imagen pegada, la foto o el archivo de
  imagen salen en miniatura en el aviso de subida (y en la cola); púlsala para verla en
  grande y comprobar que es la correcta.
- **Buscar en el historial del terminal** (⌘F en el Mac; la lupa o ⌘F con teclado en el
  iPhone/iPad): busca en todo el historial de la ventana, resalta las coincidencias en el
  propio terminal y salta entre ellas con ↑/↓ (⌘G / ⇧⌘G), con el contador «3 de 12». Opciones
  para distinguir mayúsculas, usar una expresión regular, buscar en todas las ventanas de la
  sesión (con la lista de resultados: al elegir uno, cambia a esa ventana y salta) y copiar
  las líneas que coinciden. Esc cierra la búsqueda.
- **Copiar la salida del último comando** (⌥⌘C en el Mac; en «Opciones» en el iPhone/iPad):
  en un shell copia lo que escribió el último comando; con Claude Code, su última respuesta
  sin la caja del prompt ni la barra de estado. Opcionalmente, las **marcas de prompt
  (OSC 133)** añaden a .zshrc/.bashrc del servidor un bloque (con copia del archivo, y se
  quita igual de limpio) para que el corte sea exacto con tmux 3.4 o posterior.

## [1.11.1] - 2026-11-26

### Corregido
- **Mac: la bandeja «Te necesita» se cerraba sola** al cambiar el número de pendientes o la
  actividad de Claude mientras estaba abierta.

## [1.11.0] - 2026-11-26

### Añadido
- **Tareas programadas (Mac e iPhone/iPad).** En «Encargos», «Nueva tarea programada»:
  «cada noche a las 3:00, corre los tests y arregla lo que falle» o «los lunes, actualiza las
  dependencias». Cada ejecución trabaja en un agente aparte, en su propia rama, hace commit
  y, si lo pides, push a main solo si pasa una comprobación (p. ej. `npm test`). No arranca
  con Claude trabajando en el proyecto, cerca del límite de uso o con el servidor justo de
  memoria; se corta al pasar de su tiempo máximo y, si el servidor estaba apagado a su hora,
  se ejecuta al volver (hasta 12 horas tarde). Argos pone un temporizador en el servidor
  (launchd en macOS, systemd en Linux o cron).
- **Encargos en un agente aparte (Mac e iPhone/iPad).** En «Encargos», «En un agente aparte,
  en su propia rama» hace que el encargo trabaje en una carpeta y una rama nuevas
  (`argos/encargo-…`) sin tocar lo que tengas abierto en el proyecto, con el modo de
  permisos de tus Ajustes; si pides commit, se hace en esa rama.

## [1.10.0] - 2026-11-26

### Añadido
- **Cola de encargos para Claude (Mac e iPhone/iPad).** «Encargos…» en el menú del proyecto
  (en el iPhone, el botón de la portapapeles en el proyecto): escribe lo siguiente que debe
  hacer Claude y empezará solo en cuanto termine lo que está haciendo, uno tras otro, aunque
  la app esté cerrada. Cada encargo puede empezar con la conversación limpia y hacer commit
  al terminar. Si Claude se detiene por el límite de uso, la cola se pausa y sigue sola al
  reiniciarse la ventana. Necesita el indicador de Claude activado.
- **Uso de Claude por proyecto y día (Mac e iPhone/iPad).** En «Uso y límites de Claude» (menú
  del servidor): tokens, respuestas y coste equivalente en precios de la API de hoy, de los
  últimos 7 o de los últimos 30 días, con una gráfica por día y el desglose por proyecto y por
  modelo. Se calcula en el servidor a partir del historial de Claude Code; la primera vez tarda
  unos minutos y después solo lee lo nuevo.
- **Límites de Claude (Mac, iPhone/iPad y Android).** Cuánto llevas de la ventana de 5 horas y de
  la semanal de tu suscripción de Claude, con la hora a la que se reinician, en la lista de
  cada servidor; al llegar al 85 % la línea se convierte en aviso (y en el Mac, en una
  notificación). Es opcional: se activa por servidor desde «Uso y límites de Claude» en su menú.
  Como Claude Code solo da esos datos a su barra de estado, Argos pone la suya, que los
  guarda y después ejecuta la que ya tuvieras (se sigue viendo igual); al quitarla vuelve
  la tuya.

## [1.9.1] - 2026-11-26

### Corregido
- **Mac e iPhone/iPad: la app podía cerrarse sola** al cortar un canal SSH (cancelar un
  comando, cerrar el terminal o terminar una subida) mientras aún llegaban datos de él. Era
  un fallo de la librería SSH; se actualiza a la versión que lo corrige.
- **Claude aparecía como «terminó» con subagentes aún trabajando (Mac, iPhone/iPad y
  Android).** Cuando Claude deja agentes en segundo plano («Waiting for 1 background agent
  to finish»), el indicador ahora sigue en «trabajando» y el aviso de «terminó» llega cuando
  acaban de verdad.

## [1.9.0] - 2026-11-26

### Añadido
- **Cola de subidas con progreso en el terminal (Mac e iPhone/iPad).** Al pegar una
  captura o soltar/adjuntar archivos, un panel muestra el porcentaje y lo que va subido de
  cada archivo. Ya puedes pegar o soltar más cosas mientras otra se sube: esperan su turno
  y sus rutas se escriben en el prompt en el mismo orden. Cada archivo se puede cancelar y,
  si falla, reintentar. El límite por archivo es de 100 MB también en el Mac.
- **Aviso de memoria del servidor (Mac, iPhone/iPad y Android).** Cada sesión con Claude
  ocupa memoria en el servidor; si se llena, el sistema empieza a cerrar procesos y puede
  llevarse todas las sesiones de tmux. Argos vigila la memoria (RAM y swap) y avisa en la
  lista del servidor cuando queda menos del 20 % libre, con cuántos procesos de Claude hay
  en marcha. Por debajo del 10 %, abrir otra sesión pide confirmación.
- **Argos en inglés.** En Mac, iPhone y iPad la app sigue el idioma del sistema: español e
  inglés, y quien tenga otro idioma la verá en inglés. Los mensajes de error, los plurales
  y los tamaños también se adaptan. Lo que Argos ejecuta en el servidor y lo que guarda en
  él no cambia de idioma, así que Mac, iPhone/iPad y Android se siguen entendiendo entre sí.
- **Puntos de restauración por turno (Mac e iPhone/iPad, opcionales).** En «Cambios», cada
  vez que le escribes a Claude en un proyecto se puede guardar cómo estaba tu carpeta, para
  ver qué cambió en ese turno y usar «Deshacer hasta aquí» o «Restaurar este archivo» si no
  te gusta. **Están desactivados por defecto**: se activan proyecto a proyecto y solo
  entonces se instala el aviso correspondiente en el servidor (hace falta git 2.20 o
  posterior). Las copias viven aparte del historial de git (no aparecen en ramas, `git log`,
  `push` ni «Enviar al Mac») y puedes borrarlas todas o quitar el aviso cuando quieras.
  Restaurar es prudente: enseña antes lo que va a hacer, hace una copia previa, no pisa ni
  borra nada que no esté en esa copia, se niega si hay carpetas, repositorios anidados o
  enlaces en el camino y, si Claude está trabajando, ofrece «Detener a Claude y restaurar».
  Cuando Claude termina, un atajo lleva a «Ver lo que cambió en este turno».
- **Doctor del servidor y «Copiar diagnóstico» (Mac, iPhone/iPad y Android).** Una
  comprobación de solo lectura que dice si el servidor está listo (tmux, git, `gh`, Claude
  Code, indicador de Claude, skill de puertos…) y propone el arreglo o el comando para
  copiar. «Copiar diagnóstico» reúne versión, dispositivo y resultado del Doctor; siempre
  quita claves, tokens y contraseñas y, por defecto, también oculta nombres de servidor,
  usuarios e IPs. En el Mac está en el menú del servidor y en Ayuda.
- **Mac: bandeja «Te necesita».** Un icono en la barra de menús (que sigue ahí con la
  ventana cerrada), un botón en la ventana y la insignia del Dock reúnen lo que espera por ti
  en todos los servidores: Claude esperando tu respuesta o un permiso, CI fallida, puertos por
  aceptar, envíos y agentes que terminaron sin que los mirases. ⌘J salta al siguiente que te
  necesita. Se configura en Ajustes → Avisos.
- **Agentes persistentes en el Mac.** El panel Agente lista «En el servidor» los agentes
  que corren allí (también los que creaste desde el iPhone o Android) y se engancha a ellos.
  Una conversación nueva puede quedarse «Mantener en el servidor» (se recuerda por proyecto)
  y una que ya tenías en el Mac se puede «Continuar en el servidor». Sus permisos pendientes
  y avisos de «terminó» entran en la bandeja.
- **«Agentes en este servidor» (Mac, iPhone/iPad y Android).** Todos los agentes de Argos
  del servidor con su memoria e inactividad, para detener uno, detener todos o hibernar los
  inactivos.
- **Reposo automático de los agentes persistentes.** Un agente que lleva horas quieto se
  hiberna solo para liberar memoria; al escribirle, se reanuda con su conversación. En
  Android el plazo se elige por dispositivo y las filas en reposo se distinguen en la lista.
- **Guardia de memoria.** Antes de lanzar otro agente, Argos avisa si el servidor va corto
  de memoria o ya hay 6 o más vivos, y deja seguir bajo confirmación (Mac, iPhone/iPad y
  Android).
- **«Detener» el turno sin cerrar la conversación (Mac y Android).** En el Mac, «Detener»
  y Esc interrumpen lo que Claude está haciendo y la conversación sigue abierta; en Android
  hay un botón «Detener el turno» en el chat. En el Mac, las conversaciones cerradas o
  terminadas se pueden reanudar, y cerrar una con Claude trabajando o esperando un permiso
  pide confirmación.
- **Mac: el formulario de servidor dice qué clave admite.** Al elegir el archivo avisa en el
  momento si no es Ed25519 (y cómo crear una), solo pide passphrase si la clave está
  cifrada y, si «Probar conexión» falla por eso, lo explica en vez de mostrar un error
  técnico.
- **Archivos: hojas de cálculo.** Los `.xlsx`, `.xlsm`, `.xls` y `.numbers` se abren con
  Vista Rápida en el Mac y en el iPhone/iPad (hasta 30 MB; más grandes, a descargar) y con
  «Abrir con…» en Android.
- **iPhone/iPad: alta de servidores sin Mac.** Además de la contraseña y del QR, puedes
  importar o pegar una clave, o crear una en el propio dispositivo («Usar una clave de este
  iPhone»: Argos instala la pública con tu contraseña y la prueba antes de dejar la
  contraseña). La clave se revisa al instante y se explica qué falla si no es válida.
- **iPhone/iPad: menú del servidor** con recursos, indicador de Claude, clave del
  dispositivo, Doctor y «Olvidar host key». Borrar un servidor olvida también su huella.
- **iPhone/iPad: hoja de «Avisos».** Explica qué se avisa, cuándo llegan los avisos en
  segundo plano y el estado real del sistema (permiso, actualización en segundo plano, modo
  de bajo consumo), con enlace a Ajustes. El permiso de notificaciones se pide cuando lo
  decides, no por sorpresa. Solo se silencia el aviso de la ventana que estás viendo, y al
  abrir una sesión se retiran sus avisos ya entregados.
- **iPhone/iPad: indicador de Claude desde el móvil.** Insignia de Claude y color en las
  pestañas de las ventanas, y consejos en la lista para activar el indicador, los avisos o
  pasar a clave del dispositivo. Las ventanas se pueden renombrar y colorear.
- **iPhone/iPad: buscar, filtrar y plegar proyectos**, y buscar y compartir archivos.
- **iPhone/iPad: bloqueo con Face ID** (o el código del dispositivo) opcional en Ajustes:
  pide autenticación al abrir y al volver tras más de un minuto fuera, oculta el contenido en
  el selector de apps y retiene enlaces y avisos hasta desbloquear.
- **iPhone/iPad: atajos de Siri y Spotlight.** «Pedir a Claude» (en un proyecto, sin abrir
  la app: reutiliza el agente en marcha, reanuda el último o crea uno, y le envía el
  encargo) y «Abrir proyecto». Los proyectos conocidos se indexan en Spotlight. Si el agente
  actuaría sin preguntar o aceptando ediciones, pide confirmación (salvo que actives
  «Permitir atajos sin confirmar», desactivado por defecto), vuelve a comprobar el modo antes
  de enviar y respeta el bloqueo con Face ID. Con el bloqueo activo, los nombres de proyecto
  no salen en Spotlight ni en Siri salvo que lo permitas.
- **iPhone/iPad: barra de teclas del terminal más completa.** Mayús+Tab, alt, prefijo de
  tmux, Inicio/Fin, RePág/AvPág y ocultar el teclado; pellizco para cambiar el tamaño de la
  letra y trackpad en iPad. Nuevo ajuste «Opción como Meta» para teclados físicos
  (desactivado por defecto).
- **iPhone/iPad: más ajustes.** El comando de arranque global (el mismo que en el Mac), los
  permisos de los agentes y iCloud, y «Restaurar copia anterior» si `projects.json` se dañó.
- **Android: permiso de red local de Android 17.** Se pide al abrir un servidor con IP
  privada, `.local` o un nombre que resuelve a tu red; sin él, la app falla al instante con
  un mensaje claro en vez de esperar, y las comprobaciones en segundo plano saltan ese
  servidor sin darlo por caído.
- **Android: indicador y avisos de Claude Code en tmux.** Insignias de trabajando / espera
  tu respuesta / terminó en proyectos, sesiones y pestañas de ventana, con avisos de los
  cambios (también en segundo plano) que abren el proyecto en esa ventana; «Activar
  indicador de Claude…» en el menú del servidor.
- **Android: adjuntar y compartir al terminal.** Botón Adjuntar (fotos y archivos), pegar
  una captura y Argos como destino de «Compartir» de otras apps, eligiendo servidor y
  proyecto; la ruta del archivo subido se escribe en la línea de comandos.
- **Android: visores de HTML y PDF** en Archivos. El HTML se ve aislado (sin JavaScript, red
  ni navegación, con «Permitir» solo para esa página) y el PDF se muestra en la app.
- **Android: monitor de recursos, paneles de tmux** (dividir, moverse, ampliar, cerrar),
  **«Enviar comando» a varias sesiones**, renombrar y colorear ventanas, búsqueda de
  proyectos sin distinguir mayúsculas ni tildes, y comando de arranque global con ajustes
  predefinidos.
- **Android: Doctor del servidor y «Copiar diagnóstico»**, y el aviso de un agente abre su
  proyecto → Agentes → su chat.

### Mejorado
- **Contraseña rechazada: qué hacer.** Si el servidor rechaza la contraseña o la clave, el
  aviso recuerda que las contraseñas no se sincronizan entre dispositivos (si la cambiaste o
  funciona en otro, hay que escribirla de nuevo en este) y, en iPhone y iPad, trae un botón
  «Editar servidor» para corregirla sin buscar el menú.
- **No insistir contra un servidor caído ni con credenciales rechazadas.** Una contraseña o
  clave rechazada, o una host key que cambió, detienen los reintentos hasta que hagas algo
  (Conectar, Reintentar, ⌘R, «Olvidar host key»); si es la red la que falla, las
  comprobaciones en segundo plano esperan cada vez más (de 1 a 60 s) en lugar de golpear el
  servidor 20 o 30 veces por minuto, lo que podía activar fail2ban. Lo que haces tú nunca
  espera.
- **Tope de canales adaptativo.** Los comandos cortos de la app usan como mucho 6 canales a
  la vez, el trabajo de segundo plano como mucho la mitad, y el tope baja (hasta 1) al
  primer rechazo del servidor, así que servidores con pocos canales (`MaxSessions`) dejan de
  dar errores de canal. En Android, cancelar un comando ya no deja canales abiertos sin
  dueño.
- **Conexiones muertas detectadas.** Los terminales, agentes y túneles, que tienen su propia
  conexión, se vigilan: si el servidor deja de responder, la conexión se cierra y se
  reconecta sola. Hacen falta varias comprobaciones sin respuesta seguidas y no se sondea
  una conexión con tráfico reciente, así que un agente que está hablando no se corta.
- **Plazo por comando.** Ningún comando al servidor se queda esperando para siempre; las
  operaciones largas (clonar, commit, push, pull, instalar tmux) tienen más margen. Un tmux
  colgado se avisa como plazo vencido.
- **Errores de conexión explicados.** Donde antes salía «(Citadel.SSHClientError error 3)»,
  ahora se dice qué pasó: contraseña o clave rechazada, servidor inaccesible, tiempo
  agotado, conexión cerrada, archivo inexistente o permiso denegado. «Conexión perdida» ya no
  promete «Reconectando…» si no va a hacerlo, y el panel Agente del Mac ofrece «Reanudar
  conversación».
- **Mac: una sola ventana y estado de la app.** Cerrar la ventana no pierde nada (servidores,
  terminales, agentes, avisos y sondeos siguen) y relanzar la app o pulsar el Dock la vuelve a
  abrir. Al salir, Argos confirma si hay agentes trabajando o envíos en curso y cierra todo
  en orden con un plazo de 5 s. Tocar un aviso abre la ventana aunque esté cerrada.
- **Mac: menos comandos al servidor.** Una sola vuelta por servidor resume sesiones, estado
  de Claude y solicitudes de puertos, y el ritmo se espacia con la ventana tapada o cerrada.
- **Mac: renombrar un servidor no cierra nada.** Guardar un servidor solo reconecta si cambia
  a dónde o cómo se conecta. Si el host cambia desde otro dispositivo por iCloud, no se
  cierra nada: aparece «Este servidor cambió en otro dispositivo · Reconectar». El
  formulario solo se cierra si el guardado sale bien y muestra el error si no.
- **iPhone/iPad: girar o redimensionar no te saca de donde estás.** La navegación es una
  sola y se restaura; los terminales se aparcan unos minutos al cambiar de pestaña y, al
  volver de segundo plano, se comprueba la conexión con plazo y se refresca sin vaciar la
  lista (ya no cierra los túneles).
- **iPhone/iPad: el terminal se reconecta solo** (1, 2, 4, 8, 15 y 30 s) y también al volver
  la red, sin reintentar lo que necesita tu intervención. Las comprobaciones en segundo
  plano van en paralelo y con 11 s por servidor, así que uno inalcanzable no agota el tiempo
  de los demás.
- **iPhone/iPad: chat de agentes más robusto.** El borrador se conserva hasta que el envío
  llega, se muestra el estado real de la conexión con reintentos, escribir a un agente en
  reposo lo reanuda y tocar el aviso de un agente abre su chat.
- **Android: terminal y chat no se desenganchan al cambiar de pestaña** del proyecto, y cada
  pestaña conserva su sitio (scroll, carpeta) incluso si el sistema cierra el proceso.
- **Android: túneles que siguen con el navegador delante.** Mientras haya puertos
  reenviados, un aviso en primer plano («N puertos reenviados · Cerrar todo») mantiene la
  app viva aunque salgas del terminal.
- **Android: agentes al día con iPhone y Mac** (hibernación, parada comprobada, envío largo
  por stdin, enganche incremental y recarga desde cero) y avisos en segundo plano por
  WorkManager, con una pantalla de diagnóstico en Ajustes (última comprobación, bucket de
  App Standby y optimización de batería). La conexión se comprueba al volver a la app y al
  cambiar de red en vez de cerrarse.
- **Android: la confirmación de `argos://add-server` avisa si el enlace vino de otra app**
  y muestra servidor y usuario por separado antes del nombre propuesto.
- **Agentes persistentes más seguros al parar y rotar.** Parar un agente detiene su grupo de
  procesos (TERM y, si hace falta, KILL) comprobando antes que el proceso es el suyo; el log
  se rota sin que pierda el sitio quien lo está siguiendo; y si `claude` muere poco después
  de arrancar en un servidor cargado, Argos lo detecta a los 2, 6 y 12 s y muestra el final
  de su registro de errores. Los resultados de herramienta se recortan a 16 000 caracteres.

### Corregido
- **Sesión que muere en el servidor (Mac, iPhone/iPad y Android).** Si la sesión de un
  proyecto se cerraba en el servidor, el terminal se quedaba «Reconectando…» en bucle e
  «Iniciar» no hacía nada mientras la lista no se actualizaba. Ahora el terminal reconoce
  que la sesión ya no existe, deja de reintentar, marca el proyecto como detenido y ofrece
  iniciarlo de nuevo; e «Iniciar» siempre comprueba en el servidor si hace falta crearla.
  Además, el terminal ya no puede engancharse por error a otra sesión cuyo nombre empiece
  igual.
- **«Enviar al servidor» deja el proyecto intacto si falla.** Todo se sube a una carpeta
  temporal y se coloca por lotes sin borrar antes el destino; ante un fallo se limpian los
  temporales, que además no aparecen en los listados.
- **`projects.json` ya no pierde datos entre dispositivos ni versiones.** Mac, iPhone/iPad y
  Android conservan los campos que no conocen, un proyecto ilegible se aparta con aviso en
  vez de invalidar el archivo, una versión más nueva se lee pero no se sobrescribe («actualiza
  Argos en este dispositivo»), y si otro dispositivo lo cambió mientras guardabas, se
  vuelve a leer y se reaplica tu cambio. Si se daña, se puede restaurar la copia anterior.
- **Commits de miles de archivos.** La lista de archivos se pasa a git por archivo (git 2.26
  o posterior; con uno más antiguo se explica) y el mensaje sugerido por Claude se acota.
- **Cambios muestra el diff al día.** Se recarga si el archivo cambió y al volver a
  pulsarlo, y pide confirmación antes de commitear algo que cambió desde que lo viste.
- **«Enviar al iPhone» ya no estropea `authorized_keys`.** Si el archivo no terminaba en
  salto de línea, la clave nueva quedaba pegada a la anterior y ninguna servía (también en
  Android).
- **Sesiones con acentos (todas las plataformas).** Una sesión «diseño» se listaba como «dise_o» en
  servidores sin locale UTF-8 y las acciones sobre ella no la encontraban; el indicador de
  Claude también.
- **«Continuar en el servidor» ya no avisa de «terminó».** Al continuar una conversación del
  Mac, el cierre del historial copiado no genera una notificación en el iPhone ni entra en
  la bandeja.
- **iPhone/iPad: descargas seguras.** El nombre que manda el servidor ya no puede sacar un
  archivo descargado de su carpeta temporal.
- **Android: hooks de Claude al día** (también fallos de herramienta, permisos denegados y
  errores de parada) y sin acumular ajustes de tmux en cada conexión.

### Cambiado
- **Dependencias:** SwiftTerm 1.18 y Sparkle 2.10.1 (Android: Gradle 9.9.0 y slf4j 2.0.20).

### Interno
- Tests de integración contra un `sshd` real y temporal (`scripts/sshd-test-start.sh`),
  goldens de paridad Swift → Kotlin generados con el Swift real y comprobados en la CI,
  puerta de cobertura del núcleo y CI en paralelo; firma Developer ID y notarización
  opcionales en el release.

## [1.8.10] - 2026-11-18

### Corregido
- **«Enviar al servidor» seguía fallando con «El servidor rechazó abrir un canal SSH
  nuevo».** Los comandos cortos de la app (sondeos de Claude, git, puertos…) y las
  subidas en paralelo podían coincidir y superar el límite de canales por conexión del
  servidor (`MaxSessions`). Ahora la app abre como mucho 6 a la vez, el resto espera su
  turno, y si el servidor aun así rechaza un canal se reintenta solo.

## [1.8.9] - 2026-11-18

### Añadido
- **Mac: los servidores se pueden colapsar** en la columna de proyectos. Clic en su nombre
  oculta todos sus proyectos; colapsado muestra cuántos oculta y el aviso de Claude más
  urgente. Se recuerda entre reinicios y nunca esconde resultados mientras buscas o filtras.

### Corregido
- **«Enviar al servidor» fallaba con «Error de NIOSSHError 1».** Las transferencias en
  paralelo dejaban canales SFTP abiertos que agotaban el límite del servidor (`MaxSessions`),
  y entonces fallaba cualquier operación nueva (envíos, rama git…). Ahora se abre un solo
  canal, y los errores SSH se explican en vez de mostrar un código.

## [1.8.8] - 2026-11-15

### Mejorado
- **Mac: Archivos, Cambios y Agente ya no se reinician al cambiar de pestaña.** Si vas al
  terminal y vuelves, siguen donde los dejaste: carpetas desplegadas, archivo abierto,
  scroll, diff y conversación. Cambios se actualiza al volver y no consulta git mientras
  está oculto.

## [1.8.7] - 2026-11-14

### Añadido
- **Archivos: los HTML se ven renderizados** (Mac e iPhone/iPad), con alternativa Vista/Fuente.
  La página se muestra aislada: sin JavaScript ni conexiones a internet, y sin navegar por su
  cuenta; los enlaces se abren en el navegador tras confirmar. Un botón permite JavaScript y
  recursos externos solo para esa página.

### Corregido
- Los archivos de texto en Windows-1252/Latin-1 o UTF-16 ya no se tratan como binarios.

## [1.8.6] - 2026-11-12

### Corregido
- **Mac: el terminal informa bien de su color de fondo.** Las apps que preguntan si el
  terminal es claro u oscuro (opencode, entre otras) podían recibir el negro por defecto o un
  color anterior al cambio de apariencia. Ahora los colores del tema se aplican antes de
  conectar y se recalculan al pasar de claro a oscuro.
- El ajuste del portapapeles de tmux ya no se acumula en cada conexión.

## [1.8.5] - 2026-11-12

### Corregido
- **Terminal: opencode y otras apps de pantalla completa se ven bien con el tema claro.** La
  paleta de 256 colores se generaba a partir del fondo y el texto del tema, lo que invertía
  los grises: fondos casi negros salían gris claro y el texto atenuado apenas se leía. Ahora
  es la paleta estándar de xterm, y Argos le indica a tmux que admite color verdadero.

## [1.8.4] - 2026-11-12

### Añadido
- **iPhone/iPad: «Conectar Claude» en el servidor.** Inicio de sesión guiado (abrir la
  página, pegar el código, comprobación) sin salir de Argos. Se ofrece al crear un agente si
  el servidor no tiene sesión.
- **Android: pestañas de las ventanas de tmux** en el terminal, con «+» para abrir un
  terminal o lanzar un agente y pulsación larga para cerrar.

### Cambiado
- **Publicación más segura.** El Release de GitHub nace en borrador y solo se publica con el
  DMG, el ZIP y el appcast subidos enteros; la publicación de Android pasa antes todos los
  tests y el lint; las acciones de CI van fijadas por SHA (Dependabot las actualiza) y la
  herramienta que firma las actualizaciones se comprueba por hash.

## [1.8.3] - 2026-11-12

### Corregido
- **Mac: «Enviar al Mac» ya trae la conversación de Claude Code.** Antes solo viajaban los
  archivos: al abrir el proyecto en Terminal, Claude empezaba de cero salvo que `~/.claude`
  llegara al Mac por otra vía. Ahora se trae la conversación más reciente y se reanuda.
- **Mac: «Enviar al servidor» lleva de vuelta la conversación del Mac.** Sal de Claude Code
  con `/exit` antes de enviar; en el servidor, `--continue` sigue donde lo dejaste.
- Fiabilidad de conexión, datos y túneles (lote 1 de la auditoría).

### Añadido
- **Avisos de Claude en iPhone/iPad**, y avisos que abren su proyecto al tocarlos.

## [1.8.2] - 2026-11-12

### Corregido
- **Mac: las sesiones ya no se duermen solas al trabajar con varios proyectos.** Solo se
  mantenían 8 terminales conectados; al abrir el 9.º se dormía el menos usado. Ahora son 24.

### Añadido
- **Mac: tope de terminales abiertos a la vez ajustable** en Ajustes → Terminal → Sesiones
  (de 4 a 64). Al superarlo, la sesión que llevas más tiempo sin usar se duerme; sigue
  corriendo en el servidor y se reconecta al abrirla.

## [1.8.1] - 2026-11-11

### Corregido
- **Mac: la pestaña «Cambios» ocupa todo el alto del detalle.** Con poco contenido (por
  ejemplo, «Sin cambios») quedaba centrada con franjas vacías arriba y abajo.

## [1.8.0] - 2026-11-11

### Añadido
- **Pestaña «Cambios» (git en el servidor).** Estado, diff por archivo y elección de qué
  archivos entran en el commit. Además: descartar, commit, push y pull (`--ff-only`). En la
  lista de proyectos, una insignia ✎/↑/↓ muestra los cambios pendientes y los commits por
  subir o por traer.
- **Mensaje de commit sugerido por Claude.** Claude Code, en el servidor, lee el diff de lo
  marcado y los últimos mensajes del repo, y propone un mensaje con el mismo estilo e idioma.
  Usa tu suscripción, nunca la API.
- **GitHub con el `gh` del servidor.** Muestra el PR de la rama con su revisión y sus checks,
  y el CI por workflow. Permite crear un PR (o un borrador), relanzar los jobs fallidos y
  recibir un aviso cuando termina el CI de lo que subiste. Argos no guarda tus credenciales
  de GitHub.
- **Clonar de GitHub como proyecto nuevo**, en el Mac y ahora también en el iPhone/iPad.
- **Ramas en paralelo (git worktree).** Cada rama en su carpeta, como un proyecto propio con
  su agente, para que varios agentes trabajen a la vez sin pisarse.
- **iPhone/iPad: crear, editar y quitar proyectos**, y convertir una sesión suelta en
  proyecto, sin depender del Mac. Incluye un selector de carpetas del servidor que también
  crea carpetas nuevas.
- **Reenvío de puertos** del servidor al Mac y al iPhone/iPad: abre `localhost:<puerto>` hacia
  un servidor de desarrollo remoto, como `ssh -L`. Los túneles sin uso se cierran solos tras
  un tiempo configurable.
- **Skill «argos-puertos» para Claude.** Claude sabe qué puertos tienes reenviados y puede
  pedirte que abras uno; solo se abre si lo confirmas en Argos.

## [1.7.22] - 2026-11-09

### Corregido
- **Mac: indicadores y avisos de Claude Code fiables.** Al interrumpir con Esc ya no se queda
  «trabajando» para siempre. Una ventana ya terminada o esperando no tapa los avisos de las
  demás ventanas de la sesión. Si una herramienta falla o hay un error de la API, el estado ya
  no se queda colgado. Tras aprobar un permiso pasa a «trabajando» mientras corre. App Nap ya
  no retrasa el sondeo con la ventana oculta, y se avisa también con Argos delante si no estás
  mirando esa sesión. Los hooks del servidor se actualizan solos.
- **Terminal: UTF-8 forzado en `tmux attach`**, para que los acentos y símbolos se vean bien.

## [1.7.21] - 2026-11-08

### Añadido
- **iPhone/iPad: seleccionar y copiar en el terminal.** Mantener pulsado y arrastrar selecciona
  (tmux copia al soltar y llega al portapapeles, con aviso «Copiado»). «Seleccionar texto»
  (menú «…») abre el panel con su historial para seleccionar con las asas de iOS, copiar todo
  o compartir.
- **Pegar a la vista**, en la barra del terminal: si el portapapeles tiene una imagen (p. ej. una
  captura), se sube al servidor y se escribe su ruta, como al pegar en el Mac.
- **Adjuntar fotos y archivos** (📎): se suben a una ruta privada del servidor y su ruta queda
  en el prompt, para que Claude Code los lea.

## [1.7.20] - 2026-11-08

### Corregido
- **iPhone/iPad: desplazar con el dedo en el terminal** (p. ej. la salida de Claude Code). Con
  tmux en `mouse on`, arrastrar seleccionaba en vez de desplazar; ahora el arrastre vertical
  se envía como rueda y tmux recorre el historial. Tocar y la pulsación larga no cambian.

## [1.7.19] - 2026-11-08

### Corregido
- **iPhone/iPad: el QR del Mac le da la clave al servidor que llegó por iCloud** en vez de crear
  un duplicado (que además volvía al Mac roto). Un servidor que ya tiene clave no se toca.
- **Un servidor sin clave en el iPhone ya no intenta conectar**: muestra «Falta la clave» con
  «Escanear QR del Mac» o «Importar archivo de clave», y la lista lo marca.

## [1.7.18] - 2026-11-08

### Corregido
- **iPhone/iPad: servidores llegados del Mac por iCloud.** Si usan una clave de `~/.ssh`, el
  error ya explica que las claves no viajan por iCloud y ofrece «Importar clave» (antes pedía
  conceder `~/.ssh` en unos Ajustes que en iOS no existen).
- **La clave importada en el iPhone ya no rompe el servidor en el Mac**: su ruta (dentro de la
  app del iPhone) no se sube a iCloud, y lo que llega de iCloud no pisa la clave importada.

## [1.7.17] - 2026-11-08

### Corregido
- **La hoja «Enviar al iPhone» ya no se queda en blanco** bloqueando la ventana: si el servidor
  se recreaba con la hoja abierta (p. ej. por la sincronización de iCloud), aparecía un recuadro
  vacío sin botones que no se podía cerrar. Lo mismo en «Dispositivos autorizados».

## [1.7.16] - 2026-11-08

### Añadido
- **Conceder `~/.ssh` desde el error de conexión** en la versión de Mac App Store: un botón
  abre el panel para dar acceso y reconecta al confirmar, sin pasar por Ajustes.

### Corregido
- **Seleccionar y copiar texto en el terminal del Mac**: arrastrar o hacer doble/triple clic
  selecciona y ⌘C copia, aunque tmux tenga el ratón activado. El clic simple sigue llegando a
  tmux y ⌥ Option + arrastrar usa la selección de tmux (más allá de lo visible).

## [1.7.15] - 2026-11-08

### Añadido
- **Modo de permisos de los agentes configurable** en Ajustes y por proyecto (Mac, iPhone y
  iPad). Es «todos los permisos» por defecto; con root, los agentes preguntan.

### Cambiado
- **Los agentes nuevos de iPhone y iPad arrancan con todos los permisos**, como en el Mac: ya
  no preguntan antes de cada acción. Para que pregunten, cámbialo en Ajustes o en el proyecto.
  Los agentes que ya existían conservan su modo.

### Corregido
- **Menos avisos del llavero al abrir el Agente en el Mac**: comprobar si hay token ya no lo
  descifra y, con sesión de Claude iniciada en el servidor, no se lee. Si dependes del token
  guardado, macOS volverá a pedir permiso una vez tras cada actualización: pulsa «Permitir
  siempre».

### Seguridad
- El token de Claude del agente del Mac viaja por stdin: en la línea de comandos lo podía
  leer cualquier usuario del servidor.
- Las subidas a `/tmp` usan nombre aleatorio, apertura exclusiva y permisos 0600.
- Reanudar un agente persistente que actúa sin preguntar pide confirmación: su modo se guarda
  en el servidor, donde el propio agente podría cambiarlo.
- Un modo de permisos guardado que no se reconoce pregunta cada acción en vez de dar más
  permisos.

## [1.7.14] - 2026-11-07

### Corregido
- **Modo Agente del iPhone/iPad con servidores zsh** (p. ej. un Mac): fallaba con «No se
  pudieron leer los agentes … no matches found». Los scripts del agente persistente, sus
  avisos y la detección de agentes instalados se ejecutan ahora siempre con `sh`.

## [1.7.13] - 2026-11-07

### Corregido
- **Sin tráfico SSH con el Mac dormido**: mientras el Mac está en reposo, Argos pausa el
  keep-alive, el sondeo de ventanas y la reconexión automática del terminal. Al despertar
  comprueba la conexión enseguida y, si el terminal cayó, se reconecta solo. Cambiar a otra
  app no pausa nada (el keep-alive sigue evitando el «terminal congelado» al volver).
  Gracias a **Kevin Jovy ([@AloreBB](https://github.com/AloreBB))**, que detectó el problema
  y propuso la solución en la PR #2.

## [1.7.12] - 2026-11-07

### Añadido
- **Pestañas del terminal renovadas (Mac, iPhone y iPad)**: `>_ 1`, `>_ 2` para las
  ventanas normales y, si corre un agente, su icono y nombre (la mascota de Claude Code,
  Codex o Grok).
- **Menú «+»**: abre un terminal o lanza Claude Code, Codex o Grok en una ventana nueva,
  en la carpeta del proyecto; los que no están instalados en el servidor salen atenuados.
- **Atajos de pestañas** (Mac y iPad con teclado): ⌘T nueva ventana (o conversación en
  Agente), ⌘W cerrar, ⌘1…⌘9 ir a una pestaña, ⌘⇧[ / ⌘⇧] anterior/siguiente y ⌘⌥1…3
  lanzar un agente. En el Mac viven en el nuevo menú «Pestañas».
- **Cerrar con cuidado**: una ventana con solo el shell se cierra directamente; si corre
  algo, se pide confirmación; la última ventana nunca se cierra (cerraría la sesión).
- **Tarjeta del terminal**: cabecera con lo que corre y la carpeta; barra inferior con
  servidor · rama git · agentes activos (Mac e iPad).
- **Dispositivos autorizados**: en el Mac, menú del servidor → «Dispositivos autorizados…»
  lista los iPhone/iPad con acceso por «Enviar al iPhone» (fecha y huella de su clave) y
  permite revocar cada uno, p. ej. si pierdes el teléfono. Las claves nuevas llevan la
  fecha en su comentario (`argos-iphone-AAAAMMDD-…`).

## [1.7.11] - 2026-11-07

### Añadido
- **Enviar un servidor al iPhone por QR**: en el Mac, menú del servidor → «Enviar al
  iPhone…». Argos crea una clave Ed25519 solo para ese iPhone, la añade al
  `~/.ssh/authorized_keys` del servidor y muestra un QR que el iPhone acepta durante 5
  minutos (con la huella de host key ya verificada). En el iPhone se escanea desde
  Servidores o con la cámara del sistema. El código contiene la clave del iPhone: si
  alguien más lo vio, «Cancelar» la retira del servidor. La clave del Mac nunca sale de él.

### Seguridad
- Un código o enlace `argos://` nunca puede cambiar la identidad (host key) de un servidor
  que el iPhone ya conoce: si no coincide, se avisa y no se añade.

## [1.7.10] - 2026-11-07

### Añadido
- **Cerrar ventanas tmux** desde la barra de pestañas: una «×» en la pestaña activa o al
  pasar el ratón, y «Cerrar ventana…» en el menú contextual, con confirmación. No se
  ofrece en la última ventana (cerraría la sesión entera).

## [1.7.9] - 2026-11-06

### Corregido
- **«Enviar al servidor» decía «Este Mac no tiene la copia»** aunque el proyecto estuviera
  en este Mac: cualquier fallo al leer el registro local del envío se ocultaba. Ahora la
  hoja muestra la causa real (y la registra en el log) y avisa aparte si la carpeta de la
  copia local se movió o se borró.

### Interno
- Nueva variante **Mac App Store** (`ArgosAppStore`) con las mismas funciones; el canal
  GitHub + Sparkle no cambia.

## [1.7.8] - 2026-11-05

### Añadido
- **Filtro por estado** bajo el buscador de proyectos, con el número de cada uno:
  Abiertas (terminal abierto en Argos), Dormidas (corren sin nadie conectado), Detenidas
  (sin sesión en el servidor), En el Mac (enviadas al Mac) y Segundo plano (abiertas en
  otro cliente). Se combina con la búsqueda; pulsar el filtro activo vuelve a «Todos».

## [1.7.7] - 2026-11-04

### Corregido
- **«Abrir en Terminal con Claude Code» no encontraba la conversación** cuando la copia del
  Mac está en otra ruta que en el servidor (p. ej. `~/Desarrollo/entrelingo/revib-agent`
  frente a `~/Desarrollo/revib-agent`). Ahora busca en las dos rutas, trae la más reciente a
  la carpeta local y la reanuda.

## [1.7.6] - 2026-11-04

### Mejorado
- **«Abrir en Terminal con Claude Code» retoma la conversación**: en la copia local de un
  proyecto, Argos reanuda la conversación más reciente de esa carpeta por su ID
  (`claude --dangerously-skip-permissions --resume <id>`), o arranca una nueva si no hay.
  Funciona aunque la conversación se empezara con otra cuenta de Claude (el selector de
  `--resume` no la mostraba).

## [1.7.5] - 2026-11-04

### Cambiado
- **Agente con todos los permisos**: las conversaciones nuevas del panel Agente arrancan en
  modo `bypassPermissions`, así que Claude ejecuta herramientas (Bash, ediciones…) sin pedir
  aprobación.

### Corregido
- **«No se pudo preparar el agente» (NIOSSHError)** con varios proyectos abiertos: el
  servidor SSH limita a 10 los canales por conexión (`MaxSessions`) y Argos los metía todos
  en una sola. Ahora cada terminal y cada conversación del agente usan su propia conexión.
- Los enlaces dentro de un PDF ya no se abren sin control al verlo en Archivos.

## [1.7.4] - 2026-11-03

### Añadido
- **Ver PDFs** en la pestaña Archivos (PDFKit: desplazamiento continuo y texto seleccionable).
- **Descargar al Mac** cualquier archivo del proyecto: botón en la cabecera del visor, clic
  derecho en el árbol o desde la vista de binario. Guarda en Descargas por defecto y avisa
  con «Abrir» / «Mostrar en Finder».

## [1.7.3] - 2026-11-03

### Mejorado
- **Envíos en segundo plano**: «Enviar al Mac» y «Enviar al servidor» ya no bloquean Argos.
  Con «Seguir en segundo plano» la copia continúa mientras trabajas; la fila del proyecto
  muestra el progreso (y el resultado al terminar) y reabre la ventana del envío al pulsarla.
  Si termina con Argos en segundo plano, llega una notificación.
- **Grupos más claros**: el menú del campo Grupo ofrece «Nuevo grupo…» y «Sin grupo», y
  una etiqueta «Nuevo» avisa cuando el nombre escrito creará un grupo.

### Añadido
- **Crear carpeta** en el selector de carpetas del servidor («Nueva carpeta»): la crea
  dentro de la carpeta actual y entra en ella, lista para usarla en el proyecto.

## [1.7.2] - 2026-10-31

### Añadido
- **Abrir en Terminal con Claude Code**: tras «Enviar al Mac» (y desde el menú del proyecto
  que está en este Mac) abre Terminal en la carpeta del proyecto y arranca `claude`.

### Mejorado
- Si la carpeta del proyecto está vacía en el servidor, «Enviar al Mac» lo dice claramente.

## [1.7.1] - 2026-10-31

### Corregido
- **Enviar al servidor** ya no vuelve a subir los enlaces simbólicos que no cambiaron.

## [1.7.0] - 2026-10-31

### Mejorado
- Nueva identidad visual adaptable a los modos claro y oscuro, con navegación de proyectos
  más clara, búsqueda siempre visible y estados de conexión con texto.
- Formularios guiados, búsqueda rápida con ayuda de teclado y acciones más accesibles.
- Paneles de terminal, archivos y agente renovados; animaciones sutiles que respetan
  Reducir movimiento, y acción de abrir proyecto visible antes de los detalles.
- Ajustes de apariencia de la aplicación y vista previa del tema y tamaño del terminal.
- El monitor avisa cuando muestra datos anteriores tras un fallo de actualización.

## [1.6.0] - 2026-10-30

### Añadido
- **Enviar al Mac**: clic derecho en un proyecto → copia su carpeta del servidor a este Mac para
  trabajar en un dispositivo real (incluye `.git` y `.env`; no `node_modules`, builds ni cachés).
  Se marca "en el Mac" (💻) para todos tus Macs y puede detener la sesión del servidor.
- **Enviar al servidor**: devuelve los cambios (sube lo modificado, borra lo borrado, conserva lo
  que cambió en el servidor) y detecta conflictos para que elijas qué versión gana.

### Seguridad
- La sincronización trata al servidor como no confiable: nunca escribe fuera de la carpeta del
  proyecto (rutas y enlaces simbólicos validados), no trae hooks de git y reconstruye
  `.git/config` con una lista blanca (remotos, ramas, usuario).

## [1.5.0] - 2026-10-30

### Añadido
- **Agente de Claude Code integrado con el proyecto**: trabaja en la carpeta del proyecto (sin
  elegir carpetas) y arranca solo al abrir la pestaña Agente.
- **Varias conversaciones en pestañas** por proyecto (+ o ⌘T), con el título de su primer mensaje.
- **Login guiado**: abre la página de autorización en tu navegador, pegas el código en un campo
  y se verifica solo. Si Claude no está instalado en el servidor, Argos lo instala.
- Interfaz renovada: respuestas en Markdown, herramientas con icono y resultados plegables,
  indicador de trabajo y tarjeta de permisos.

### Corregido
- Los agentes ya no dejan procesos `claude` huérfanos en el servidor: al cerrar una conversación
  o detener el proyecto se detiene su proceso.
- El agente no arranca si el servidor tiene poca memoria libre (avisa y permite forzarlo).

### Seguridad
- Un permiso nunca se aprueba con ⏎ por accidente: requiere clic o ⌘⏎.

## [1.4.0] - 2026-10-30

### Añadido
- **Pestaña Archivos** en cada proyecto (también detenido) y sesión suelta: árbol de la carpeta
  del servidor con **iconos por tipo de carpeta** (src, docs, tests, .github, public…) y archivo,
  visor de **Markdown renderizado** (con modo Fuente), **código resaltado** con números de línea,
  imágenes, y **⌘P** para buscar archivos por nombre. Solo lectura.
- Oculta por defecto archivos ocultos y carpetas generadas (`node_modules`, `.git`, `dist`…).

### Seguridad
- El visor nunca sale de la carpeta del proyecto (los symlinks se resuelven y se comprueban).
- El Markdown no carga imágenes remotas y solo abre enlaces http/https/mailto tras confirmar.

## [1.3.0] - 2026-10-30

### Añadido
- **Proyectos**: cada sesión pasa a ser un proyecto anclado a una carpeta del servidor
  (guardados en `~/.config/argos/projects.json`, compartidos entre Macs).
  - **Abrir** un proyecto detenido crea su sesión en la carpeta y lanza el comando de
    arranque (por defecto `cc --continue`; configurable en Ajustes → Proyectos y por proyecto).
  - **Desconectar** (sigue corriendo) o **Detener** (cierra la sesión y libera memoria; el
    proyecto se conserva). **Editar** y **Quitar** (no toca archivos).
  - **Importar sesiones como proyectos** (con la carpeta en la que están) y "Convertir en
    proyecto" para sesiones sueltas.
  - **Detener proyectos en segundo plano** desde el menú del servidor (⋯).

### Corregido
- "Matar" y "Renombrar" usaban coincidencia por prefijo de tmux y podían actuar sobre otra
  sesión cuyo nombre empezara igual; ahora usan el nombre exacto.

## [1.2.11] - 2026-10-30

### Añadido
- **Grupos de sesiones colapsables**: clic en el encabezado del grupo. Se recuerda por
  servidor y grupo; colapsado muestra cuántas sesiones tiene y el aviso de Claude más
  urgente. Con búsqueda activa los grupos se expanden.

## [1.2.10] - 2026-10-30

### Añadido
- **Indicador de Claude Code** por sesión (barra lateral) y por ventana (pestañas):
  esperando tu respuesta, terminó o trabajando, más notificación de macOS con la app en
  segundo plano. Se activa por servidor: clic derecho → "Activar indicador de Claude
  Code…" (añade hooks a `~/.claude/settings.json` conservando los existentes, con copia
  `.argos-backup` y permisos 600).

## [1.2.9] - 2026-10-30

### Seguridad
- **Monitor de recursos más robusto**: valores anómalos del servidor (infinitos, negativos o
  enormes) se rechazan con un aviso en vez de cerrar la app.

## [1.2.8] - 2026-10-30

### Añadido
- **Monitor de recursos del servidor** (botón de la toolbar o ⌥⌘I): CPU, memoria, swap,
  disco, carga, uptime y los procesos que más CPU consumen del servidor activo, refrescado
  cada 3 s mientras está abierto. Requiere servidor Linux.

## [1.2.7] - 2026-10-30

### Añadido
- **Nueva ventana en el mismo directorio**: el botón "+" de la barra de ventanas abre la
  ventana en el directorio del panel activo (como `prefix c`), no en `~`.
- **Renombrar ventanas**: clic derecho en una pestaña → "Renombrar…".
- **Color por ventana**: clic derecho → "Color". Se guarda en tmux (`@argos_color`), así
  que persiste en el servidor y se ve desde cualquier Mac.

## [1.2.6] - 2026-10-30

### Corregido
- **El terminal mostraba `malloc(): invalid size (unsorted)` y no abría la sesión**: durante
  el layout, el terminal reportaba tamaños transitorios (p. ej. 2x1) que se enviaban al
  servidor; zsh 5.9 corrompe su memoria con terminales tan pequeños y abortaba antes de
  `tmux attach`. Ahora se ignoran tamaños menores de 20x5 y el PTY arranca en 80x24 si aún
  no hay un tamaño utilizable.

## [1.2.5] - 2026-06-20

### Corregido
- **El agente se quedaba en "Conectando…" para siempre** (deadlock): `claude` en modo
  stream-json no emite el evento `init` hasta recibir el primer mensaje, pero la UI
  bloqueaba el input hasta "conectar". Ahora la sesión está **lista para escribir desde el
  arranque** (con una pista "Escribe tu primer mensaje para empezar").

## [1.2.4] - 2026-06-20

### Añadido
- **Selector visual de carpeta del servidor**: botón "Elegir…" que abre un navegador de
  directorios remotos (entras/sales de carpetas con clics) en vez de teclear la ruta de
  memoria. Empieza en la última carpeta usada.
- **Recuerda la última carpeta por servidor**: el directorio de trabajo se precarga con el
  último que usaste en ese servidor.
- **Validación del directorio de trabajo** antes de arrancar el agente: si la ruta no
  existe en el servidor, el formulario lo avisa ("El directorio 'X' no existe…") en vez de
  arrancar y fallar con `cd: No such file or directory`.

## [1.2.3] - 2026-06-20

### Corregido
- **Detección de `claude` en el servidor mucho más robusta**: antes el badge podía decir
  "no instalado" aunque `claude` estuviera (si el server usa otra shell o el perfil de login
  imprime texto antes de la ruta). Ahora prueba la shell de login del usuario y varias más,
  comprueba rutas de instalación conocidas (`~/.local/bin`, `~/.claude/local`, …) y descarta
  el ruido del perfil al parsear la ruta.
- **Estado de autenticación tolerante a ruido**: el JSON de `claude auth status` se extrae
  aunque el servidor imprima avisos alrededor.

## [1.2.2] - 2026-06-20

### Corregido
- **Agente: `cd` al directorio `~` fallaba** (se entrecomillaba y `~` no se expande entre
  comillas). Ahora `~` y `~/...` se traducen a `"$HOME"`, así el agente arranca en el home.
- **Errores del agente ahora muestran el stderr real de `claude`** (p. ej. "not logged in",
  opción desconocida) en vez del críptico `NIOCore.ChannelError`.

### Añadido
- **Aviso "(alfa)"** en la pestaña Agente: es una función experimental que puede fallar o
  cambiar.

### Añadido
- **Botón "Iniciar sesión en el servidor"** en el panel de Agente: abre `claude auth
  login --claudeai` en un terminal embebido para autenticar el servidor con tu
  suscripción (sin copiar/pegar tokens). El panel también **detecta y muestra** si el
  servidor ya tiene sesión de Claude (`claude auth status`) y de qué tipo (p. ej. `max`).

### Cambiado
- **Panel de Agente: token opcional**. Ya no obliga a pegar un token. Si el servidor
  tiene sesión de `claude` (botón de login o `claude auth login`), el agente funciona
  sin token. El token de `claude setup-token` queda como alternativa avanzada.
- Se aclara en la UI que el agente usa **siempre tu suscripción, nunca la API**: el
  comando hace `env -u ANTHROPIC_API_KEY`, por lo que es imposible que facture contra la API.

## [1.2.0] - 2026-06-20

### Añadido
- **Panel de Claude Code (opción "Agente")**: nueva pestaña en la columna de detalle, junto
  al terminal tmux (que sigue siendo el modo por defecto). Ejecuta `claude` en el servidor
  remoto vía SSH y muestra la conversación como UI nativa: mensajes, llamadas a herramientas
  y **permisos con botones Permitir/Denegar** (estilo extensión de VS Code).
- **Autenticación con tu suscripción Plan Max** (sin API key): pega el token de
  `claude setup-token` una vez; se guarda en el Keychain y se usa en todos los servidores.
- **Multi-agente**: cada sesión mantiene su propio agente vivo aunque cambies de sesión o de
  modo.

## [1.1.0] - 2026-06-20

### Añadido
- **Zoom de fuente del terminal**: ⌘+ / ⌘− para ajustar el tamaño y ⌘0 para volver al
  original (acotado a 9–24 pt), desde el menú Visualización.
- **Probar conexión**: el formulario de servidor tiene un botón "Probar conexión" que
  conecta, autentica y ejecuta `whoami` con los datos tecleados (sin guardar), mostrando
  éxito (usuario remoto) o el error concreto. Evita guardar un servidor "a ciegas".
- **Enviar comando / broadcast**: envía un comando (vía `tmux send-keys`) a una o varias
  sesiones a la vez (p. ej. `git pull` a backend+frontend) sin teclear en cada terminal.
  Botón en la toolbar (⌥⌘K) y entrada en el menú contextual de cada sesión; el sheet
  permite elegir varias sesiones (agrupadas por servidor) y si pulsar Enter.
- **Gestión de paneles tmux**: menú "Panel" en la barra del terminal para dividir
  (derecha/abajo), navegar entre paneles (↑↓←→), hacer zoom y cerrar el panel activo
  (con confirmación; solo si la ventana tiene más de un panel), sin teclear el prefijo.
- **Agrupamiento de sesiones por prefijo**: la columna central agrupa las sesiones por el
  prefijo `grupo/nombre` (encabezados solo cuando hay grupos reales). Conecta la lógica
  `SessionGrouping`, que ya existía y estaba testeada pero la UI no usaba.
- **Atajos de teclado**: ⌘N (nueva sesión) y ⌘R (refrescar todo) en la columna de sesiones.
- **Reapertura donde lo dejaste**: el servidor seleccionado se recuerda entre arranques.
- **tmux no instalado**: la fila ahora muestra el comando de instalación copiable y un botón
  de "Reintentar".

### Cambiado
- **Feedback de errores que antes se tragaban**: los fallos de "Matar sesión" (y otras
  operaciones sin formulario) se muestran ahora en una alerta en vez de fallar en silencio.
- **Identidad de servidor cambiada (posible MitM)**: se presenta como un caso de seguridad
  con la acción "Olvidar host key y reintentar" junto al error, no como un fallo genérico.

### Rendimiento
- **Tope del pool de terminales (LRU)**: con muchas sesiones abiertas a la vez, el terminal
  menos usado se desengancha automáticamente (vuelve a "dormido" y se reconecta al instante
  al reabrirlo) en vez de mantener PTYs y scrollback creciendo sin límite.
- **Arranque perezoso**: al abrir la app ya no se conecta a TODOS los servidores a la vez;
  solo se carga el seleccionado (los demás se conectan al seleccionarlos o pulsar "Conectar").
- **Keepalive SSH**: un heartbeat mantiene viva la conexión idle (evita el "terminal
  congelado" al volver tras un rato) y detecta antes una caída en vez de al próximo uso.
- **Sondeo de ventanas adaptativo**: el polling de la barra de ventanas usa backoff (3→12s)
  y solo re-renderiza si hay cambios, en vez de un sondeo fijo cada 3s.

### Accesibilidad
- **VoiceOver**: las filas de servidor y de sesión, las pestañas de ventana y el cambiador
  rápido exponen etiquetas con nombre y estado (antes no había ningún modificador de
  accesibilidad).
- **Estado por forma además de color** (daltonismo): el indicador de cada sesión usa una
  forma distinta por estado (viva = punto, error = exclamación, adjunta por otro = persona,
  conectando = spinner, dormida = luna), no solo color.
- **Reducir movimiento**: el cambiador rápido (⌘K) respeta el ajuste del sistema.

### Seguridad
- **Sin servidor sembrado**: se elimina el servidor de desarrollo hardcodeado que viajaba en
  cada build; el primer arranque muestra la lista vacía con un botón para añadir.
- **Keychain más estricto**: las passphrases/contraseñas usan `WhenUnlocked` (no legibles con
  la pantalla bloqueada) y se marcan como no sincronizables (nunca a iCloud).
- **`servers.json` corrupto**: se respalda a un `.corrupt-<epoch>` antes de continuar, en vez
  de sobrescribirse de forma irreversible en el siguiente guardado.

### Interno
- **Concurrencia estricta (data-race safety)**: se activa `SWIFT_STRICT_CONCURRENCY: complete`
  para comprobar nuestro código. Los tipos no-Sendable de Citadel se reconocen con
  `@preconcurrency import`; queda una sola fricción conocida de AppKit (`NSEvent`), documentada.

### Pruebas / CI
- Tests de `SessionsViewModel` (con un `MockSSHService`), de `TOFUHostKeyValidator` y del
  arranque vacío/corrupto de `ServerStore`.
- CI publica la cobertura de líneas en el resumen del job (antes se recolectaba y se descartaba).
- El workflow de release corre la suite como gate y verifica que la versión del binario
  coincida con el tag antes de publicar.

## [1.0.8] - 2026-06-19

### Añadido
- **Cambiador rápido (⌘K)**: buscador difuso para saltar a cualquier sesión de cualquier
  servidor al instante (teclado o clic).
- **Ventanas de tmux**: barra sobre el terminal con las ventanas de la sesión (índice,
  nombre, paneles); clic para cambiar y **+** para crear una nueva.
- Menús **Acerca de Argos**, **Ajustes** (pestañas Terminal + Actualizaciones) y **Ayuda**
  (Documentación / Novedades / Reportar un problema) ahora funcionales.

### Cambiado
- **App en español**: los menús del sistema (Archivo, Edición, Visualización, Ventana,
  Ayuda…) y diálogos ahora se muestran en español.

## [1.0.7] - 2026-06-18

### Añadido
- **Icono de la app**: ojo "todo-vidente" con un prompt de terminal (`>_`) — guiño a
  Argos Panoptes. Reemplaza el icono genérico.

## [1.0.6] - 2026-06-18

### Añadido
- **Conexiones persistentes**: las sesiones abiertas mantienen su terminal vivo en un
  pool; volver a una sesión ya cargada es **instantáneo** (no se re-attacha cada vez).
- **Estado visual por sesión** (el puntito): 🟢 viva · 🟡 conectando · 🔴 error ·
  🔵 adjunta por otro cliente · 🌙 dormida. Menú contextual **"Desconectar (dormir)"**
  para liberar recursos.

## [1.0.5] - 2026-06-18

### Corregido
- La build ad-hoc no arrancaba con Sparkle embebido (Hardened Runtime rechazaba el
  framework por distinto Team ID). Añadido `disable-library-validation`. **v1.0.4 estaba
  rota; usa v1.0.5+.**

## [1.0.4] - 2026-06-18

### Cambiado
- **Actualizaciones OTA con [Sparkle](https://sparkle-project.org/)**: reemplaza el
  comprobador propio. Ahora descarga e instala el update dentro de la app ("Instalar y
  reiniciar") sin pasar por el navegador, evitando la cuarentena de Gatekeeper en cada
  versión. Firma EdDSA propia (sin cuenta Apple). El release publica un ZIP + `appcast.xml`
  firmado además del DMG.

## [1.0.3] - 2026-06-18

### Añadido
- **Comprobador de actualizaciones**: consulta el último GitHub Release, compara con
  la versión instalada y, si hay una nueva, ofrece descargar el DMG (hoja de aviso).
  Comando de menú "Buscar actualizaciones…" + chequeo silencioso al arrancar.

## [1.0.2] - 2026-06-18

### Añadido
- **Autenticación por contraseña** además de clave Ed25519: selector en el
  formulario; la contraseña se guarda en Keychain (namespace separado).
- **Vista unificada de sesiones**: las de todos los servidores en una sola lista,
  agrupadas por servidor y con su estado de conexión; **búsqueda/filtrado**.
- **Subida de archivos por SFTP**: pegar una imagen (⌘V) o **arrastrar archivos**
  desde Finder al terminal → se suben a `/tmp` y la ruta remota se inserta en la
  línea de comandos.
- **Apariencia configurable**: tamaño de fuente y tema (claro/oscuro/Solarized)
  desde Preferencias (⌘,), persistidos y aplicados en vivo.
- **Reconexión automática** con backoff exponencial ante caídas de red/SSH.
- Menú **Edición** (⌘C/⌘V/⌘X/⌘A) para copiar/pegar en el terminal.
- **LICENSE** (Apache-2.0) y workflow de **Release** que publica el `.dmg` con notas
  generadas automáticamente desde los Conventional Commits.

### Corregido
- **Portapapeles OSC 52**: la copia desde apps remotas (p. ej. "c to copy" de Claude
  Code) ahora llega al portapapeles del Mac (handler propio en el parser; el
  `TerminalView` de SwiftTerm en macOS no reenvía OSC 52 al delegate). El bootstrap
  habilita `set-clipboard on` en el tmux del servidor.
- **Scroll del ratón** reenviado al PTY cuando hay mouse reporting (tmux/apps); antes
  solo desplazaba el buffer local.
- Lectura de claves en `~/.ssh` mediante entitlement de excepción (el App Sandbox
  bloqueaba la ruta y la conexión fallaba).
- El terminal ya no queda tapado por la barra de título; pantalla de carga mientras
  se conecta la sesión.

## [1.0.1] - 2026-06-17

### Añadido
- Workflow de **Release DMG**: build Release con firma ad-hoc + empaquetado `.dmg`
  e instalación arrastrando a Applications.

## [1.0.0] - 2026-06-17

### Añadido
- Gestor **multi-servidor**: modelo `Server` + `ServerStore` persistente; alta/
  edición/borrado de servidores desde una UI de 3 columnas.
- **Keychain** para passphrases de clave SSH (`KeychainStore`).
- **App Sandbox + Hardened Runtime** con entitlements (notarización-ready); la
  clave SSH se lee por security-scoped bookmark.
- `protocol SSHServicing` para inyección de dependencias y tests con mock.
- Target de **tests** (Swift Testing) + **CI** (GitHub Actions) con cobertura y
  verificación de sincronía XcodeGen.
- Acción **"Olvidar host key"** para resetear el TOFU tras reinstalar un servidor.
- Logging estructurado con `os.Logger`.

### Cambiado
- `project.yml` (XcodeGen) es la **fuente de verdad**; el `.xcodeproj` se versiona
  como artefacto generado.
- Buffer de salida del PTY acotado (`bufferingNewest`) para salidas muy grandes.
- Sheets de crear/renombrar unificados en `SessionNameSheet`.

### Seguridad
- Eliminado el *footgun* de passphrase hardcodeada en el código fuente.
- `SessionNameValidator` rechaza caracteres de control y el prefijo `-`.
- Persistencia de host key: los fallos de decode/escritura ya se registran.

## [Inicial] - 2026-06-14
- Commit inicial y fases 0-1.
