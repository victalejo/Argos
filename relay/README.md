# Relay de avisos push de Argos (opcional)

Argos no tiene servidor propio: solo habla con TUS servidores por SSH. Los avisos «terminó /
espera tu permiso» son por defecto notificaciones locales, que iOS retrasa. Este relay es la
**única excepción, opcional y desactivada por defecto**: un Worker de Cloudflare **tuyo** que
recibe un POST del hook de Claude en tu servidor y lo pasa a APNs.

```
Claude Code (servidor) --hook--> argos-push.sh --HTTPS--> tu Worker --APNs--> tu iPhone
```

## Qué ve cada parte

| Parte | Ve |
|---|---|
| Tu servidor → relay | `{"kind":"needs\|done","project":"nombre"}` y un secreto de dispositivo |
| Relay → Apple | «`<proyecto>` te necesita» / «`<proyecto>` terminó» (o «Un agente te necesita») |
| Relay (KV) | token de APNs y el **hash** del secreto; nada de proyectos, servidores ni contenido |

El mensaje, el prompt y la salida de Claude **nunca** salen del servidor. En Ajustes → Avisos
puedes desactivar incluso el nombre del proyecto.

## Despliegue

Necesitas una cuenta de Cloudflare y una clave de APNs (`.p8`, Apple Developer → Keys → con
«Apple Push Notifications service»).

```bash
cd relay
npx wrangler kv namespace create DEVICES      # copia el id en wrangler.toml
npx wrangler secret put APNS_KEY              # pega el contenido del .p8
npx wrangler secret put APNS_KEY_ID           # p. ej. ABC123DEFG
npx wrangler secret put APNS_TEAM_ID          # L6WGLNT9XZ
npx wrangler secret put REGISTRATION_TOKEN    # una cadena larga y aleatoria (la pondrás en la app)
npx wrangler deploy
```

En la app (iPhone/iPad): Ajustes → Avisos → «Avisos push (opcional)»: dirección del Worker,
token de registro, y qué servidores avisan. Activar instala `claude-push-v1.sh`, una línea en
`~/.config/argos/push.conf` (0600) y un hook `Notification` + `Stop` en
`~/.claude/settings.json` (marcador `argos-push`). Desactivar lo quita todo y borra el
dispositivo del relay.

## Seguridad

- El secreto del dispositivo se guarda hasheado (SHA-256) y se compara en tiempo constante.
- El servidor se lo pasa a `curl` por stdin (`-K -`): no aparece en `ps`.
- Registrar dispositivos exige `REGISTRATION_TOKEN`; avisar, el secreto del dispositivo, con
  20 avisos por minuto como máximo.
- Apple rechaza un token caducado (410 o `BadDeviceToken`): el dispositivo se olvida solo.

## Pruebas

```bash
cd relay && npm test     # node --test (sin dependencias)
```

## Requisitos de Apple

La app necesita la capacidad **Push Notifications** en el App ID `com.iaportafolio.argos`
(firma automática la añade al compilar con tu equipo). Sin ella, la compilación firmada del
target iOS falla por el entitlement `aps-environment`.
