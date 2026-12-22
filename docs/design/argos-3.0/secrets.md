# Secretos en la 3.0

La bóveda de la 2.x (`ArgosCore/Vault/`) se mantiene tal cual: valores cifrados en el
dispositivo, claves de trabajo con caducidad en el servidor, uso por **nombre** con
`argos-secret`, aprobaciones como concesiones HMAC (`grants/`) y auditoría en `audit.log`. La
3.0 no cambia su criptografía. Cambian tres cosas: **quién pide** secretos (puestos,
trabajadores a cualquier hora, motores que no son Claude), **cómo te enteras** con la app
cerrada y **cómo se aprueba de antemano** lo programado.

## Quién usa qué secreto

| Quién | Secretos | Cómo |
|---|---|---|
| Recepción · WhatsApp | Ninguno | El lote lo prepara `argos-intake whatsapp fetch`, que usa la clave de WAHA con `argos-secret exec --env WAHA_API_KEY`. El agente nunca la ve |
| Recepción · Gmail | Ninguno | Conectores de claude.ai (decisión del usuario): la autorización es la sesión del CLI, no un secreto de la bóveda |
| Coordinación | Ninguno | Solo trabaja con el log de tareas |
| Comunicación | Ninguno | El envío lo hace `argos reply send` con la clave de WAHA (igual que el fetch). Gmail va por conector |
| Trabajadores | Los del proyecto, como hoy | `{{secret:NOMBRE}}` y `argos-secret exec`, con los hooks `PreToolUse` y `SessionStart` de la bóveda. En motores sin hooks, ver abajo |
| Motores con API key | `CODEX_API_KEY`, `XAI_API_KEY`, `META_API_KEY`, `DEEPSEEK_API_KEY`… | El lanzador del adaptador las inyecta con `argos-secret exec --env` al arrancar. Nunca en archivos de configuración del CLI |

### La bóveda de la oficina

La oficina corre con el usuario de Argos en el central, así que usa **la bóveda de ese
servidor** (`~/.config/argos/vault/`), la misma que se abre desde la app. Sus secretos (la clave
de WAHA y las claves de API de los motores de los puestos) se marcan como «Secreto de la
oficina»: solo una bóveda con todos sus secretos de oficina admite el desbloqueo de 30 días,
desde el iPhone. Hasta el 21-12-2026 la oficina corría como `argos-office` con una bóveda
aparte; se unió a la del usuario porque dos usuarios para un mismo servidor confundían.

### Motores sin hooks

La sustitución automática de `{{secret:NOMBRE}}` y el bloqueo de lecturas de la bóveda
dependen de los hooks `PreToolUse` y `SessionStart` de Claude. Para otros motores:
- **con hooks equivalentes** (Codex, Muse Code y Grok tienen `PreToolUse`): el adaptador
  instala el mismo hook de la bóveda traducido a su formato;
- **sin hooks**: el motor puede usar `argos-secret exec` (está en el `PATH` y su
  `AGENTS.md` global le explica cómo), pero sin la red de seguridad de los hooks. La app
  marca el proyecto como «secretos sin protección de hooks con este motor». Por defecto, esos
  motores no reciben concesiones automáticas.

## Aprobar desde el iPhone (decisión del usuario)

Cualquier dispositivo con la clave maestra recordada (`VaultDeviceKey`, llavero del
dispositivo, con Face ID o Touch ID) puede aprobar. El iPhone **ya puede** hacerlo en la 2.x
(`VaultScreen`). Lo nuevo es el flujo cuando nadie está mirando:

1. Un trabajador o un script pide un secreto. La bóveda deja la solicitud como hoy y el nodo
   emite además `secret.requested` en el log de tareas, con nombre, proyecto, tarea, motor y
   motivo, **nunca el valor**.
2. **Aviso** por los canales configurados ([server-first.md](server-first.md)):
   - **WhatsApp a tu número** con un enlace `argos://vault/approve?server=…&request=…`;
   - **notificación nativa** en el Mac y el iPhone cuando la app está viva.
3. Al abrir el enlace, el iPhone muestra **qué** se pide, **para qué tarea**, **qué motor**
   y **qué proyecto**. Pide Face ID, desenvuelve la clave maestra, calcula la concesión
   (HMAC) y la escribe en el servidor por SSH. Respeta el bloqueo con Face ID de `AppLock`.
4. Si el iPhone no tiene la clave maestra recordada, pide la frase maestra (como hoy).
5. El trabajador, que esperaba con plazo, continúa. Si nadie aprueba a tiempo, la tarea pasa
   a `blocked` con motivo `secret` y queda en la Bandeja.

El enlace del WhatsApp **no lleva nada secreto**: solo identificadores. Abrirlo sin la app ni
la clave no sirve de nada, y la aprobación siempre exige desbloqueo biométrico.

## Concesiones previas para lo programado

Para que una tarea de las 3:00 no se quede bloqueada esperando a que despiertes:
- Al crear o aprobar una tarea **programada o recurrente**, la app lista los secretos que el
  proyecto suele usar (por `audit.log`) y ofrece **concederlos de antemano** a esa tarea:
  nombres, número de usos y caducidad que cubra su calendario (por ejemplo, 35 días para una
  mensual).
- Es el mecanismo de concesiones de la 2.x (`grant` con `expiresAt` y `uses`), con duración
  larga y ligada a la tarea en el log (`task.updated` con `secrets`).
- **Antes de que caduquen** las claves de trabajo del servidor (8 h por defecto) o una
  concesión previa, la oficina avisa con tiempo para renovarlas desde el iPhone.

## Lo que se ve en las apps

- **Bandeja**: «Un agente pide un secreto» con tarea, motor y motivo; aprobar (una vez, N
  usos o hasta una fecha) o rechazar.
- **Proyecto → Secretos**: nombres disponibles (nunca valores), alcance, concesiones activas
  con su caducidad y el registro de uso del proyecto.
- **Oficina → Actividad**: los usos de secretos aparecen como eventos (quién, cuál, para qué
  tarea).
- **iPhone**: pantalla de aprobación rápida desde el aviso.

## Invariantes (siguen con tests)

- Ningún valor sale por stdout, stderr, argumentos, el log de tareas ni los avisos.
- La salida de lo que se ejecuta vuelve tachada.
- Se respetan el alcance (global, proyecto u oficina) y la aprobación.
- Cada uso queda en `audit.log`, y en la 3.0 también como evento sin valor.
