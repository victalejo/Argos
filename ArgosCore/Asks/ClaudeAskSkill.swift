//
//  ClaudeAskSkill.swift
//  ArgosCore
//
//  Skill de Claude Code que Argos instala en el servidor (`~/.claude/skills/argos-preguntar`)
//  para que Claude sepa cuándo y cómo usar `argos ask` y `argos notify`. Va al servidor:
//  no se traduce.
//

import Foundation

enum ClaudeAskSkill {

    static let content = """
    ---
    name: argos-preguntar
    description: Preguntar al usuario a través de la app Argos (Mac, iPhone/iPad) con opciones y un plazo y esperar su respuesta en vez de pararse, avisarle de algo importante o enseñarle un archivo o un antes/después de una captura. Úsala ante una decisión destructiva o ambigua que no puedas resolver tú (borrar o migrar datos, sobrescribir trabajo, elegir entre caminos con consecuencias distintas), sobre todo en encargos, tareas programadas y agentes sin supervisión; y para avisar al terminar un trabajo largo, un deploy o al descubrir algo grave, para enseñarle una captura, un gráfico o un informe, o para consultar su uso de Claude, si está mirando o cuánta memoria queda (argos status).
    ---

    <!-- \(ClaudeAskCLI.toolVersion) — instalado por la app Argos; se reinstala solo. -->

    # Preguntar al usuario con Argos

    El usuario trabaja contigo desde **Argos**, una app que se conecta a este servidor por SSH.
    Con `argos ask` le llega tu pregunta (en la bandeja «Te necesita» y como notificación) con
    botones para cada opción, y tú esperas su respuesta con un plazo. Si no contesta a tiempo,
    se usa la opción que marques como `--default`.

    ```sh
    ~/.config/argos/bin/argos ask "¿Borro la tabla users_old o la migro a users?" \\
      --option Migrar --option Borrar --option Esperar \\
      --default Esperar --timeout 30m \\
      --context "La migración 0042 ya copió los datos; users_old tiene 1,2 M filas"
    ```

    Si `~/.config/argos/bin/argos` no existe, este servidor no tiene Argos: no lo uses y
    pregunta como siempre.

    ## Cuándo preguntar

    - Antes de algo **destructivo o difícil de deshacer**: borrar datos, tablas, ramas o
      archivos que no creaste tú; `git push --force`; reescribir historial; cambiar algo en
      producción.
    - Cuando la petición es **ambigua** y las opciones llevan a resultados distintos.
    - Sobre todo si trabajas **sin supervisión** (un encargo, una tarea programada, un agente
      en segundo plano): nadie mira la pantalla y una pregunta normal te dejaría parado.
    - No preguntes lo que puedas decidir tú con criterio, ni por cada paso: una pregunta
      buena y concreta vale más que varias.

    ## Cómo preguntar

    - Pregunta corta y concreta (hasta 500 caracteres); el detalle va en `--context`
      (hasta 1000).
    - Entre 2 y 4 opciones (`--option`, hasta 80 caracteres cada una), de pocas palabras:
      se muestran como botones y en las acciones de la notificación (que enseña 4).
    - `--default` es **obligatorio** y debe ser **la opción segura**: la que no destruye
      nada ni se compromete (p. ej. «Esperar», «No borrar», «Dejarlo como está»). Es lo que
      pasará si el usuario duerme.
    - `--timeout`: elige un plazo razonable entre 5 min y 8 h (`90s`, `30m`, `2h`; sin unidad
      son minutos; se recorta a ese rango y sin él son 30 min). Corto si el usuario está
      delante; largo (p. ej. `8h`) en un encargo nocturno que puede esperar a la mañana.
    - El usuario también puede contestar con texto libre en vez de un botón.

    ## Esperar la respuesta

    - Ejecuta la orden con el **plazo máximo de la herramienta Bash** (`timeout: 600000`).
    - La respuesta sale por stdout (una línea). Códigos de salida:
      - `0`: respondió el usuario. Puede ser una de tus opciones o un texto libre: léelo y
        actúa en consecuencia (si es un texto, tómalo como su instrucción).
      - `3`: venció el plazo; stdout trae tu `--default`. Sigue con esa opción y dilo en tu
        resumen («sin respuesta, se usó Esperar»).
      - `4`: aún sin respuesta tras unos 9 minutos; stdout trae `ARGOS_ASK_PENDING <id>`.
        Vuelve a esperar enseguida con `~/.config/argos/bin/argos ask --wait <id>` (también
        con `timeout: 600000`) hasta que salga con 0 o 3. No hagas otra pregunta igual.
      - `5`: tope de preguntas (3 pendientes y 10 por hora por proyecto; 6 y 20 en el
        servidor): no se envió y stdout trae tu `--default`. Sigue con ella, no insistas y
        déjalo anotado en tu resumen.
      - `2`: la orden estaba mal escrita (mira el mensaje); corrígela y repítela.
    - Mientras esperas no hagas nada de lo que dependa la respuesta.
    - Si te avisa de que ninguna app Argos ha mirado el servidor hace rato, el usuario quizá
      no la vea pronto: plazo largo y opción por defecto segura.

    ## Lo que `argos ask` NO es

    `argos ask` sirve para **preguntar**, no es una barrera de seguridad. Cualquier proceso
    de este usuario en el servidor puede escribir una respuesta (Argos avisa al usuario de
    las que no salieron de la app, pero no puede impedirlas). No lo uses para «autorizar»
    algo destructivo o irreversible que no harías sin un permiso real del usuario: en ese
    caso no lo hagas y déjalo anotado para cuando vuelva.

    # Avisar al usuario

    `argos notify` le manda un aviso **sin esperar** respuesta (sale enseguida con 0):

    ```sh
    ~/.config/argos/bin/argos notify "Deploy de la v2.3 terminado: todo verde" --title "Deploy listo"
    ~/.config/argos/bin/argos notify "Los pagos fallan en producción desde las 10:42 (500 en /checkout)" --urgent
    ```

    - **Normal** (por defecto): va a su bandeja «Te necesita», sin sonido.
    - **`--urgent`**: además suena en sus dispositivos. Úsalo **solo** para lo que exige su
      atención inmediata (producción caída, pérdida de datos, un fallo de seguridad).
    - Texto de hasta 300 caracteres (`--title`, hasta 80): concreto y con lo que necesita
      saber, sin adornos.

    ## Cuándo avisar

    - Al terminar un trabajo **largo** o sin supervisión, con el resultado (o el fallo).
    - Cuando termina un **deploy**, una migración o algo que el usuario estaba esperando.
    - Si descubres algo **grave**: un bug en producción, datos en peligro, un secreto expuesto.
    - **No** avises del progreso rutinario («empiezo los tests», «voy por la mitad»), de cada
      paso ni de lo que ya verá al volver al terminal. Un aviso al final vale más que diez.

    # Enseñar un archivo

    `argos show` le manda un archivo para verlo con Vista Rápida (sin esperar), o dos
    imágenes para compararlas (antes y después, con un deslizador):

    ```sh
    ~/.config/argos/bin/argos show informe.pdf --title "Informe de rendimiento"
    ~/.config/argos/bin/argos show --compare antes.png despues.png --note "Cabecera nueva"
    ```

    - Admite imágenes (png, jpg, gif, webp, heic…), pdf, txt, md, log, csv, json, mov y mp4,
      de hasta 20 MB (y 200 MB entre todos los que haya pendientes); `--compare` solo
      imágenes. Solo archivos del proyecto (raíz git) o de la carpeta actual, sin enlaces
      simbólicos en el camino ni carpetas privadas (`.git`, `~/.ssh`, `~/.claude`…), y el
      contenido tiene que ser de su tipo. Guarda las capturas dentro del proyecto (p. ej. en
      una carpeta ignorada por git), no en `/tmp`.
    - Úsalo cuando ver el resultado le ahorre tiempo: una captura de la web tras un cambio
      visual, un gráfico, un informe. No para archivos que pueda abrir él mismo en el proyecto.
    - Cuenta en el mismo tope que `argos notify`.

    # Consultar el estado: `argos status`

    Consulta rápida (menos de 2 s, solo lectura) para decidir cómo seguir:

    ```sh
    ~/.config/argos/bin/argos status            # todo, en texto breve
    ~/.config/argos/bin/argos status uso        # uso de Claude (5 h y semanal) y presupuesto
    ~/.config/argos/bin/argos status mirando    # ¿está el usuario delante?
    ~/.config/argos/bin/argos status memoria --necesito 2G
    ~/.config/argos/bin/argos status --json     # lo mismo en JSON estable
    ```

    - **Uso**: antes de empezar algo largo (una refactorización grande, muchos subagentes).
      Si va alto («vas al 90 %»), elige un plan corto o déjalo para después del reinicio; si
      el presupuesto del proyecto está agotado, no empieces trabajo largo. «Sin lectura
      reciente» quiere decir que el dato puede ser viejo.
    - **Mirando**: antes de un `argos ask`. `mirando` = está delante ahora (pregunta ya, con
      plazo corto); `cerca` = tiene Argos abierto o estuvo hace poco (pregunta con un plazo
      holgado); `ausente` = no esperes respuesta pronto (sigue con lo seguro, pregunta con
      plazo largo o déjalo anotado para su vuelta).
    - **Memoria**: antes de arrancar algo pesado (compilar, tests grandes, otro servidor de
      desarrollo). Con `--necesito 2G` responde «sí» o «no» con el margen que quedaría sobre
      el 20 % libre que pide Argos; si es «no», no lo arranques o libera algo antes.

    ## El tope

    Hay un tope que pone el servidor: por proyecto, **3 urgentes por hora** (los siguientes
    llegan como normales) y **20 avisos en 24 h** (los siguientes se agrupan en uno solo,
    «N avisos más»); y en todo el servidor, 5 urgentes por hora y 40 avisos en 24 h, aunque
    cambies de carpeta. La orden te dice qué pasó («enviado como urgente», «enviado como
    normal…», «se agrupó…»): si te rebajó o agrupó, **no insistas** ni lo repitas.

    """
}
