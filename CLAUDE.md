# CLAUDE.md

Argos es una app nativa de macOS, iPhone/iPad y Android que gestiona proyectos, sesiones tmux y
agentes de Claude Code en servidores remotos por SSH. El mapa de carpetas y la arquitectura están
en `README.md`; el diseño de la 3.0, en `docs/design/argos-3.0/`, y el de los encargos, en
`docs/encargos.md`. Aquí solo va lo que no se ve en el código.

## Compilar y probar

`project.yml` (XcodeGen) es la fuente de verdad; el `.xcodeproj` es un artefacto versionado.
Ejecuta `xcodegen generate` tras editar `project.yml` y también al añadir o quitar archivos
Swift, porque el `.pbxproj` los lista y la CI falla si hay diferencias.

```bash
# Esquemas: Argos (Mac, canal GitHub), ArgosAppStore (Mac App Store) y ArgosiOS
xcodebuild -project Argos.xcodeproj -scheme Argos -configuration Debug build
xcodebuild -project Argos.xcodeproj -scheme ArgosAppStore -configuration Debug build
xcodebuild -project Argos.xcodeproj -scheme ArgosiOS -configuration Debug \
  -destination 'generic/platform=iOS Simulator' build

# Tests (Swift Testing, sin lanzar la app). ArgosiOSUITests cuelga de ArgosiOS y pide un simulador concreto.
xcodebuild -project Argos.xcodeproj -scheme Argos test
```

- **Tests de integración** contra un `sshd` temporal: receta en `README.md`. El `claude` que usan
  es simulado (`scripts/argos-fake-claude`): lo que no reproduce queda sin probar.
- **Cobertura:** la CI falla si `ArgosCore/` baja de `CORE_COVERAGE_MIN` (`ci.yml`). Ese mínimo
  nunca se baja para que pase un cambio.
- **Idioma:** el esquema `Argos` fija los tests en español porque comparan mensajes en español y la
  CI corre en inglés; los tests de inglés fuerzan su idioma ellos mismos.
- **SwiftTerm se queda en 1.18.x:** 1.19+ añade un plugin que `xcodebuild` rechaza y 1.99+ exige
  tools 6.2. Citadel, en 0.12.x: es menor que 1.0 y un salto de minor puede romper el PTY.

### La CI compila con Xcode 16.4

La CI y el release usan Swift 6.1 y los SDK de macOS 15 e iOS 18 aunque en local haya un Xcode más
nuevo, así que algo puede compilar aquí y fallar allá:

- No uses sintaxis ni API de Swift 6.2+ (p. ej. `nonisolated(nonsending)`). Si un API nuevo es
  imprescindible, `#if compiler(>=6.2)` con alternativa para 6.1.
- Parte los `body` de SwiftUI en propiedades y funciones pequeñas y da tipo explícito a cierres y
  `Binding`: ese compilador abandona las expresiones que tardan en comprobarse.
- En `String(localized:)` interpola solo `String` o números; convierte `Error`, `Substring` y
  `Character` con `String(…)`.

## Límites entre módulos

- `ArgosCore/` (núcleo de Mac e iPhone/iPad) no importa AppKit, SwiftUI, SwiftTerm ni Sparkle, ni
  usa API solo de macOS sin `#if os(macOS)`. `ArgosUI/` no importa AppKit ni UIKit.
- Son fuentes compartidas por los targets, no un módulo Swift: no hace falta `public`.
- `Widgets/Shared/` no puede depender del resto del núcleo: lo compila también la extensión.
- `Argos` y `ArgosAppStore` tienen las mismas funciones; `#if APPSTORE` solo elige el mecanismo.
  Única excepción: iCloud, porque la variante GitHub no tiene perfil de aprovisionamiento.
- En el Mac, `ArgosAppModel` es el dueño único del estado y la ventana solo lo observa: cerrarla no
  cierra la app.
- La lógica pura va separada de red y UI, y cubierta por tests.

## Conexión y sondeo

- No añadas sondeos sueltos: engánchalos a `WorkspacePoller`/`WorkspacePollCommand`, que agrupa
  todo en un solo `exec` por servidor.
- Los canales cortos pasan por `ChannelGate`; los sondeos van con prioridad de fondo y respetan
  `ConnectionHealth`. Cada comando lleva plazo.
- Credenciales o host key rechazadas bloquean los reintentos. Una acción del usuario que reintenta
  debe levantar el bloqueo con `resetConnectionHealth`.
- iOS mata el SSH en segundo plano: el terminal hace detach/reattach y los agentes son persistentes
  (corren en el servidor y la app se engancha a su log). No hay push; los avisos son locales.

## Datos y scripts del servidor

`~/.config/argos/` y los hooks de `~/.claude/settings.json` los comparten versiones publicadas de
las tres apps. Por eso:

- Los cambios son aditivos: claves y marcadores nuevos que las versiones viejas ignoren. Conserva
  las claves desconocidas y no escribas un formato más nuevo del que entiendes.
- Se escribe con cerrojo y comprobación de huella (`HomeFileScripts`).
- Los scripts funcionan bajo `/bin/sh` (dash), sin depender del locale (`tmux -u`) y con plazo.
- Lo que viene del servidor no es de fiar: valida todo, confina las rutas a la carpeta del
  proyecto, sanea los nombres y no ejecutes hooks de git.
- Las peticiones de Claude a Argos (`ArgosCore/Requests/`) nunca actúan sin que el usuario acepte.
  Un tipo nuevo: caso en `ArgosRequest.Action`, campos en el script, parser, `perform` y textos.

### Android

Es un cliente ligero: las funciones nuevas se hacen en Mac e iPhone/iPad y no se portan; sus
goldens van a `GoldenParityTests.pendingAndroidPort`. Si cambia un script o formato que Android ya
usa, se cambian Swift y Kotlin a la vez: ejecuta `scripts/regenerate-swift-goldens.sh`, haz commit
de los goldens y ajusta Kotlin. Comandos y alcance en `android/README.md`.

## Seguridad: garantías que no se pierden

Cualquier cambio en estas zonas conserva la garantía y sus tests.

- **Claves y contraseñas:** passphrase en Keychain, nunca en código ni en el modelo persistido.
  Bajo sandbox no se lee `~/.ssh` por ruta: el usuario concede el archivo o la carpeta. El token de
  Claude y los encargos viajan por stdin, nunca en la línea de comandos (`ps`). Las subidas a
  `/tmp` usan `RemoteUpload`.
- **Host key TOFU:** la primera conexión guarda la huella y un cambio posterior aborta. Ni iCloud ni
  un QR pueden cambiar la de un servidor conocido. Por iCloud nunca viajan secretos.
- **Agentes:** arrancan en `bypassPermissions` por defecto; con root o con un modo guardado que no
  se reconoce, preguntan. Parar un agente nunca mata un PID sin comprobar antes su línea de comandos.
- **Atajos de Siri:** confirman servidor, proyecto y modo si el agente actúa sin preguntar, releen el
  modo justo antes de enviar, exigen el dispositivo desbloqueado y respetan `AppLockPolicy`.
- **Puntos de restauración:** desactivados por defecto y en un almacén aparte, nada en `refs/`.
  Restaurar hace una copia previa y no pisa ni borra nada que no esté en ella (hash justo antes de
  cada escritura), no toca archivos ignorados y se niega ante carpetas, repos anidados o enlaces.
- **Bóveda (`ArgosCore/Vault/`):** ningún valor sale por stdout, stderr ni argumentos; la salida de
  lo que se ejecuta vuelve tachada; se respetan alcance y aprobación, y cada uso queda en
  `audit.log`. Al servidor solo llegan, por stdin, claves de trabajo con caducidad. Límite conocido:
  un agente con shell puede saltarse los hooks a propósito; la defensa real es el alcance, la
  aprobación y la auditoría.
- **Diagnóstico y logs:** «Copiar diagnóstico» redacta siempre claves, tokens y contraseñas y, por
  defecto, servidores, usuarios e IPs. El Doctor es de solo lectura. En `Log`, el texto que viene
  del servidor se registra como privado.

## Convenciones

- **Concurrencia:** `@MainActor` por defecto; el `SSHClient` (no `Sendable`) solo se toca dentro del
  `actor SSHService`, que se usa a través de `protocol SSHServicing`.
- **Errores:** enums `LocalizedError` con mensajes accionables, presentados con `Error.userMessage`.
  Ninguno se traga sin registrarlo.
- **Textos:** el español es el idioma de origen y el inglés la traducción. Todo texto visible pasa
  por el catálogo, en una sola frase con marcadores, nunca concatenada. Para añadir uno: escríbelo
  en español, `scripts/localization.sh extract`, tradúcelo en `Localization/Localizable.xcstrings`
  (estado `translated`) y `scripts/localization.sh check`.
- **No se traduce** lo que viaja al servidor o se persiste: scripts, marcadores `ARGOS_*`, prompts,
  identificadores guardados («General», «Sesiones sueltas») ni logs. Lo que se queda en español a
  propósito va en `ArgosTests/LocalizationWhitelist.swift`; que siga corta.
- **Commits:** Conventional Commits. `CHANGELOG.md` (`[Unreleased]`) se escribe para el usuario de
  la app, porque de ahí salen las notas de release.
