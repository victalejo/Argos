# Argos en la Mac App Store

Hay **dos variantes** de la app de Mac, generadas desde la plantilla `ArgosMac` de
`project.yml`:

| Target          | Canal                         | Actualizaciones | `~/.ssh`                               | Abrir Terminal con Claude Code                      |
|-----------------|-------------------------------|-----------------|----------------------------------------|-----------------------------------------------------|
| `Argos`         | GitHub (DMG + Sparkle)        | Sparkle         | excepción temporal de sandbox          | Apple Events (excepción temporal)                   |
| `ArgosAppStore` | Mac App Store (flag `APPSTORE`) | App Store     | el usuario concede la carpeta una vez | script de usuario + `NSUserAppleScriptTask`         |

Las dos hacen lo mismo; la de App Store no usa ninguna excepción temporal
(Ajustes → Permisos muestra y revoca lo concedido) y además sincroniza servidores y
huellas con iPhone/iPad por iCloud clave-valor (capacidad ICLOUD del App ID; si se
regeneran los perfiles, deben incluir `com.apple.developer.ubiquity-kvstore-identifier`).

## Subir un build

```bash
scripts/appstore/upload-mac.sh
```

Archiva `ArgosAppStore`, comprueba que no lleva Sparkle ni excepciones temporales y
lo sube a App Store Connect (aparece en TestFlight tras procesarse). La versión sale
de `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` en `project.yml` (comunes a todos
los targets): **sube `CURRENT_PROJECT_VERSION` antes de cada subida**.

Al terminar, `upload-ios.sh` y `upload-mac.sh` llaman a `distribute-beta.rb`, que reparte el
build a los probadores externos: espera a que se procese (hasta 40 min), le pone «Qué probar»
con la sección de la versión en `CHANGELOG.md`, lo añade al grupo externo «Probadores» y lo
envía a la revisión beta de Apple (una vez por versión; con la versión ya aprobada, llega
enseguida). Los grupos externos solo reciben los builds que se les añaden: sin esto se
quedaban atrás. `ARGOS_SKIP_BETA=1` lo salta; `ASC_BETA_GROUP` cambia el grupo. A mano:
`ruby scripts/appstore/distribute-beta.rb IOS|MAC_OS [build]`.

## Firma (team Impulse Vibes S.A.S., `L6WGLNT9XZ`)

Se sube desde **un único Mac** (el original se vendió el 2026-11-30 y se revocaron su clave
de API `576N2X283X` y sus certificados `PJ8AR2TRWA`, `22MD2PXSD9` y `4U8A5LWQSK`). Clave de
API `2UBA4WQ5B5` (rol Admin) en `~/.appstoreconnect/private_keys/`. Si se cambia de Mac:
nueva clave de API, certificados nuevos y regenerar los perfiles del equipo con ellos
(conservando nombre, bundle y dispositivos), y después revocar los del Mac anterior.

`ExportOptions.plist` usa firma **manual** con material del llavero de sesión:

- **Apple Distribution: Impulse Vibes S A S** (`78SYB4BBG8`, creado por la API el
  2026-11-30, caduca 2027-11-30): firma la app.
- **3rd Party Mac Developer Installer: Impulse Vibes S A S** (`888RH62FXH`, mismas
  fechas): firma el `.pkg`.
- Perfil **Argos Mac App Store** (`MAC_APP_STORE`, id `F49TU8Z52C`, regenerado el 2026-12-18; bundle id `YH7WZ4KP29`) en
  `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`. Caduca con el
  certificado de distribución (2027-11-30): regénéralo por la API entonces.

App en App Store Connect: id `6831410935`.

## iPhone/iPad (target `ArgosiOS`)

```bash
scripts/appstore/upload-ios.sh
```

Archiva con firma automática y exporta con `ExportOptions-iOS.plist`: certificado
**Apple Distribution** y perfiles **Argos iOS App Store** (`IOS_APP_STORE`, id
`TAAZ2UJ22X`, regenerado por la API el 2026-12-18) y **Argos Widgets App Store** (id
`SKZXCZB425`, del 2026-12-08); caducan con el certificado. El grupo interno de TestFlight
«Equipo» recibe todos los builds.

La app y los widgets comparten el App Group `group.com.iaportafolio.argos` (registrado el
2026-12-08 y asignado a los dos App IDs en el portal; la API no permite asignarlo). Cambiar
las capacidades de un App ID invalida sus perfiles: regenéralos después (el App ID
`com.iaportafolio.argos` lo comparten los perfiles de iOS y del Mac: los dos). La firma
automática del archive necesita una cuenta con sesión en Xcode (Ajustes → Cuentas); sin
ella falla con «Authentication failed» y hay que archivar con firma manual de
distribución para `ArgosiOS` y `ArgosWidgets`.

**Enlaces universales** (avisos de la oficina, fase 6e): el App ID `com.iaportafolio.argos`
tiene la capacidad **Associated Domains** (activada por la API el 2026-12-18, con
`POST /v1/bundleIdCapabilities` y `capabilityType: ASSOCIATED_DOMAINS`) y la app de iOS
declara `applinks:argos.victalejo.dev` en `project.yml`. El dominio sirve
`/.well-known/apple-app-site-association` desde `web/links/` (ver su README). Para
regenerar un perfil por la API: leer sus certificados (`GET /v1/profiles/<id>?include=certificates`),
borrarlo y crearlo con el mismo nombre, tipo, bundle id y certificados; las opciones de
exportación lo buscan por nombre. Después, instala el `.mobileprovision`/`.provisionprofile`
nuevo en `~/Library/Developer/Xcode/UserData/Provisioning Profiles/` y aparta la copia vieja
con el mismo nombre.

Prueba de extremo a extremo contra la cuenta de demostración (ver
`ArgosiOSUITests/DemoServerFlowTests.swift`):

```bash
TEST_RUNNER_ARGOS_DEMO_HOST=190.102.110.8 TEST_RUNNER_ARGOS_DEMO_PORT=2222 \
TEST_RUNNER_ARGOS_DEMO_PASSWORD=… \
xcodebuild test -project Argos.xcodeproj -scheme ArgosiOS \
  -destination 'platform=iOS Simulator,name=<simulador>'
```

## Ficha y capturas

- `ruby scripts/appstore/push-listing.rb`: textos, categorías, precio y notas de revisión
  desde `listing-es-MX.json`.
- `ruby scripts/appstore/push-screenshots.rb`: sube `screenshots/mac/*.png` (2560×1600,
  sin transparencia) al set `APP_DESKTOP`, reemplazando las anteriores.

Las capturas se hacen con una copia de Argos con otro bundle id (para no tocar los
servidores reales) conectada a la cuenta de demostración `argos-demo` de
`190.102.110.8:2222`, la misma que usa App Review (contraseña solo en App Store Connect).
