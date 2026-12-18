//
//  OfficeStatusShell.swift
//  ArgosCore
//
//  Lo que comparten los puestos de la oficina que corren con su propio usuario (Recepción,
//  Gmail, Coordinación y Comunicación) para que la app vea su estado y pueda pausarlos (Argos
//  3.0, fase 6c). La app entra con el usuario del central, que no puede leer el `HOME` de la
//  oficina: cada puesto copia su `state/<puesto>-status.json` a `<compartida>/status/` (una
//  carpeta de la oficina que el central puede leer; si no existe, no se copia nada) y deja de
//  trabajar mientras exista `<compartida>/paused` (lo escribe el central, ver
//  `argos-office-fetch pause`). `<compartida>` es la carpeta de la bandeja de WhatsApp.
//  Cambiar esto obliga a subir la versión de cada script que lo lleva.
//

import Foundation

enum OfficeStatusShell {

    /// Funciones de shell; necesitan `$INBOX` y `$STATE` definidos.
    static let functions = #"""
SHARED=$(dirname "$INBOX")
# Copia el estado del puesto ($1) a la carpeta compartida, legible por el central.
publish_status() {
  [ -d "$SHARED/status" ] && [ -w "$SHARED/status" ] || return 0
  if cp "$STATE/$1-status.json" "$SHARED/status/.$1-status.tmp" 2>/dev/null \
     && chmod 640 "$SHARED/status/.$1-status.tmp"; then
    mv -f "$SHARED/status/.$1-status.tmp" "$SHARED/status/$1-status.json"
  else
    rm -f "$SHARED/status/.$1-status.tmp"
  fi
}
# La oficina esta en pausa (la pauso el dueno desde la app).
paused() { [ -f "$SHARED/paused" ]; }

"""#
}
