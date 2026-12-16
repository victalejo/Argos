# Argos para Android

App nativa **Kotlin + Jetpack Compose** de Argos (gestor de sesiones tmux remotas vía
SSH). Vive en este monorepo para compartir con Apple los scripts del servidor y usar
los tests de `ArgosTests/` (Swift) como **especificación de paridad**.

## Compilar / probar

Requisitos: JDK 17 y Android SDK con `platforms;android-37.0` (`local.properties` →
`sdk.dir`, o la variable `ANDROID_HOME`).

```bash
cd android
./gradlew :core:test                            # núcleo puro (JVM, rápido)
./gradlew :app:assembleDebug :app:lintDebug     # APK de debug + lint (avisos = error)
adb install app/build/outputs/apk/debug/app-debug.apk
```

La CI (`.github/workflows/android.yml`) corre lo mismo cuando cambia `android/**`, más los tests de
`app` y un `bundleRelease` sin firmar (R8 + comprobación `checkReleaseR8Keeps`).

**Dónde se compila:** Gradle (JDK 17 + SDK de Android) se ejecuta en un servidor de compilación,
nunca en el Mac del autor; los comandos de arriba valen igual en cualquier máquina con JDK y SDK.
Los goldens (más abajo) se regeneran en el Mac, que es donde corre el Swift, y se comprueban con
`./gradlew :core:test` en el servidor.

## Módulos

| Módulo | Qué es | Regla |
|---|---|---|
| `core` | Kotlin/JVM puro, port de `ArgosCore` | **Sin dependencias de Android** (como `ArgosCore/` sin AppKit) |
| `ssh` | Kotlin/JVM puro: `SshjConnector`/`SshjSSHService` (sshj), TOFU, `JsonHostKeyTrustStore` | Sin Android; MINA SSHD solo en `testFixtures` |
| `app` | Compose, navegación, servicios, notificaciones | — |

Paquetes de `core`: raíz (`Server`, `SSHServicing`, `ShellQuoting`, `FuzzyMatcher`, y las reglas de
conexión: `ConnectionHealth`, `ConnectionAdmission`, `ConnectionPriority`, `RemoteTimeout`,
`NotificationRoute`, `TerminalAttachment`…),
`tmux` (sesiones, ventanas, comandos y parsers), `projects` (`projects.json` del servidor),
`homefile` (escritura de archivos privados del servidor con cerrojo y huella), `agent` (stream-json,
reducer, lanzador persistente, hibernación, guardia de memoria, inventario), `status` (actividad de
claude y hooks), `usage` (límites de uso de Claude y su statusline), `files`, `git` (panel «Cambios» y resumen de la lista: git corre en el servidor),
`github` (PR, CI y clonado con el `gh` del servidor), `ports`, `monitor`, `doctor` (Doctor del
servidor y redacción del diagnóstico), `vault` (bóveda de secretos: cripto compatible con `openssl`,
script `argos-secret` como recurso, hooks y `VaultClient`) y `keys` (Ed25519/OpenSSH con BouncyCastle, QR `ServerTransfer`).
Los datos del dispositivo (DataStore + Keystore, `ServiceHub`, `ServerImporter`) viven en `app/data`.

**Paridad byte a byte:** comandos, scripts y JSON se fijan contra salidas generadas por el
código Swift real (`core/src/test/resources/swift-golden/`, golden de `projects.json`,
vectores de claves/QR del Mac). No se editan a mano: `scripts/regenerate-swift-goldens.sh` (en el
Mac) los reescribe con el Swift real y la CI de Apple falla si quedan desfasados. Si cambias un
script o formato en Swift, regenera los goldens, commitéalos y ajusta Kotlin hasta que
`./gradlew :core:test` pase: Mac, iPhone y Android comparten servidor y versiones publicadas.
## Alcance: cliente ligero

Android cubre terminal, archivos, cambios (git/GitHub), agentes persistentes, puertos, Doctor,
monitor de recursos, límites de uso y bóveda. **No se le portan funciones nuevas**: encargos y su
revisión, tareas programadas, presupuestos, índice de uso, memoria de proyecto, contexto al
arrancar Claude, peticiones de Claude a Argos (`argos`), procesos huérfanos y la interfaz de los
puntos de restauración (`core/git/CheckpointCommands` ya existe, sin pantalla) se quedan en Mac e
iPhone/iPad. Sus goldens figuran en `GoldenParityTests.pendingAndroidPort`.

Lo que sí se mantiene: compila, pasa su CI y **no rompe nada en el servidor**. Si un script o
formato compartido cambia en Swift, se ajusta Kotlin igual que siempre, y los cambios siguen
siendo aditivos.

Los `claude` simulados de los tests (`AgentShellHarness` en `core` y `scripts/argos-fake-claude` en Swift) responden
al `interrupt` como el CLI real: mantén ambos alineados.

## Módulo `ssh`

- La app llama a `SshjConnector.installSecurityProvider()` al arrancar (`Application.onCreate`):
  Android trae un "BC" recortado y sshj necesita el BouncyCastle completo (X25519, Ed25519…).
- Reglas R8: `ssh/consumer-rules.pro`, empaquetadas en el jar como
  `META-INF/proguard/argos-ssh.pro` (R8 las aplica solo al minificar la app).
- Logs de sshj: `slf4j-nop` (sin logback ni ruido en Android).
- `./gradlew :ssh:test` levanta un servidor SSH real embebido (Apache MINA SSHD) que ejecuta
  los comandos con `/bin/sh -c` y tmux de verdad, aislado (`HOME` y `TMUX_TMPDIR` temporales).
  **Necesita tmux instalado** (`brew install tmux` / `apt-get install -y tmux`).

### Servidor de desarrollo (teléfono físico)

```bash
./gradlew :ssh:devServer          # 127.0.0.1:2222, usuario argos / contraseña argos-dev
adb reverse tcp:2222 tcp:2222     # el teléfono llega a 127.0.0.1:2222
```

Imprime la huella de host (persistente en `ssh/build/dev/host_key`) y deja una clave Ed25519
de cliente de prueba en `ssh/build/dev/argos_dev_ed25519`. `HOME` y tmux van aislados en
`ssh/build/dev/` (no toca tus sesiones reales). Ctrl+C lo detiene.

### QR de prueba sin Mac (importar servidor)

```bash
./gradlew :ssh:devTransferLink              # enlace válido 5 min (-Pcaducado: ya caducado)
```

Hace lo mismo que «Enviar al iPhone…» del Mac para el `devServer`: crea una clave Ed25519 nueva,
la autoriza en `ssh/build/dev/home/.ssh/authorized_keys` (el servidor embebido relee ese archivo en
cada intento, como OpenSSH, así que vale con el `devServer` ya en marcha) y escribe
`ssh/build/dev/transfer-link.txt` (enlace `argos://add-server?d=…` con la huella real del host y
`127.0.0.1:2222`) y `ssh/build/dev/transfer-qr.png` (ábrelo en la pantalla y escanéalo). Deep link:

```bash
adb shell "am start -W -a android.intent.action.VIEW -d '$(cat ssh/build/dev/transfer-link.txt)' com.iaportafolio.argos"
```

## Importar desde el Mac (`ui/importer/`)

Servidores → «Importar desde el Mac (QR)»: escáner con **CameraX + ZXing core** (solo QR, sin ML
Kit ni servicios de Google ni red), enlace pegado o deep link `argos://add-server` (abre la
confirmación; **nunca importa sin que el usuario la acepte**). El permiso `CAMERA` se pide en el
momento; la cámara es opcional (`uses-feature required="false"`) y se libera al salir. La
confirmación replica la de iOS (huella, duplicado, conflicto de identidad bloqueante).
`ServerImporter` guarda la clave cifrada con el Keystore, la huella del QR si el endpoint no tenía
ninguna y deshace lo escrito si falla algún paso. El enlace con la semilla no se guarda en el
estado de navegación ni en logs.

## Segundo plano (`background/`)

**Avisos** (`AgentNotifier`, como `AgentNotifier.swift`): sin push ni servidores intermedios. Se
revisan los servidores apuntados: los de agentes persistentes (al crear o abrir uno; se lee
`PersistentAgentScript.snapshots()`) y aquellos donde se vio Claude Code en una ventana tmux (se lee el
estado de los paneles y se avisa de lo que entró en «terminó» / «espera tu respuesta»). Corre con
WorkManager cada 15 min (con red) en un único trabajo junto con las vigilancias de CI; si la app ya tiene
abierta la conexión del servidor la reutiliza, y si no abre una nueva que siempre cierra. En segundo plano
**nunca se confía en una huella nueva**: un endpoint sin huella guardada se salta hasta conectar desde la
app. Con la app a la vista: al volver se revisan todos los agentes y después, cada minuto, solo los
servidores con conexión abierta (sin abrir conexiones nuevas).

**Claude en tmux con la app a la vista** (`ClaudeActivityMonitor`, como `ServerHub.startActivityPolling`):
cada 5 s, con un solo comando por servidor y SOLO sobre conexiones ya abiertas, alimenta las insignias de
la lista y de las pestañas y avisa de las transiciones, salvo de la ventana que se está mirando. El primer
sondeo de cada conexión no avisa y actualiza los hooks antiguos (`upgradeClaudeHooksIfOutdated`). La última
lectura se guarda (`ClaudeWatchStore`): es la referencia del worker, y al volver se adopta lo que el worker
ya avisó. Tocar el aviso abre el proyecto en su pestaña Terminal (o la sesión suelta) en esa ventana.

**Red local (Android 17):** `ACCESS_LOCAL_NETWORK` (grupo «Dispositivos cercanos») se pide al abrir un
servidor con IP privada, `.local` o un nombre que resuelve a la LAN (`LocalNetworkHosts` /
`LocalNetworkGate`, puros). Sin el permiso, `ServiceHub` falla al momento con un mensaje propio y el
worker salta el servidor sin darlo por caído.

**Estado que persiste** (`SharedPreferences` `agent_watch`): servidores apuntados y bytes vistos de cada
agente, servidores con Claude y su última lectura, vigilancias de CI (`CIWatchStore`) y la última
comprobación en segundo plano (`BackgroundDiagnosticsStore`, Ajustes → Avisos y segundo plano →
Diagnóstico, con el bucket de App Standby y la optimización de batería).

**Servicio en primer plano** (`TerminalKeepAliveService`, `specialUse`): mantiene el proceso mientras haya
terminales adjuntos **o túneles de puertos** abiertos; la conexión sigue en los `TerminalViewModel` y los
túneles en el `ServiceHub`. No hace trabajo periódico propio (los avisos van por WorkManager): solo relee
cada minuto cuántos túneles siguen abiertos para pararse con el último. Se arranca con la app en primer
plano al adjuntar el primer terminal o abrir el primer túnel; si el sistema no lo deja, el terminal vuelve a
hacer detach/reattach. Los terminales se pueden desactivar en Ajustes → Avisos y segundo plano.

**Conexiones** (`ServiceHub`): una por servidor. Al volver a primer plano (tras ≥5 s) y al cambiar la red
por defecto se sondean con `probeConnection` (4 s): la que no responde se suelta y sus terminales se
reenganchan solos con una nueva. Oculta ≥60 s sin servicio ni túneles, se cierran todas. Las reglas
son las de Swift: `ChannelGate` (tope de canales cortos, adaptativo y con turnos de usuario y de fondo),
`ConnectionHealth` (credenciales o host key rechazadas no se reintentan en segundo plano; tras un fallo
de red el fondo espera 1, 2, 4… 60 s), plazo por comando (`SshCommandTimeoutException`; más largo para
clonar, commit, push/pull, worktrees e instalar tmux) y errores de sshj/red explicados en español.
Abrir un canal que se cancela se desacopla y se cierra, para no dejar canales huérfanos.

**Limitación conocida:** a propósito no se usa WifiLock ni WakeLock. El servicio protege al proceso
de que lo maten, no al móvil de dormirse: en Doze el sistema puede cortar la red y parar la CPU, así
que la conexión puede caer y los `delay` retrasarse. Al despertar, o al volver a la app, el
reintento con backoff reengancha (tmux conserva la sesión); si los intentos se agotan en segundo
plano, el servicio se para y se reengancha al volver. Los avisos dependen de cuándo deje correr el
sistema el trabajo periódico: 15 min es un mínimo, no una garantía.

**Permisos del manifiesto:** `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_LOCAL_NETWORK`,
`FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_SPECIAL_USE`, `POST_NOTIFICATIONS` y `CAMERA` (opcional,
solo para el QR). «Compartir» a Argos (`SEND`/`SEND_MULTIPLE`, solo `content://`) no pide permisos (como adjuntar), y
«Abrir con…» de una hoja de cálculo usa un `FileProvider` propio (`PreviewFileProvider`, copias temporales).

**Google Play:** `FOREGROUND_SERVICE_SPECIAL_USE` exige declarar el servicio en Play Console
(Contenido de la app → Permisos de servicios en primer plano) con justificación y un vídeo. La
descripción está en la `property` del manifiesto. La revisión de `specialUse` es manual y puede
rechazarse: si ocurre, se puede retirar el servicio y los avisos siguen por WorkManager.

### Probar por adb (teléfono físico)

```bash
adb shell dumpsys jobscheduler | grep 'JOB .*iaportafolio'   # id: número tras u0aNNN/ (WorkManager no adelanta un periódico antes de su hora)
adb shell cmd jobscheduler run -f -n androidx.work.systemjobscheduler com.iaportafolio.argos <id>  # dispara la comprobación
adb shell dumpsys activity services com.iaportafolio.argos         # ¿servicio en marcha? isForeground
adb logcat -s Argos.agent Argos.terminal                           # fallos, sin secretos ni contenido
adb shell dumpsys deviceidle force-idle                            # simula Doze (`unforce` para salir)
```

## Publicación (Google Play)

Cuenta de organización **Impulse Vibes**, `applicationId` `com.iaportafolio.argos`. Pasos en Play
Console, en orden: [`play/checklist.md`](play/checklist.md). Formularios: [`play/data-safety.md`](play/data-safety.md),
[`play/foreground-service.md`](play/foreground-service.md) (con guion del vídeo),
[`play/review-notes.md`](play/review-notes.md), [`play/content-rating.md`](play/content-rating.md).

### Versión

`android/gradle.properties`: `ARGOS_VERSION_NAME` (lo que ve el usuario, p. ej. `1.0.0`) y
`ARGOS_VERSION_CODE` (entero). **Antes de cada subida a Play sube `ARGOS_VERSION_CODE`** (Play
rechaza un código repetido o menor). El tag de la CI debe ser `android-v<ARGOS_VERSION_NAME>`.

### Firma

`signingConfigs.release` lee cuatro valores, primero como propiedad de Gradle (`-P…` o
`~/.gradle/gradle.properties`, **nunca** el `gradle.properties` del repo) y si no, como variable de
entorno: `ARGOS_UPLOAD_STORE_FILE` (ruta al `.jks`; relativa a `android/`), `ARGOS_UPLOAD_STORE_PASSWORD`,
`ARGOS_UPLOAD_KEY_ALIAS`, `ARGOS_UPLOAD_KEY_PASSWORD`.

- **Ninguno definido:** el release se construye SIN firmar (CI de PR) y `assembleRelease`/`bundleRelease`
  lo avisan. Con `ARGOS_REQUIRE_SIGNING=true` (la CI de publicación) falla.
- **Algunos sí y otros no**, o el `.jks` no existe: la build falla (casi seguro un error de configuración).
- Es la clave de **subida**: con Play App Signing, Google firma lo que llega a los usuarios. `.gitignore`
  ignora `*.jks`, `*.keystore` y `play-service-account*.json`.

Firmar en local (las contraseñas en `~/.gradle/gradle.properties`, fuera del repo):

```properties
# ~/.gradle/gradle.properties
ARGOS_UPLOAD_STORE_FILE=/Users/<tú>/claves/argos-upload.jks
ARGOS_UPLOAD_STORE_PASSWORD=…
ARGOS_UPLOAD_KEY_ALIAS=argos-upload
ARGOS_UPLOAD_KEY_PASSWORD=…
```

```bash
./gradlew :app:bundleRelease -PARGOS_REQUIRE_SIGNING=true   # app/build/outputs/bundle/release/app-release.aab
```

### R8

Release con `isMinifyEnabled` + `isShrinkResources`. Reglas: las de cada librería (kotlinx.serialization,
WorkManager, CameraX, Navigation, Compose y AboutLibraries traen las suyas), `ssh/consumer-rules.pro`
(sshj, BouncyCastle, slf4j) y `app/proguard-rules.pro`. Termux no usa reflexión y su JNI
(`libtermux.so`) se excluye del APK. `checkReleaseR8Keeps` (corre tras `assembleRelease`/`bundleRelease`)
falla si R8 renombra o elimina lo que se carga por nombre (proveedor BouncyCastle, `AgentCheckWorker`,
el servicio, componentes del manifiesto, sshj, binding de slf4j).

### Licencias y «Acerca de»

Ajustes (engranaje de Servidores) → «Acerca de» / «Licencias de código abierto». La lista la genera
en cada build el plugin de AboutLibraries (`com.mikepenz.aboutlibraries.plugin.android`, variante
Android del plugin `com.mikepenz.aboutlibraries.plugin`) con las dependencias del release:

- `strictMode = FAIL`: una dependencia con una licencia no permitida rompe la build. Permitidas:
  Apache 2.0, MIT, BSD, EPL y la de Bouncy Castle.
- Modo offline: los textos de licencia van en `app/config/licenses/` (el plugin no los descarga).
- Termux llega de JitPack con licencia «Other»: se excluye lo detectado y se define a mano en
  `app/config/libraries/termux-*.json` (Apache 2.0). **Si subes `termux` en el catálogo, actualiza
  ahí `artifactVersion`.**
- La fuente del terminal (JetBrains Mono 2.304, OFL 1.1) va empaquetada en `app/src/main/res/font/`
  — la mono del sistema varía por fabricante y en varios no es una fuente de terminal — y se
  define a mano en `app/config/libraries/jetbrains-mono.json` con su texto en
  `app/config/licenses/OFL-1.1.json` (OFL-1.1 solo está permitida para ella).
- `OpenSourceLicensesTest` comprueba Termux, las dependencias clave y que cada licencia tenga texto.
- Los enlaces (política de privacidad, repositorio, webs de librerías) se abren solo tras confirmar la
  URL (`ProvideConfirmedLinks` + `SafeLinkPolicy`, lo mismo que los enlaces de un Markdown).

### Ficha (Gradle Play Publisher)

`app/src/main/play/`: `default-language.txt` (`es-419`), `listings/{es-419,es-ES,en-US}/` (título ≤30,
descripción breve ≤80, completa ≤4000), `release-notes/es-419/internal.txt` (≤500) y
`contact-website.txt` y `contact-email.txt` (alejo@iaportafolio.com).
`PlayListingTest` valida longitudes y que la ficha no prometa funciones solo de Apple. La ficha
describe SOLO lo que existe en Android: si quitas o añades una función, actualízala.

Configuración en `app/build.gradle.kts` → `play {}`: pista `internal`, `releaseStatus = DRAFT`,
`defaultToAppBundles = true`, credenciales de `ARGOS_PLAY_SERVICE_ACCOUNT` (**ruta** al JSON de la
cuenta de servicio). El primer AAB se sube a mano en Play Console (la API no crea apps).

```bash
ARGOS_PLAY_SERVICE_ACCOUNT=~/claves/play-service-account-argos.json ./gradlew :app:publishReleaseBundle  # borrador interno
ARGOS_PLAY_SERVICE_ACCOUNT=… ./gradlew :app:publishListing                                               # solo textos
```

### CI de publicación (`.github/workflows/android-release.yml`)

Se lanza con un tag `android-v*` (debe coincidir con `ARGOS_VERSION_NAME`) o a mano. Antes de tocar
la clave pasa el mismo gate que `android.yml` (tests de `core`, `ssh` y `app`, y lint). Después decodifica
la clave, construye el `bundleRelease` firmado, verifica la firma, sube el AAB y el
`mapping.txt` como artefacto `argos-android-aab` y, **solo si existe** `ARGOS_PLAY_SERVICE_ACCOUNT`,
ejecuta `publishReleaseBundle` (borrador en la pista interna). Token con `contents: read`.

Con un tag, también construye el APK firmado, comprueba que su certificado es el de los APK ya
publicados (`ARGOS_APK_CERT_SHA256`: si no, Android no deja instalar encima y la build falla) y un
segundo job, el único con `contents: write` y sin acceso a la clave, crea un **GitHub Release en
borrador** `Argos Android <versión>` con `Argos-Android-<versión>.apk`. Completa las novedades y
publícalo **sin marcarlo como «Latest»**: el Mac busca sus actualizaciones en
`releases/latest/download/appcast.xml` (Sparkle) y un release de Android ahí las rompería.

```bash
gh release edit android-v1.3.0 --notes-file notas.md --draft=false --latest=false
gh api repos/victalejo/Argos/releases/latest --jq .tag_name   # debe seguir siendo un v* del Mac
```

| Secreto de GitHub Actions | Contenido |
|---|---|
| `ARGOS_UPLOAD_KEYSTORE_BASE64` | El `.jks` en base64 (`base64 -i argos-upload.jks \| pbcopy`) |
| `ARGOS_UPLOAD_STORE_PASSWORD` | Contraseña del almacén |
| `ARGOS_UPLOAD_KEY_ALIAS` | Alias de la clave |
| `ARGOS_UPLOAD_KEY_PASSWORD` | Contraseña de la clave |
| `ARGOS_PLAY_SERVICE_ACCOUNT` | *(opcional)* contenido del JSON de la cuenta de servicio (permisos mínimos: ver `play/checklist.md`) |

```bash
# subir ARGOS_VERSION_CODE (y ARGOS_VERSION_NAME) en gradle.properties, commit, y:
git tag android-v1.0.0 && git push origin android-v1.0.0
```

## Pila

| Apple | Android |
|---|---|
| Citadel | sshj (SSH, PTY, exec, SFTP) |
| SwiftTerm | Termux `terminal-emulator` + `terminal-view` |
| Keychain | Android Keystore + almacenamiento cifrado |
| `servers.json` | DataStore + kotlinx.serialization (mismo JSON) |
| TOFU | misma lógica (huella SHA256) |
| iCloud | QR de `ServerTransfer` (`argos://add-server`) desde el Mac |
| BGAppRefreshTask | foreground service `specialUse` (SSH vivo) + WorkManager |

## Fases

| Fase | Alcance | Estado |
|---|---|---|
| 0 | Esqueleto Gradle, `core` + `app`, CI, icono | ✅ |
| 1 | Núcleo puro: portar la lógica de `ArgosCore` con sus tests | ✅ |
| 2 | SSH + servidores: sshj, TOFU, contraseña/clave importada, CRUD de sesiones tmux | ✅ (probado en teléfono real) |
| 3 | Terminal en vivo: PTY + `tmux attach`, fila de teclas, reattach | ✅ (probado en teléfono real) |
| 4 | Proyectos + navegador de archivos SFTP | ✅ (probado en teléfono real) |
| 5 | Agentes persistentes (stream-json, permisos, login guiado) | ✅ (probado en teléfono real con claude simulado) |
| 6 | Segundo plano y avisos («terminó / espera tu permiso») | ✅ (probado en teléfono real) |
| 7 | QR desde el Mac (`ServerTransfer`): escáner, enlace pegado, deep link | ✅ (probado en teléfono real; cámara real sin probar con el Mac) |
| 8 | Publicación en Google Play (cuenta de organización **Impulse Vibes**): firma, versión, licencias y «Acerca de», ficha (GPP), documentos de Play Console y CI de publicación | ✅ prueba interna publicada en Play (IA Portafolio); producción 1.0.0 enviada a revisión de Google (2026-11-08) |

MVP = fases 0–3.

Desde la fase 8 el trabajo es de **paridad con Swift** (los tests y goldens de `ArgosTests/` son la
especificación): reglas de conexión prudentes, `projects.json` compartido sin pérdidas, agentes
persistentes al día (reposo, guardia de memoria, «Agentes en este servidor», «Detener el turno»),
indicador y avisos de Claude en tmux, adjuntar y compartir al terminal, visores de HTML, PDF y hojas
de cálculo, monitor de recursos, paneles de tmux, «Enviar comando», búsqueda de proyectos, Doctor y
«Copiar diagnóstico», y sesiones con acentos (`tmux -u`). Falta portar los puntos de restauración.
