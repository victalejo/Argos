# Gestor de secretos

Claude usa credenciales **sin verlas nunca**. Los secretos viven en la bóveda del usuario (el
Llavero de Apple, con Face ID / Touch ID) y Argos los escribe en el servidor solo cuando el
usuario lo aprueba, o cuando ya aprobó y pidió «recordar» exactamente esa entrega.

## Piezas

| Pieza | Dónde | Qué hace |
|---|---|---|
| Bóveda | `KeychainSecretVault` (`ArgosCore/Secrets/SecretVault.swift`) | Llavero, por nombre. iCloud (`kSecAttrSynchronizable`) en iPhone/iPad y en el Mac de la App Store; solo local en la variante GitHub del Mac (sin entitlement de iCloud). |
| CLI de Claude | `~/.config/argos/bin/argos-secret` (`SecretScripts.cliScript`) | `request`, `wait`, `exec`, `save`, `generate`, `list`. POSIX sh (dash), sin locale, con plazo. Nunca imprime un valor. |
| Skill | `~/.claude/skills/argos-secretos/SKILL.md` | Cuándo y cómo usarlo; «nunca pidas al usuario que pegue un secreto en el chat». |
| Operaciones de la app | `SecretScripts.applyScript` + `SecretRemoteOperation` | Escribir/borrar en cada destino, entregar a `exec`, responder, recoger buzones, `.gitignore`, leer git para buscar fugas. |
| Sondeo | sección `secrets` de `WorkspacePollCommand` | Peticiones, buzones e inventario con presencia, en el mismo `exec` del sondeo agrupado. |
| Intermediario | `SecretBroker` | Valida, cumple lo recordado, deja lo demás en «Te necesita», aprueba con Face ID, rota, revoca, reinyecta, busca fugas. |

El `argos` principal (otro trabajo) debe delegar con:

```sh
secret) shift; exec "$HOME/.config/argos/bin/argos-secret" "$@" ;;
```

## Archivos en el servidor (`~/.config/argos/secrets/`, 0700)

Aditivos y compartidos por las versiones publicadas de Mac, iPhone/iPad y (más adelante) Android.

- `req/<id>.req` (0600): petición. Líneas `clave=valor`: `v=1`, `op` (`request`|`exec`|`generate`),
  `names` (separados por espacio), `into`, `reason`, `project` (`pwd -P`), `home`, `created`,
  `cmd` (exec), `length` (generate). `<id>` = `<epoch>-<pid>-<12 hex>`.
- `req/<id>.res`: respuesta de la app (`ok`, `denied <motivo>`, `error <motivo>`); la lee `wait`.
- `run/<id>/fifo` (0600, en carpeta 0700): entrega de `exec`. La app escribe
  `ok NOMBRE OCTAL [NOMBRE OCTAL…]` o `denied <motivo>`.
- `box/<id>.val` (0600) + `box/<id>.meta`: buzón de `save`. La app lo lee, lo guarda en la
  bóveda y lo sobrescribe con ceros antes de borrarlo. Caduca (y se sobrescribe) a la hora.
- `placements.tsv`: inventario, una línea por destino:
  `v1<TAB>NOMBRE<TAB>PROYECTO<TAB>DESTINO<TAB>DESDE<TAB>DISPOSITIVO<TAB>ORIGEN` (ORIGEN = nombre
  en la bóveda). Solo nombres; nunca valores.
- `systemd/<servicio>.env` (0600): EnvironmentFile de los servicios de usuario, con un drop-in
  `~/.config/systemd/user/<servicio>.d/argos-secrets.conf` (`EnvironmentFile=-%h/…`).

Salida de la sección del sondeo: `now <epoch>`, `R<TAB>id<TAB>clave=valor`, `B<TAB>id<TAB>clave=valor`
y `P<TAB>nombre<TAB>proyecto<TAB>destino<TAB>desde<TAB>1|0|-<TAB>origen` (presencia: la variable
sigue en el archivo). Golden `secret-poll-parse`; Kotlin lo porta en `core/secrets/SecretPollParser.kt`.

## Cómo viaja el valor

Por la **entrada estándar** del comando remoto, en una sola línea donde cada byte es `\ooo`
(`SecretWire`). El script la descodifica con el `printf` integrado del shell: no hay proceso con
el valor en sus argumentos (`ps`), no pasa por el historial ni por el tmux visible, y admite
cualquier byte. Los argumentos del comando (operación, nombre, proyecto, ruta) no son secretos.
Los registros (`Log`) solo anotan la operación y su resultado.

Destinos:

- `env:RUTA`: un `awk` sustituye la línea de la clave (con o sin `export`), quita duplicados y
  conserva el resto; temporal exclusivo 0600 + `mv`, bajo cerrojo `mkdir`. Comillas:
  `NOMBRE='valor'` si se puede; si no, `NOMBRE="…"` con `\ " $ `` ` `` escapados y saltos `\n`.
  Tras escribir se informa si está en `.gitignore` y si git lo sigue.
- `file:RUTA`: el valor es el archivo entero, 0600.
- `tmux`: línea `set-environment` en un temporal 0600 de `secrets/tmp/`, `tmux source-file` y
  sobrescritura. Solo lo heredan las ventanas nuevas.
- `systemd:SERVICIO`: EnvironmentFile en la ruta fija (sin saltos de línea: systemd no los admite).
  Reiniciar el servicio queda en manos de Claude o del usuario.
- `gh`: `printf "$l" | gh secret set NOMBRE` (stdin), desde la carpeta del proyecto.
- `exec`: FIFO; el script exporta las variables solo para el hijo y hace `exec`. No toca disco.

## Modelo de amenazas

**El servidor no es de confianza.** Una petición puede venir de un prompt inyectado en Claude o
de cualquier proceso del usuario remoto. Por eso:

1. **La aprobación lo muestra todo**: servidor, proyecto, destino exacto (ruta relativa a la raíz
   del proyecto), motivo y, en `exec`, la orden. Se aprueba con Face ID / Touch ID / código.
2. **Destinos validados dos veces.** En la app (`SecretDestination`, `SecretRequestResolver`): la
   carpeta de la petición debe estar dentro de un proyecto de Argos de ese servidor; rutas
   relativas sin `..`, sin absolutas, sin `~`, sin `.git`, solo `[A-Za-z0-9._@+-]`. En el servidor
   (`confine`): `pwd -P` de la carpeta debe ser exactamente la raíz real + la ruta (ningún enlace
   en el camino), el destino no puede ser un enlace y debe ser un archivo normal o no existir
   (nada de FIFOs ni `/dev`). Lo único fuera del proyecto es el EnvironmentFile de systemd, en una
   ruta fija de `~/.config/argos/secrets/systemd/`.
3. **«Recordar» es estrecho**: cubre exactamente servidor + proyecto + nombre + destino. Se
   guarda solo en el dispositivo (UserDefaults, sin valores) y se revoca en Secretos.
   **`exec` nunca se cumple solo**: la orden la describe el servidor (el CLI la resume y un
   servidor hostil puede escribir otra cualquiera en la petición), así que atar lo recordado a
   la orden no es una barrera. Cada `exec` pide Face ID; lo recordado solo preselecciona los
   valores en la hoja de aprobación y no se guarda ninguna orden.
4. **Límite**: 30 peticiones por servidor y hora (`SecretRateLimiter`); por encima, se rechazan
   en el servidor. El CLI no admite más de 20 pendientes.
5. **Nada del servidor entra solo en la bóveda**: todo `save` (nuevo o que sustituya a otro)
   queda «pendiente de aceptar» con Face ID y, al aceptarlo, se etiqueta con su servidor y
   proyecto de origen. Hasta entonces no está en la bóveda, así que ninguna petición (de ese u
   otro servidor) puede preseleccionarlo ni recibirlo.
6. **Rotar y revocar solo actúan sobre el registro LOCAL** (`SecretDeliveryLedger`): servidor,
   raíz del proyecto, destino y nombre escrito por ESTE dispositivo. El inventario del servidor
   (`placements.tsv`) solo se muestra y sirve para ver diferencias («No lo escribió este
   dispositivo», «Falta»): un servidor hostil podría inventarse una entrada para llevarse el
   valor rotado a otro sitio. Quitar desde el inventario exige que la raíz sea un proyecto de
   Argos de ese servidor. El registro no viaja por iCloud: cada dispositivo rota lo que escribió.
7. **Bloqueo**: con la app bloqueada (AppLock en iOS) no se entrega ni se recoge nada y los avisos
   no llevan nombres.
8. **El valor nunca** entra en el contexto de Claude (el CLI no lo imprime), ni en la salida de los
   comandos de argos, ni en argumentos, ni en el tmux visible, ni en los registros, ni en
   «Copiar diagnóstico» (`SecretFingerprintRedaction` tapa por huella los valores de la bóveda).
   `SecretBrokerTests.endToEndValueNeverLeaks` lo comprueba con los scripts reales.
9. **Fugas sin enviar el valor**: de cada secreto se guardan huellas HMAC-SHA256 (clave de la
   bóveda). Para buscar en git (preparado y últimos 20 commits) y en el historial del terminal, la
   app descarga el texto y compara huellas **en el dispositivo**. También avisa si el archivo no
   está en `.gitignore` o git lo sigue.

### Límites conocidos (lo que NO protege)

- Un proceso con el mismo usuario en el servidor puede leer lo que Argos escribe (`.env`,
  `/proc/<pid>/environ` del hijo de `exec`, el FIFO si se adelanta al lector). Las aprobaciones
  son el control: el gestor evita que el valor pase por el **contexto de Claude** y por sitios
  persistentes innecesarios, no protege frente a un servidor comprometido.
- La sobrescritura con ceros de buzones y temporales no garantiza el borrado físico en SSD o
  sistemas de archivos con diario/copias.
- `gh secret set` y `tmux` dependen de sus versiones (tmux ≥ 3.0 para las comillas dobles).
- Un Llavero sincronizado no admite `SecAccessControl(.userPresence)`: la presencia la exige la app
  antes de cada uso por acción del usuario; las entregas recordadas no la piden (decisión del
  usuario al recordar).

## Android

Por ahora comparte el formato: parser del sondeo y validación de destinos en Kotlin con su golden.
La interfaz (aprobar, bóveda con Android Keystore) queda pendiente; los scripts y la skill están
en `pendingAndroidPort` de `GoldenParityTests`.
