# Gestión del proyecto

- **Tablero:** [Tero - Obligatorio DevOps](https://github.com/users/ignaciocomp/projects/2), un GitHub Project con dos vistas: Tablero (las columnas) y Tabla (cada issue con su columna, responsable y etiquetas).
- **Visibilidad:** privado al 2026-12-04. Lo ven los dos integrantes; para cualquier otra persona, el link da 404. Por eso la evidencia es lo que queda en el repo: las [capturas](#capturas) y la [evolución](#evolución-del-tablero) de este documento.
- **Referencias:** los #N son issues y PRs de este repo. En el repo, GitHub no los convierte en links (en el PDF de la entrega, sí): se abren en `https://github.com/ignaciocomp/tero-devops/issues/N`, que lleva al PR cuando el número es de un PR.
- **Datos al:** 2026-12-04 22:43, hora de Uruguay. Se regeneran con [`scripts/historial-tablero.sh`](../../scripts/historial-tablero.sh), como se explica en [de dónde salen los datos](#de-dónde-salen-los-datos).

## Cómo trabajamos

Usamos Kanban. Somos dos, cada bloque de trabajo es chico y entra a `main` apenas se revisa (GitHub Flow, ver el [ADR 0002](../adr/0002-estrategia-de-ramas.md)). No hay un ritmo fijo de entregas que justifique sprints: lo que necesitamos ver es qué está en curso, qué espera revisión y qué falta.

El tablero es un GitHub Project porque las tareas, los PRs y el código quedan en el mismo lugar. Cada tarea es un issue del repo, y desde el 22/11 los PRs nombran el issue al que responden, salvo el #55, el #62 y el #64, que fueron ajustes de un trabajo ya en curso. GitHub guarda en cada issue cuándo entró al tablero y cada cambio de columna: con ese registro se reconstruye la [evolución](#evolución-del-tablero).

## Columnas

| Columna | Qué significa | Cuándo se mueve la tarjeta |
|---|---|---|
| Por hacer | Tarea identificada, con responsable y área, sin empezar | Al crear el issue, que se agrega al tablero en el mismo momento: hoy están los 40 issues del repo |
| En curso | Alguien la está haciendo: hay una rama, o es una tarea sin código, como un spike o una captura | Cuando se empieza |
| En revisión | El trabajo está en un PR abierto y espera la revisión de la otra persona | Cuando se abre el PR |
| Hecho | Se cumplió el "Hecho cuando" del issue: el PR se mergeó y el issue está cerrado | Cuando se cierra el issue |

- Cada issue dice qué hay que hacer (**Qué**) y cuándo está terminado (**Hecho cuando**). La tarjeta pasa a Hecho cuando se cumple eso, no con cualquier merge.
- El PR nombra el issue. Con `Closes #N` cuando lo completa, como el #4, el #41 y el #45: GitHub cierra el issue al mergear. Con `Refs #N` cuando es una parte, como el #42 y el #43 del #24: el issue se cierra a mano cuando entra la última parte.
- Las tarjetas se mueven a mano. El workflow del Project que pasa a Hecho un issue cuando se cierra ("Item closed") está apagado, así que cerrar un issue no mueve su tarjeta. Por eso cada movimiento tiene un responsable: quien empieza una tarea pasa su tarjeta a En curso, quien abre el PR la pasa a En revisión, y quien mergea el PR que cierra el issue, o lo cierra a mano, la pasa a Hecho. Cuando no se hizo, el tablero quedó atrasado: está en la [evolución](#evolución-del-tablero).
- No archivamos tarjetas hasta la entrega. Una tarjeta archivada no se ve en las vistas, así que tampoco en las capturas.
- Lo que aparece en una revisión y queda para después entra como issue nuevo. Los #47 a #50 salieron de la revisión del #44, el 28/11.

## Responsables y áreas

Cada issue tiene un responsable (el assignee) y al menos una etiqueta de área. Al 4/12 son 40 issues, del #5 al #40 y del #47 al #50, y ninguno está sin responsable ni sin etiqueta. Los números del #41 al #46 son PRs: GitHub numera issues y PRs juntos.

Las áreas que nombra la letra, con sus issues:

| Área | Etiquetas | Issues |
|---|---|---|
| Infraestructura | `iac`, `nube`, `contenedores` | #6 imágenes, #7 puertos de la base y Redis, #15 elección de la nube, #17 Terraform, #18 app para la nube, #22 imágenes en el registry por SHA, #23 Dev, Test y Prod en ECS, #47 pruebas de los módulos de Terraform, #48 keep-alive con el ALB, #49 ALB interno, #50 snapshot final de Prod |
| Seguridad | `seguridad` | #5 credenciales fuera del repo, #6 imágenes sin root, #7 puertos, #11 Gitleaks, #12 Trivy, #13 Semgrep, #14 informe de seguridad, #18 TLS hacia la base y contraseña de Redis, #49 ALB interno |
| Testing y calidad | `testing`, `calidad` | #19 Newman, #20 SonarQube Cloud, #21 informe de calidad, #47 pruebas de los módulos de Terraform |
| Observabilidad | `observabilidad` | #24 logs en CloudWatch, #27 dashboard, #28 alarmas con su runbook, #29 Lambda de alertas |

La prueba de humo (`scripts/smoke-test.sh`) no tiene una tarjeta propia: está en el "Hecho cuando" de #6, #7, #18, #23, #26 y #48, y cada uno la corre o la amplía.

El resto de las etiquetas son `ci-cd`, `ramas`, `docs`, `gestion`, `serverless` y `defensa`. La lista completa, con la columna y el responsable de cada issue, es la primera sección que imprime el script.

## Plan e hitos

Kanban no fija iteraciones, así que el plan son unos pocos hitos con fecha. Entregamos el 4/12, tres días antes del límite: los hitos del final se adelantaron, y la tabla dice la fecha real y la prevista. Las tareas que faltan para cada uno están en el tablero, y el orden sale de las dependencias que nombra cada issue: por ejemplo, el #15, la elección de la nube, bloquea Terraform, ECS, el CD, la Lambda y la observabilidad.

| Hito | Fecha | Qué tiene que estar |
|---|---|---|
| Mitad | 1/12 (prevista para el 29 o 30/11) | La captura de mitad ([#25](https://github.com/ignaciocomp/tero-devops/issues/25)) |
| Todo en el mínimo | 2/12 | Cada área de la letra con lo mínimo hecho. El puntaje se reparte por área: conviene cubrirlas todas antes de profundizar en una |
| Congelamiento | 4/12, al mergear el PR de cierre (previsto para el 5/12, 20:00) | Lo que no esté mergeado en `main` en ese momento no entra en la entrega |
| Zip | 4/12, después de ese merge (previsto para el 6/12) | La captura de cierre ([#38](https://github.com/ignaciocomp/tero-devops/issues/38)) y el zip ([#39](https://github.com/ignaciocomp/tero-devops/issues/39)), que arma [`scripts/entrega/armar-zip.sh`](../../scripts/entrega/README.md) |
| Entrega | 4/12 (el límite es el 7/12, a las 21:00) | La subida a Gestión ([#40](https://github.com/ignaciocomp/tero-devops/issues/40)), que hace Nacho |
| Defensa | Entre el 8 y el 18/12 | Antes, con una sesión del lab: los ensayos de los runbooks ([#36](https://github.com/ignaciocomp/tero-devops/issues/36) y [#37](https://github.com/ignaciocomp/tero-devops/issues/37)), Dev recreado con el CD o con `scripts/cd/desplegar.sh` ([README](../../README.md#desplegar-dev-desde-cero)), los mails de las alarmas confirmados y las capturas de un aviso y del dashboard de Prod. Lo que se haga después de la entrega ya no está en el zip |

El Project no tiene campos de fecha ni de iteración, y el repo no usa milestones: con dos personas y seis hitos, alcanza con esta tabla y con lo que dice cada issue.

## Capturas

| Momento | Issue | Fecha | Archivo | Qué cambió |
|---|---|---|---|---|
| Inicio | [#8](https://github.com/ignaciocomp/tero-devops/issues/8) | — (el tablero se armó el 22/11) | No hay captura | Punto de partida: 36 issues, 3 en Hecho. El estado de ese día está reconstruido con el historial de GitHub, en la [evolución](#evolución-del-tablero) |
| Primera captura | [#8](https://github.com/ignaciocomp/tero-devops/issues/8) | 28/11, 18:30 | [`tablero-2026-11-28.png`](tablero-2026-11-28.png) (vista Tablero) y [`tablero-2026-11-28-tabla.png`](tablero-2026-11-28-tabla.png) (vista Tabla) | Desde el 22/11: de 3 a 11 en Hecho (el CI con sus tres escáneres, el informe de seguridad, la estrategia de ramas y la app para la nube), 7 En revisión (Terraform, la nube, logs, dashboard y alarmas, Newman y los checks del CI) y 4 issues nuevos que salieron de la revisión del #44. En la vista Tablero se ven las cuatro columnas con sus totales (19, 3, 7 y 11); las tarjetas que no entran siguen con scroll. La vista Tabla muestra las primeras 18 de las 40 filas |
| Mitad | [#25](https://github.com/ignaciocomp/tero-devops/issues/25) | 1/12, 02:14 (vista Tablero) y 21:58 (vista Tabla). Estaba prevista para el 29 o 30/11 | [`tablero-2026-12-01.png`](tablero-2026-12-01.png) (vista Tablero) y [`tablero-2026-12-01-tabla.png`](tablero-2026-12-01-tabla.png) (vista Tabla) | Desde el 22/11: de 3 a 22 en Hecho; en la vista Tabla, del #9 al #16 están en Hecho, y el 22/11 ninguno lo estaba. Desde la primera captura: de 11 a 22 en Hecho (el 28/11, Newman y los checks del CI; el 30/11, la nube, Terraform, el despliegue en ECS, el CD, la Lambda de alertas, el informe de calidad, los diagramas, los ADRs y la declaración de uso de IA) y ninguna En revisión. De las 8 En curso, seis tienen el trabajo mergeado y falta la prueba que pide su "Hecho cuando" (logs, dashboard y alarmas en AWS, el README de la nube y los runbooks), y las otras dos son las capturas de inicio y de mitad. En Por hacer quedan SonarQube, los cuatro issues de la revisión del #44, los ensayos de los runbooks, la captura de cierre, el zip y la subida a Gestión. En la vista Tablero se ven las cuatro columnas con sus totales (10, 8, 0 y 22) y las primeras cuatro tarjetas de Por hacer, En curso y Hecho; el resto sigue con scroll. La vista Tabla muestra las primeras 12 de las 40 filas |
| Cierre | [#38](https://github.com/ignaciocomp/tero-devops/issues/38) | 4/12, 22:43, las dos vistas | [`tablero-2026-12-04.png`](tablero-2026-12-04.png) (vista Tablero) y [`tablero-2026-12-04-tabla.png`](tablero-2026-12-04-tabla.png) (vista Tabla) | Desde la captura de mitad: de 22 a 34 en Hecho (el 2/12, el #25 y el #8; el 3/12, del #47 al #50, el #24, #27, #28, #30 y #35, al mergearse del #71 al #74; el 4/12, el #34, cerrado a mano). En curso quedan SonarQube (#20), que no se activó, y el zip (#39), que se arma después de este merge; En revisión, esta captura (#38), con el #75 abierto; y en Por hacer, los ensayos de los runbooks (#36 y #37), para la defensa, y la subida a Gestión (#40). En la vista Tablero se ven las cuatro columnas con sus totales (3, 2, 1 y 34), todas las tarjetas de Por hacer, En curso y En revisión y las primeras siete de Hecho; el resto sigue con scroll. La vista Tabla muestra las primeras 20 de las 40 filas |

No hay captura de inicio. La primera captura no la reemplaza ni se llama "de inicio": es el tablero del 28/11, recién puesto al día. Con ella, la de mitad y la de cierre hay tres capturas reales, y el estado del 22/11 sale de lo que registró GitHub. Si aparece una captura del 22 o del 23/11, entra con su fecha real, como `tablero-2026-11-22.png`.

Cómo se saca cada una. Las saca Nacho, que es el responsable del #8, el #25 y el #38:

1. Corré el script sin argumentos. En los conteos, la columna "cerrados fuera de Hecho" tiene que salir vacía, y el control del final tiene que coincidir. Si aparece algún issue, mové su tarjeta antes de sacar la captura, o la captura va a mostrar un tablero atrasado.
2. Sacá la captura de la vista Tablero, con las cuatro columnas y sus totales a la vista; si no entran las cuatro, bajá el zoom del navegador. Las tarjetas que no entran siguen con scroll: para que entre entera la columna más larga (al 4/12, Hecho, con 34 tarjetas), el zoom tendría que quedar tan bajo que no se leerían. Va como `tablero-AAAA-MM-DD.png`, con la fecha del día en que la sacás, aunque llegue tarde: nunca la del momento que debería mostrar.
3. Sacá otra de la vista Tabla. Es la vista que muestra cada tarea con su columna, su responsable y su área, que es lo otro que pide la letra, así que va siempre. Las filas que no entran siguen con scroll: la lista completa, con la columna, el responsable y las etiquetas de cada issue, es la primera sección que imprime el script. Va como `tablero-AAAA-MM-DD-tabla.png`.
4. Si podés, sacalas en pantalla completa: el reloj de la barra de tareas deja la fecha en la imagen.
5. Completá la fila: fecha, archivos y qué cambió desde la anterior (la primera captura, desde el estado reconstruido del 22/11). Después sumá ese momento a la [tabla de la evolución](#lo-que-registraba-el-tablero-y-lo-que-estaba-cerrado) con los conteos del paso 1, sumá su fecha y hora al comando para [regenerarlo todo](#de-dónde-salen-los-datos) y actualizá "Datos al".
6. Las capturas van también en el PDF de la entrega, como pide el #38, y no hace falta pegarlas: el PDF de este documento suma al final, en un anexo, las imágenes que el texto enlaza (ver [`scripts/entrega/`](../../scripts/entrega/README.md)). Alcanza con que la fila las enlace.

Como apoyo del inicio, se puede sumar una captura de la línea de tiempo de un issue, por ejemplo el #10: GitHub muestra ahí, con su fecha, cuándo entró al tablero y cuándo cambió de columna el 22/11. Va como `historial-AAAA-MM-DD-issue-10.png`, con la fecha del día en que se saca: es una captura del historial, no del tablero de ese día.

## Evolución del tablero

### De dónde salen los datos

GitHub guarda, en la línea de tiempo de cada issue, cuándo entró al tablero y cada cambio de columna, con la fecha, quién lo hizo y las columnas de origen y de destino. Se leen con la API de GraphQL: los eventos `AddedToProjectV2Event` y `ProjectV2ItemStatusChangedEvent` de `timelineItems`, este último con `previousStatus` y `status`. La API REST de timeline también registra cada cambio, pero no dice de qué columna a cuál, así que no alcanza. Las fechas de cierre de los issues y de apertura y merge de los PRs salen de la misma API.

El estado en un momento dado sale de repetir los eventos hasta ese minuto. Como control, el script reconstruye también el estado de ahora y lo compara con lo que muestra GitHub: la columna de cada tarjeta y si su issue está abierto o cerrado. Al 4/12 coinciden las 40. Eso prueba que no falta ningún cambio que altere la columna final o el estado de una tarjeta, no que esté cada movimiento intermedio.

Para regenerarlo todo:

```bash
bash scripts/historial-tablero.sh "2026-11-22 19:30" "2026-11-22 23:59" "2026-11-23 23:59" "2026-11-26 23:59" "2026-11-28 16:20" "2026-11-28 16:21" "2026-11-28 18:30" "2026-11-28 22:18" "2026-11-30 23:26" "2026-11-30 23:27" "2026-12-01 00:04" "2026-12-01 02:14" "2026-12-01 21:58" "2026-12-02 16:05" "2026-12-03 15:50" "2026-12-04 21:02" "2026-12-04 22:43"
```

- Solo lee: no mueve tarjetas ni toca issues.
- Se corre desde Git Bash, con `gh` logueado y el scope `read:project` (`gh auth refresh -s read:project`): como solo lee, no necesita el de escritura. Necesita acceso al tablero: mientras sea privado, solo lo pueden correr los integrantes.
- Imprime los issues con su columna, responsable y etiquetas; cada evento; cuántos issues había en cada columna en los momentos pedidos y ahora; y los PRs.
- Cuenta también las tarjetas archivadas y avisa cuáles son. Corta con un error si una fecha está mal escrita o no existe, si una tarjeta no es un issue (un borrador o un PR), o si hay más de 100 tarjetas o más de 100 eventos en un issue, porque no pagina.
- Las horas son de Uruguay (UTC-3), como las muestra la web de GitHub desde acá. La API las da en UTC: el merge del #4 figura como `2026-11-24T00:09:45Z`, que acá fue el 23/11 a las 21:09.

### Lo que registraba el tablero y lo que estaba cerrado

Las columnas son lo que mostraba el tablero en cada momento. "Cerrados" es el trabajo terminado de verdad: issues cerrados, al mergear su PR o a mano. Cuando "Hecho" y "Cerrados" no coinciden, el tablero estaba atrasado.

| Momento (hora de Uruguay) | Por hacer | En curso | En revisión | Hecho | Total | Cerrados | Cerrados fuera de Hecho |
|---|---|---|---|---|---|---|---|
| 2026-11-22 19:30, recién cargado | 26 | 6 | 1 | 3 | 36 | 3 | — |
| 2026-11-22 23:59, con el #41 abierto | 25 | 1 | 7 | 3 | 36 | 3 | — |
| 2026-11-23 23:59, con el #4 y el #41 mergeados | 25 | 1 | 7 | 3 | 36 | 10 | #9 a #14 y #22 |
| 2026-11-26 23:59, con el #42 mergeado | 25 | 1 | 7 | 3 | 36 | 10 | #9 a #14 y #22 |
| 2026-11-28 16:20, antes de ponerlo al día | 29 | 1 | 7 | 3 | 40 | 11 | #9 a #14, #18 y #22 |
| 2026-11-28 16:21, al día | 20 | 4 | 5 | 11 | 40 | 11 | — |
| 2026-11-28 18:30, primera captura | 19 | 3 | 7 | 11 | 40 | 11 | — |
| 2026-11-28 22:18, con el #51 y el #54 mergeados | 19 | 7 | 1 | 13 | 40 | 13 | — |
| 2026-11-30 23:26, antes de ponerlo al día | 18 | 8 | 1 | 13 | 40 | 22 | #15, #17, #21, #23, #26, #29, #31, #32 y #33 |
| 2026-11-30 23:27, con los cerrados en Hecho | 10 | 7 | 1 | 22 | 40 | 22 | — |
| 2026-12-01 00:04, al día | 10 | 8 | 0 | 22 | 40 | 22 | — |
| 2026-12-01 02:14, captura de mitad (vista Tablero) | 10 | 8 | 0 | 22 | 40 | 22 | — |
| 2026-12-01 21:58, captura de mitad (vista Tabla) | 10 | 8 | 0 | 22 | 40 | 22 | — |
| 2026-12-02 16:05, con el #69 mergeado | 10 | 7 | 0 | 23 | 40 | 23 | — |
| 2026-12-03 15:50, con el #71 al #74 mergeados | 4 | 3 | 0 | 33 | 40 | 33 | — |
| 2026-12-04 21:02, con el #34 cerrado y el #38 En curso | 3 | 3 | 0 | 34 | 40 | 34 | — |
| 2026-12-04 22:43, captura de cierre | 3 | 2 | 1 | 34 | 40 | 34 | — |

- **22/11, inicio.** El tablero se armó una semana después del primer PR. Entre las 19:24 y las 19:28 entraron 36 issues, del #5 al #40: 3 en Hecho, 6 En curso, 1 En revisión y 26 Por hacer. Los #5, #6 y #7 entraron directo a Hecho y se cerraron a mano en el mismo minuto: son el trabajo de los PRs #1, #2 y #3, del 15 al 20/11, y cada uno lo dice en un comentario. En curso quedaron el #8, el propio tablero, y del #10 al #14, que iban en el #41, todavía sin abrir. En revisión, el #9, con el #4 ya abierto.
- **22/11, 19:47.** Se abre el #41 y sus seis tarjetas (#10 a #14 y #22) pasan a En revisión en el mismo minuto. Hasta acá el tablero estaba al día.
- **Del 22/11 a las 19:47 al 28/11 a las 16:19, ningún movimiento.** Son casi seis días. En ese lapso se mergearon el #4 y el #41 (23/11 a la noche), el #42 (26/11) y el #45 (28/11), y se abrieron el #42, el #43, el #44, el #45 y el #46. Los issues se cerraron, pero las tarjetas quedaron donde estaban.
- **28/11, 16:19.** Entran los #47 a #50, que salieron de la revisión del #44.
- **28/11, 16:21.** Se mueven 16 tarjetas en 20 segundos. Trece estaban atrasadas (la tabla que sigue). Las otras tres, #19, #23 y #25, pasan a En curso porque arrancan ahora: Newman, el primer despliegue en Dev y la captura de mitad.
- **28/11, 16:29.** Se crea la vista Tablero, con una columna por Status, y la vista 1, la tabla con la que se creó el Project el 22/11, pasa a llamarse Tabla. Hasta ahí era la única vista: el tablero no se veía en columnas.
- **28/11, 18:15 y 18:19.** El #19 y el #16 pasan a En revisión, al abrirse sus PRs (#51 y #54). A las 18:20 se mergea el #43, una de las partes del #24: su tarjeta sigue En revisión, porque falta la parte de CloudWatch, que llega con el #44.
- **28/11, 18:30.** La primera captura, con el tablero al día: 19 Por hacer, 3 En curso, 7 En revisión y 11 Hecho.
- **28/11, de 18:33 a 18:44.** El #8 pasa a En revisión, con el #53 abierto. Se mergean el #44 (18:36) y el #46 (18:43), pero sus issues siguen abiertos hasta probarlos en AWS: el #15, el #17, el #24, el #27 y el #28 vuelven a En curso.
- **28/11, 22:17 y 22:18.** Se mergean el #51 y el #54, GitHub cierra el #19 y el #16, y sus tarjetas pasan a Hecho al minuto. El #29 pasa a En curso a las 22:21, y a En revisión a las 23:00, con el #56 abierto. A las 22:37 se mergea el #53, que no cierra el #8: su "Hecho cuando" pide la captura de inicio. La tarjeta tendría que volver a En curso, como las del #44 y el #46, pero queda En revisión.
- **29/11, 11:21.** Con el #56 mergeado (08:05), el #29 vuelve a En curso: el issue sigue abierto hasta probar la Lambda en Dev. Las tarjetas del #26, el #31, el #32, el #33 y el #35 siguen en Por hacer, aunque sus PRs, del #57 al #61, están abiertos desde las 08:34 y 08:35.
- **Del 29/11 a las 11:21 al 30/11 a las 23:26, ningún movimiento.** Es más de un día y medio. En ese lapso se mergearon diez PRs, del #57 al #66, y se abrieron cinco, del #62 al #66. Se cerraron nueve issues: el #33 con el #63 (30/11 13:20), el #26 a mano (17:13) y siete con el #65 (22:40). Las tarjetas quedaron donde estaban, como entre el 22 y el 28/11.
- **30/11, 23:27.** Se mueven 12 tarjetas en un minuto: las nueve cerradas pasan a Hecho, y el #30, el #34 y el #35, que tienen la documentación hecha y falta probarla, a En curso. El #8 sigue En revisión, sin PR abierto.
- **1/12, 00:04.** El #8 vuelve a En curso: el issue sigue abierto hasta resolver la captura de inicio. Con eso, el tablero queda al día: 10 Por hacer, 8 En curso, ninguna En revisión y 22 Hecho.
- **1/12, 02:14 y 21:58.** La captura de mitad: la vista Tablero a las 02:14 y la vista Tabla a las 21:58, con el tablero igual que a las 00:04. El #67 y el #68 estaban abiertos desde las 00:06, y ninguna tarjeta pasó a En revisión: el #67 nombra al #21, que ya estaba en Hecho, y el #68 nombra al #25, pero deja la captura fuera de alcance. Los dos se mergean a las 22:05.
- **2/12, 16:02 y 16:35.** Se mergea el #69, GitHub cierra el #25 y su tarjeta pasa a Hecho en el mismo minuto. A las 16:35, el #8 se cierra a mano y pasa a Hecho. El #70, mergeado a las 15:24, nombra al #12 y al #14 con `Refs`, que ya estaban cerrados.
- **2/12, 17:08.** El #20, el #39 y del #47 al #50 pasan a En curso.
- **2/12, 20:41 y 20:44.** Del #47 al #50 pasan a En revisión al abrirse el #71 (20:41), y el #20 y el #39, al abrirse el #72 y el #73 (20:44).
- **2/12, 22:07.** El #24, #27, #28, #30, #34 y #35 pasan a En revisión, con el #74 abierto a las 22:06.
- **3/12, 15:41 y 15:42.** Se mergean del #71 al #74. GitHub cierra el #24, #27, #28, #30, #35 y del #47 al #50, y sus tarjetas pasan a Hecho a las 15:42. El #20, el #34 y el #39 vuelven a En curso: el #72, el #73 y el #74 los nombran con `Refs`, y siguen abiertos.
- **4/12, 21:02.** El #34 se cierra a mano y pasa a Hecho: los dos runbooks se probaron de punta a punta el 2/12. El #38 pasa a En curso, para la captura de cierre. Queda 3 Por hacer, 3 En curso, ninguna En revisión y 34 Hecho. Del 2 al 4/12, cada tarjeta se movió en el mismo minuto en que se abrió o se mergeó su PR, o se cerró su issue, o en el siguiente: no hubo atraso.
- **4/12, 21:09 y 22:43.** Se abre el #75, el PR de cierre, y el #38 pasa a En revisión en el mismo minuto. A las 22:43, la captura de cierre, las dos vistas, con el tablero igual que a las 21:09.

### El atraso de cada tarjeta

El atraso corre desde el primer momento en que GitHub muestra que la tarjeta tenía que estar en otra columna: la apertura del PR, el cierre del issue o, en el caso del #15, la revisión del #44 que ya trae los resultados del spike. Cuándo empezó cada trabajo no queda registrado, así que el paso a En curso pudo faltar desde antes.

| Tarjetas | Qué pasó de verdad, y cuándo | El tablero decía | Pasó a, el 28/11 16:21 | Atraso |
|---|---|---|---|---|
| #9 | Se mergeó el #4 y GitHub cerró el issue: 23/11 21:09 | En revisión | Hecho | 4 días y 19 h |
| #10 a #14 y #22 | Se mergeó el #41 (23/11 21:10) y GitHub cerró los issues (21:11) | En revisión | Hecho | 4 días y 19 h |
| #24 | Se abrió el #42, primera parte del #24: 23/11 22:04. Se mergeó el 26/11 y lo sigue el #43 | Por hacer | En revisión | 4 días y 18 h |
| #17 | Se abrió el #44: 27/11 08:36 | Por hacer | En revisión | 1 día y 8 h |
| #15 | La nube se decidió el 27/11: la revisión del #44 de ese día (17:54) ya la da por decidida y trae los resultados del spike en el lab. El ADR 0005, con la decisión, entró al #44 el 28/11 a las 09:51 (commit `7a972a6`). El #44 nombra al #15, pero sin `Refs` | Por hacer | En revisión | 22 h y media desde la revisión (6 h y media desde el ADR) |
| #18 | Se abrió el #45 el 27/11 a las 23:07, y se mergeó y cerró el issue el 28/11 a las 14:14. La tarjeta nunca pasó por En revisión | Por hacer | Hecho | 17 h desde que se abrió el #45 (2 h desde el cierre) |
| #27 y #28 | Se abrió el #46: 28/11 10:28 | Por hacer | En revisión | 6 h |

Las fechas que cuentan para el trabajo son las de merge y de cierre: están en GitHub y no dependen del tablero. El atraso es del registro: el Project no mueve las tarjetas solo, y en casi seis días nadie las movió, aunque los dos abrimos y mergeamos PRs en ese lapso. Al 28/11, todas las altas y los cambios de columna del tablero los hizo la misma cuenta. Para que no se repita, cada movimiento tiene un responsable, como dice [Columnas](#columnas), y antes de cada captura corremos el script.

El 30/11 se repitió, más corto. El atraso corre igual que arriba, desde la apertura del PR:

| Tarjetas | Qué pasó de verdad, y cuándo | El tablero decía | Pasó a, el 30/11 23:27 | Atraso |
|---|---|---|---|---|
| #26 | Se abrió el #57, el CD: 29/11 08:34. Se mergeó esa noche, y Franco cerró el issue a mano el 30/11 a las 17:13, con las corridas del CD hechas | Por hacer | Hecho | 1 día y 15 h |
| #31, #32 y #33 | Se abrieron el #59 (diagramas), el #60 (ADR 0008 y 0009 y lecciones aprendidas) y el #61 (declaración de uso de IA): 29/11 08:35. Los issues se cerraron con el #63 (el #33, 30/11 13:20) y con el #65 (el #31 y el #32, 22:40) | Por hacer | Hecho | 1 día y 15 h |
| #35 | Se abrió el #58, los runbooks de infraestructura: 29/11 08:34. Se mergeó esa noche, y falta probarlos | Por hacer | En curso | 1 día y 15 h |
| #21, #30 y #34 | Se abrió el #65, con el informe de calidad (`Closes #21`), el README de la nube y los runbooks de CI y seguridad (`Refs #30` y `Refs #34`): 30/11 17:33 | Por hacer | Hecho el #21. En curso el #30 y el #34, que falta probar | 6 h |
| #15, #17, #23 y #29 | Se abrió el #65, que los cierra: 30/11 17:33. Se mergeó a las 22:40 | En curso | Hecho | 6 h |
| #8 | Se mergeó el #53, y el issue siguió abierto: 28/11 22:37 | En revisión | En curso, recién el 1/12 a las 00:04 | 2 días y 1 h y media |

La regla de los responsables no alcanzó: ninguno de los dos movió las tarjetas al mergear el #53, al abrir o mergear los PRs del #57 al #65, ni al cerrar a mano el #26, y quedaron como estaban hasta el 30/11 a las 23:27 (el #8, hasta el 1/12 a las 00:04). Al 4/12, todas las altas y los cambios de columna siguen siendo de la misma cuenta, la de Nacho.

### PRs y sus fechas

Estado al 4/12 21:02.

| PR | Qué trae | Abierto | Mergeado | Issues |
|---|---|---|---|---|
| [#1](https://github.com/ignaciocomp/tero-devops/pull/1) | Credenciales fuera del repo | 2026-11-15 18:37 | 2026-11-15 18:45 | #5, cargado el 22/11 |
| [#2](https://github.com/ignaciocomp/tero-devops/pull/2) | Imágenes multi-stage sin root | 2026-11-16 02:01 | 2026-11-16 21:11 | #6, cargado el 22/11 |
| [#3](https://github.com/ignaciocomp/tero-devops/pull/3) | Puertos de la base y Redis | 2026-11-18 22:07 | 2026-11-20 22:08 | #7, cargado el 22/11 |
| [#4](https://github.com/ignaciocomp/tero-devops/pull/4) | Estrategia de ramas | 2026-11-22 18:49 | 2026-11-23 21:09 | `Closes #9` |
| [#41](https://github.com/ignaciocomp/tero-devops/pull/41) | CI de seguridad y build | 2026-11-22 19:47 | 2026-11-23 21:10 | `Closes` #10 a #14 y #22 |
| [#42](https://github.com/ignaciocomp/tero-devops/pull/42) | Logs en JSON | 2026-11-23 22:04 | 2026-11-26 23:00 | `Refs #24` |
| [#43](https://github.com/ignaciocomp/tero-devops/pull/43) | Correcciones de los logs | 2026-11-27 00:09 | 2026-11-28 18:20 | `Refs #24` |
| [#44](https://github.com/ignaciocomp/tero-devops/pull/44) | Base de Terraform | 2026-11-27 08:36 | 2026-11-28 18:36 | `Refs #17` |
| [#45](https://github.com/ignaciocomp/tero-devops/pull/45) | App para la nube | 2026-11-27 23:07 | 2026-11-28 14:14 | `Closes #18` |
| [#46](https://github.com/ignaciocomp/tero-devops/pull/46) | Dashboard y alarmas | 2026-11-28 10:28 | 2026-11-28 18:43 | `Refs #27`, `Refs #28` |
| [#51](https://github.com/ignaciocomp/tero-devops/pull/51) | Pruebas de integración con Newman | 2026-11-28 18:14 | 2026-11-28 22:17 | `Closes #19` |
| [#52](https://github.com/ignaciocomp/tero-devops/pull/52) | Evidencia de que una aserción fallida frena el CI | 2026-11-28 18:14 | cerrado sin mergear, a propósito | `Refs #19` |
| [#53](https://github.com/ignaciocomp/tero-devops/pull/53) | Este documento | 2026-11-28 18:15 | 2026-11-28 22:37 | `Refs #25`, `Refs #8` |
| [#54](https://github.com/ignaciocomp/tero-devops/pull/54) | Checks obligatorios del CI en `main` | 2026-11-28 18:19 | 2026-11-28 22:17 | `Closes #16` |
| [#55](https://github.com/ignaciocomp/tero-devops/pull/55) | Terraform en el CI | 2026-11-28 22:51 | 2026-11-28 23:02 | — |
| [#56](https://github.com/ignaciocomp/tero-devops/pull/56) | Lambda de alertas | 2026-11-28 23:00 | 2026-11-29 08:05 | `Refs #29` |
| [#57](https://github.com/ignaciocomp/tero-devops/pull/57) | CD de Dev a Prod, con Newman como gate y rollback | 2026-11-29 08:34 | 2026-11-29 22:54 | `Refs #26` |
| [#58](https://github.com/ignaciocomp/tero-devops/pull/58) | Runbooks de infraestructura | 2026-11-29 08:34 | 2026-11-29 22:55 | `Refs #35` |
| [#59](https://github.com/ignaciocomp/tero-devops/pull/59) | Diagramas de la arquitectura y del CI/CD | 2026-11-29 08:35 | 2026-11-29 22:55 | `Refs #31` |
| [#60](https://github.com/ignaciocomp/tero-devops/pull/60) | ADR 0008 y 0009 y lecciones aprendidas | 2026-11-29 08:35 | 2026-11-29 23:28 | `Refs #32` |
| [#61](https://github.com/ignaciocomp/tero-devops/pull/61) | Declaración de uso de IA | 2026-11-29 08:35 | 2026-11-29 23:28 | `Refs #33` |
| [#62](https://github.com/ignaciocomp/tero-devops/pull/62) | Ajustes de los diagramas | 2026-11-30 07:17 | 2026-11-30 13:20 | — |
| [#63](https://github.com/ignaciocomp/tero-devops/pull/63) | Declaración de uso de IA, más corta | 2026-11-30 13:09 | 2026-11-30 13:19 | `Closes #33` |
| [#64](https://github.com/ignaciocomp/tero-devops/pull/64) | Primeras corridas del CD | 2026-11-30 17:12 | 2026-11-30 21:20 | — |
| [#65](https://github.com/ignaciocomp/tero-devops/pull/65) | Resultados del CD y sus dos arreglos | 2026-11-30 17:33 | 2026-11-30 22:40 | `Closes` #15, #17, #21, #23, #26, #29, #31 y #32; `Refs` #27, #28, #30, #34 y #35 |
| [#66](https://github.com/ignaciocomp/tero-devops/pull/66) | El aviso dice si los errores pueden no ser los últimos | 2026-11-30 22:56 | 2026-11-30 23:05 | `Refs #29` |
| [#67](https://github.com/ignaciocomp/tero-devops/pull/67) | Cobertura con mínimo en la Lambda, y sin los `test` que no probaban nada | 2026-12-01 00:06 | 2026-12-01 22:05 | `Refs #21` |
| [#68](https://github.com/ignaciocomp/tero-devops/pull/68) | Este documento al día, y la auditoría en el README | 2026-12-01 00:06 | 2026-12-01 22:05 | `Refs #25` |
| [#69](https://github.com/ignaciocomp/tero-devops/pull/69) | La captura de mitad del tablero | 2026-12-01 22:29 | 2026-12-02 16:02 | `Closes #25` |
| [#70](https://github.com/ignaciocomp/tero-devops/pull/70) | cross-spawn 7.1.2 en checkout, por una CVE | 2026-12-02 00:32 | 2026-12-02 15:24 | `Refs #12`, `Refs #14` |
| [#71](https://github.com/ignaciocomp/tero-devops/pull/71) | Lo que quedó de la revisión del #44 | 2026-12-02 20:41 | 2026-12-03 15:41 | `Closes` #47 a #50 |
| [#72](https://github.com/ignaciocomp/tero-devops/pull/72) | SonarQube Cloud listo para activar | 2026-12-02 20:44 | 2026-12-03 15:41 | `Refs #20` |
| [#73](https://github.com/ignaciocomp/tero-devops/pull/73) | Script que arma el zip de la entrega | 2026-12-02 20:44 | 2026-12-03 15:41 | `Refs #39` |
| [#74](https://github.com/ignaciocomp/tero-devops/pull/74) | Pruebas en Dev del 2/12 e informe de observabilidad | 2026-12-02 22:06 | 2026-12-03 15:41 | `Closes` #24, #27, #28, #30 y #35; `Refs #34` |
