# Enlaces de los avisos (`argos.victalejo.dev`)

Los avisos de la oficina llegan por WhatsApp, que solo deja tocar enlaces web. Cada aviso lleva
`https://argos.victalejo.dev/a/<ruta>` (ver `ArgosCore/ArgosLink.swift`):

- En el iPhone/iPad con Argos, es un **enlace universal**: abre la app directamente gracias a
  `.well-known/apple-app-site-association` y al permiso Associated Domains de `ArgosiOS`.
- En un navegador (el Mac, o si iOS no lo intercepta), `open.html` redirige a `argos://<ruta>`.

No guarda nada: sin registros de acceso, sin cookies y sin recursos de terceros.

## Despliegue (vic, detrás de Traefik con el resolutor `le`)

```bash
rsync -a --delete web/links/ vic:argos-links/
ssh vic 'cd argos-links && docker compose -f compose.traefik.yml up -d'
curl -sI https://argos.victalejo.dev/.well-known/apple-app-site-association   # 200, application/json
```

Un cambio en `dist/` no necesita reiniciar nada: nginx lee del disco. Uno en `nginx.conf` sí
(`docker restart argos-links`): `rsync` sustituye el archivo y el contenedor seguiría con el
montado. Apple cachea el archivo
en su CDN; tras cambiarlo puede tardar hasta un día en verse en los dispositivos.
