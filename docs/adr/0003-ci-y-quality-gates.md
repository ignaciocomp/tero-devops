# ADR 0003: Pipeline de CI con gates de seguridad y calidad

- **Estado:** aceptada
- **Fecha:** 2026-11-22
- **Relacionada con:** los requisitos de seguridad y de CI de la entrega (SCA con gate, escaneo de imágenes antes de publicarlas, SAST, detección de secretos, análisis estático con umbrales y publicación en un registry, todo como código) y con la observación 5 de la auditoría: "no se puede repetir un despliegue de la misma manera".
- **Actualización (2026-11-28):** se sumó el gate de pruebas de integración con Newman (issue #19, observación 4 de la auditoría). Ver [Pruebas de integración (Newman)](#pruebas-de-integración-newman).
- **Actualización (2026-11-28):** se sumó el job `infra`, que corre `fmt`, `validate` y `terraform test` sobre `infra/`. Ver [Terraform](#terraform).
- **Actualización (2026-11-28):** se sumó el job `lambda`, con las pruebas de la Lambda de alertas (issue #29, [ADR 0006](0006-lambda-de-alertas.md)).
- **Actualización (2026-12-01):** el job `lambda` mide la cobertura de líneas y ramas con pytest-cov, y falla si baja del mínimo de `serverless/alertas/.coveragerc`. Arrancó en lo medido, 93 %, y funciona como un trinquete: solo sube, con un PR, como `SEMGREP_MAX_WARNINGS` solo baja.
- **Actualización (2026-12-02):** se sumó el job `calidad`, que analiza el código con SonarQube Cloud y, en cada PR hacia `main`, espera su quality gate (issue #20, observación 4 de la auditoría). Hasta que el dueño cargue el secret `SONAR_TOKEN`, pasa sin analizar. Ver [SonarQube Cloud](#sonarqube-cloud).
- **Actualización (2026-12-04):** SonarQube Cloud sigue sin activar: no hay `SONAR_TOKEN`, `SONARQUBE_ACTIVO` está en `false`, el job pasa sin analizar y no es check obligatorio. Queda listo para activar, con los pasos en el README ("Activar SonarQube Cloud"), y el #20 sigue abierto. El análisis estático que corta el CI es Semgrep. Además, la fila de dependencias aclara que Trivy `fs` no mira las dependencias de desarrollo de npm y Yarn ([informe de seguridad](../informes/seguridad.md#dependencias-de-desarrollo)).

## Contexto

Hasta ahora no había CI: las imágenes se construían a mano y nada impedía integrar a `main` un secreto, una dependencia vulnerable o código con problemas conocidos. Tampoco había forma de saber qué versión del código corre una imagen.

Puntos de partida que condicionan el diseño:

- Seis imágenes propias (ver ADR 0001) y un stack de ocho servicios con docker compose, que `scripts/smoke-test.sh` prueba de punta a punta (27 pruebas).
- Cuatro ecosistemas de dependencias: npm (ui, admin), Yarn 4 (checkout), Go modules (catalog, orders) y pip con `requirements.txt` sin lockfile (carts).
- El commit inicial `56fd8cb` tiene credenciales de baja entropía (`retailpassword`, `admin`, `change-me-in-production`) en `docker-compose.yml`, `src/admin/src/app.ts` y `README.md`. Ya se rotaron. Las reglas por defecto de Gitleaks **no** las detectan, justamente por su baja entropía.
- El repositorio es público y la cuenta es personal.

## Decisión

Un solo workflow, `.github/workflows/ci.yml`, que corre en cada `pull_request` (cualquier rama destino) y en cada `push` a `main`:

```text
secretos ──────┐
sast ──────────┼──> imagenes ──> publicar (solo push a main)
dependencias ──┘
infra: en paralelo con todo, sin depender de ningún otro job
lambda: las pruebas de la Lambda de alertas, en paralelo con todos (no frena a imagenes)
calidad: SonarQube Cloud, en paralelo con todos (no frena a imagenes ni a publicar)
resumen: corre siempre al final, con el resultado de los ocho
```

1. **secretos, sast y dependencias** corren en paralelo sobre el código.
2. **imagenes** corre solo si pasan los tres: construye las seis imágenes una vez, las exporta a tar, escanea cada tar y levanta el stack con esas mismas imágenes para la prueba de humo y las pruebas de integración (Newman).
3. **publicar** corre solo en `push` a `main` y solo si pasaron todos los anteriores. Sube a GHCR los mismos tar que se escanearon y probaron.
4. **infra** prueba el Terraform de `infra/` sin credenciales de AWS: formato, validez y el plan de cada ambiente con providers simulados.
5. **resumen** escribe en el resumen de la corrida el SHA, el resultado de cada gate y las imágenes publicadas.

Desde el #29 (2026-11-28) hay un job más, **lambda**, con las pruebas de la Lambda de alertas ([ADR 0006](0006-lambda-de-alertas.md)). Corre en paralelo con los demás, y ni `imagenes` ni `publicar` lo esperan: la Lambda no es una imagen, y la despliega Terraform. Sigue la convención del workflow: Python en un contenedor con versión y digest, sin acciones nuevas, con el usuario del runner y el código de solo lectura.

Desde el #20 (2026-12-02) hay otro, **calidad**, que manda el código a SonarQube Cloud y, en un PR hacia `main`, espera su quality gate. Tampoco lo esperan `imagenes` ni `publicar`. Es el primer gate que manda el código a un servicio externo, con un secret propio y una acción de terceros: ver [SonarQube Cloud](#sonarqube-cloud).

### Gates y umbrales

| Gate | Herramienta | Qué analiza | Corta el build si | Excepciones |
|---|---|---|---|---|
| Secretos | Gitleaks 8.30.1 | Todo el historial de git (`fetch-depth: 0`), con las reglas por defecto más las de `.gitleaks.toml` | Hay al menos un hallazgo | `.gitleaksignore`, por fingerprint |
| SAST (seguridad) | Semgrep 1.186.0 | Código y Dockerfiles, packs `p/default`, `p/golang`, `p/python`, `p/javascript`, `p/typescript`, `p/nodejs` y `p/dockerfile`, más las reglas propias de `.semgrep/` (desde el PR del #18) | Hay al menos un hallazgo ERROR, CRITICAL o HIGH | `nosemgrep: <regla>` en la línea, con justificación |
| Análisis estático (calidad) | Semgrep 1.186.0 | Lo mismo | Los hallazgos WARNING o MEDIUM superan `SEMGREP_MAX_WARNINGS` (hoy 1, la línea base medida) | Se baja el umbral con un PR |
| Mantenibilidad (desde el #20) | SonarQube Cloud, con `SonarSource/sonarqube-scan-action` 8.5.1 | El código de los seis servicios y de la Lambda de alertas, según `sonar-project.properties` | Cuando se active (al 2026-12-04 pasa sin analizar): en un PR hacia `main`, el código nuevo no pasa el quality gate Sonar way: un bug, una vulnerabilidad, más deuda técnica que la nota A, un hotspot sin revisar o más de 3 % de duplicación. La cobertura queda afuera hasta que haya reportes | Se marcan en SonarQube Cloud y se explican en el PR (ver "Cómo se maneja una excepción") |
| Dependencias (SCA) | Trivy 0.76.2 `fs` | `package-lock.json`, `yarn.lock`, `go.mod` y `requirements.txt`, sin las dependencias de desarrollo de npm y Yarn (ver el [informe de seguridad](../informes/seguridad.md#dependencias-de-desarrollo)) | Hay una vulnerabilidad CRITICAL o HIGH **con parche disponible** | `.trivyignore`, solo si tiene parche y no se puede aplicar todavía; con justificación y vencimiento |
| Lambda de alertas | pytest 9.2.0, con botocore Stubber, y pytest-cov 7.1.0 | `serverless/alertas`: el handler, contra el modelo de las APIs de boto3 1.43.127, la versión de la imagen del runtime al 2026-11-28 (el de AWS puede traer una anterior: [ADR 0006](0006-lambda-de-alertas.md)) | Falla alguna prueba (41 al sumarlo, el 2026-11-28), o la cobertura de líneas y ramas baja del mínimo de `.coveragerc` (93 % desde el 2026-12-01) | No hay: el mínimo no se baja |
| Imágenes | Trivy 0.76.2 `image` | El tar de cada una de las seis imágenes: paquetes de Debian y dependencias de cada lenguaje | Igual que dependencias | `.trivyignore` |
| Prueba de humo | `scripts/smoke-test.sh` | El stack levantado con las imágenes escaneadas | Falla alguna prueba (eran 27 al escribir este ADR) | No hay |
| Pruebas de integración | Newman 6.2.3 | El mismo stack: una compra a través de la UI, del catálogo a la orden (`tests/newman`) | Falla alguna aserción (12 al sumarlo) o algún request, o no corre ninguna aserción | No hay |
| Terraform | Terraform 1.16.6 | `infra/`: el formato, la configuración y el plan de Dev, Test y Prod con providers simulados (`infra/tests`) | Un archivo sin formato, un error de `validate` o una prueba que falla (13 por ambiente al sumarlo) | No hay |

Semgrep mezcla dos escalas de severidad según la regla: la clásica (ERROR, WARNING, INFO) y la nueva (CRITICAL, HIGH, MEDIUM, LOW). El workflow las agrupa: ERROR, CRITICAL y HIGH son el gate de seguridad; WARNING y MEDIUM, el quality gate; INFO y LOW solo se informan. El resumen de cada corrida muestra los conteos y la lista de hallazgos, y el JSON completo queda como artifact (`semgrep`) durante 30 días.

El umbral de WARNING es un **trinquete**: arranca en la cantidad medida hoy y solo se baja. Vive en el `env` del workflow y no en una variable del repositorio, para que cada cambio pase por un PR y quede en el historial.

### Cómo interpretamos "bloquear CRITICAL o HIGH"

La letra pide un quality gate que bloquee el pipeline ante las vulnerabilidades CRITICAL o HIGH "sin parche disponible". Bloquear las que no tienen parche dejaría el pipeline rojo sin nada que hacer: no hay versión a la que subir. Por eso bloqueamos las que tienen parche, y las otras se informan:

- **Con parche disponible:** bloquean (`--ignore-unfixed --exit-code 1`). Se resuelven subiendo la dependencia o la imagen base.
- **Sin parche:** no bloquean, pero se reportan en cada corrida. Un segundo paso de Trivy, sin `--ignore-unfixed` y con `--exit-code 0`, deja la tabla completa en el resumen, para el código y para cada imagen. Se revisan con fecha (ver "Cómo se maneja una excepción").
- **Cuando sale el parche**, la vulnerabilidad pasa sola a hacer fallar el gate en la corrida siguiente: no depende de que alguien se acuerde. Para eso, las que no tienen parche **no** van en `.trivyignore`: una entrada ahí la seguiría ignorando después del parche, hasta su vencimiento.

Una vulnerabilidad con parche que no se puede aplicar todavía (por ejemplo, porque requiere un cambio de versión mayor que es un bloque de trabajo propio) solo se deja pasar con una entrada en `.trivyignore` que tiene justificación y fecha de vencimiento.

### Credenciales del commit inicial

Las tres credenciales viejas siguen en el historial público. Reescribir el historial no las "des-publica" (cualquier clon o fork las conserva) y rompería los hashes de los commits que se citan en la documentación, así que la decisión es:

- Rotarlas, cosa que ya se hizo: ninguna sirve hoy.
- Agregar a `.gitleaks.toml` reglas propias que sí detectan contraseñas escritas en el código y en el compose aunque tengan baja entropía, además de las reglas por defecto (`[extend] useDefault = true`). Son seis: una clave con `password` o `secret` y valor literal en `docker-compose*.yml` o `.env.example`; una línea `requirepass` o `masterauth` de Redis con valor literal, en un `redis*.conf` o en el `configs` del compose (desde el 2026-11-28); un valor por defecto literal en TypeScript/JavaScript (`process.env.X_PASSWORD || 'admin'`); en Go, un default literal en `getenv("X_PASSWORD", "valor")` o en un tag `env:"X_PASSWORD,default=valor"`; y en Python, un default literal en `os.getenv("X_PASSWORD", "valor")` o en `os.environ.get(...)`. Con esas reglas aparecen los 10 hallazgos de `56fd8cb`, y una contraseña nueva escrita en el compose o en el código se detecta.
- Registrar cada hallazgo viejo en `.gitleaksignore` **por fingerprint** (`<commit>:<archivo>:<regla>:<línea>`). Un fingerprint identifica ese hallazgo en ese commit: si la misma contraseña vuelve a aparecer en cualquier otro commit, Gitleaks la detecta y corta el build.
- `--ignore-gitleaks-allow`: los comentarios `gitleaks:allow` en el código no cuentan, para que todas las excepciones estén en un único archivo revisable.

### Imágenes: construir una vez, escanear y publicar lo mismo

- `docker build --pull` de cada servicio, una sola vez, con las etiquetas OCI `org.opencontainers.image.source` (el repositorio), `revision` (el SHA del commit), `created` y `title`.
- Cada imagen se etiqueta `tero-<servicio>:ci` y además `tero-<servicio>:latest`, que es el nombre que docker compose le da por defecto a la imagen de un servicio con `build` en el proyecto `tero`. Así `docker compose -p tero up -d --no-build` usa esas imágenes sin un archivo de compose extra. Después de levantar el stack, el workflow compara el ID de imagen de cada contenedor con el de la imagen escaneada y falla si no coinciden.
- Las imágenes se exportan con `docker save` y Trivy escanea **ese tar** (`--input`), sin acceso al socket de Docker.
- El `.env` se genera en cada corrida con `openssl rand -hex 32`, y cada valor se oculta de los logs con `::add-mask::` antes de escribirlo. Si falla la prueba de humo o Newman, se muestran `docker compose ps` y los logs; el stack se baja siempre con `down -v` y el `.env` se borra.

### Pruebas de integración (Newman)

Agregado el 2026-11-28, con el issue #19. La prueba de humo mira que cada servicio responda; faltaba probar que los datos pasen de un servicio al otro, que es lo que pide la letra con "pruebas funcionales / de integración entre microservicios". La colección `tests/newman/tero.postman_collection.json` hace una compra a través de la UI en seis requests: lista el catálogo, agrega el primer producto al carrito, lee el carrito, carga el checkout con lo que devolvió el carrito, confirma la compra y busca la orden en orders. Los seis requests recorren cinco tramos (ui → catalog → base, ui → carts → base, ui → checkout → Redis, checkout → orders → base y ui → orders → base), y cada uno usa los datos del anterior, como la tienda. El precio del catálogo se comprueba en el carrito, en el subtotal del checkout y en la orden. El detalle está en [`tests/newman/README.md`](../../tests/newman/README.md).

- Corre en el job `imagenes`, después de la prueba de humo y contra el mismo stack. También corre si falló la prueba de humo, siempre que el stack haya levantado: una sola corrida muestra las dos cosas.
- Si falla una aserción, Newman sale con 1: falla el paso, falla el job y `publicar` no corre. Si no corre ninguna aserción, el paso también falla: con una colección que quedó sin tests, Newman sale con 0.
- El reporte JUnit se sube como artifact (`newman`, 30 días), también cuando falla; si Newman no llegó a correr, no se sube nada. El resumen de la corrida dice cuántas aserciones pasaron y el detalle de cada falla. Sale del reporte JSON, que no se sube porque trae los cuerpos de las respuestas.
- Newman entra por la red de compose (`tero_default`) y llama a `http://ui:8080`, como se llaman los servicios entre sí. Anda igual en el runner y en cualquier Docker, así que el comando del README es el mismo que el del CI, y el contenedor ve solo el stack. `--network host` con `127.0.0.1:8080` también anduvo en local, con Docker Desktop 4.96, pero le da al contenedor toda la red del host, y en Docker Desktop depende de la versión: llegó en la 4.34.
- Cada corrida usa un carrito nuevo: se puede repetir contra el mismo stack o contra un ambiente de AWS, con `baseUrl` = la `ui_url` del ambiente.
- `--timeout-request 10000`: un servicio colgado falla a los 10 s, sin esperar al timeout del job. Hace falta porque el proxy de la UI no tiene timeout hacia los backends: sin el flag, el request no termina nunca. El paso tiene además `timeout-minutes: 5`.

**Cómo corre Newman.** La convención es correr cada herramienta en un contenedor con versión y digest fijos, pero la imagen oficial `postman/newman` está abandonada: su última versión es la 6.1.3, de junio de 2024, sobre Node 16 (sin soporte desde septiembre de 2023) y Alpine 3.18 (sin soporte desde mayo de 2025). Trivy encuentra ahí 66 vulnerabilidades CRITICAL o HIGH con parche: 6 de Alpine, 35 del npm que trae la imagen y 25 de las dependencias de Newman. En npm, la última es la 6.2.3, de octubre de 2026. Por eso Newman corre con `npx newman@6.2.3` sobre la imagen oficial de Node 24 (LTS hasta abril de 2028), fijada por digest. Es el mismo criterio por el que el builder de Go pasó de 1.24 a 1.27: no usar versiones que ya no reciben parches.

- `npm_config_before` hace que npm instale las dependencias como estaban en una fecha, así cada corrida instala el mismo árbol (148 paquetes). Sin la fecha, el árbol cambia solo, porque 156 de las 225 dependencias declaradas en el árbol usan rangos (`^`, `~`): entre el 27 y el 28 de noviembre ya había cambiado `ip-address`, de 10.7.6 a 10.7.7.
- `npm_config_ignore_scripts=true`: ninguna dependencia ejecuta scripts al instalarse, que es por donde suelen entrar los paquetes comprometidos.
- Para actualizar se cambian juntos `NEWMAN_IMAGE`, `NEWMAN_VERSION` y `NEWMAN_DEPS_BEFORE`, y se vuelve a probar y a escanear.

Las 25 vulnerabilidades de las dependencias de Newman no se pueden arreglar desde acá. Las fijan con versión exacta los propios paquetes de Postman (`postman-runtime` fija `handlebars` 4.7.8 y `node-forge` 1.3.1; `postman-collection`, `@faker-js/faker` 5.5.3), y son las mismas en la 6.1.3 que en la 6.2.3. Se aceptan porque Newman corre solo en el CI y en las máquinas del equipo, contra nuestro propio stack: lee nuestra colección y nuestras respuestas, y el job no tiene secretos (el `.env` es efímero y el token es de solo lectura). En el CD (ADR 0007), el paso que corre Newman sí tiene las credenciales de AWS, pero el contenedor de Newman no las recibe: solo ve la colección y la URL del ambiente. La imagen de Node suma 6 HIGH con parche, todas del npm que trae adentro (`brace-expansion` y `undici`), y ninguna del sistema. También se aceptan: ese npm solo baja Newman del registry, con la fecha fija, y no hay una imagen de Node 24 que las arregle (`node:24-alpine` es hoy la misma 24.22.3). Se arreglan cuando salga una imagen con un npm que traiga los parches.

Las dos cosas son riesgos aceptados y van con fecha, como pide "Cómo se maneja una excepción": se revisan a más tardar el 2026-12-31, y antes si sale una versión nueva de Newman o de la imagen de Node 24. Están también en el [informe de seguridad](../informes/seguridad.md#hallazgos-de-la-revisión-manual), y cómo se vuelven a medir, en la [evidencia](#evidencia).

### Terraform

El job `infra` corre lo mismo que la sección "Pruebas sin AWS" del [README de `infra/`](../../infra/README.md): `init` sin backend, `fmt -check`, `validate` y `terraform test` con el `.tfvars` de cada ambiente.

- **No necesita credenciales.** `terraform test` usa providers simulados (`mock_provider`), así que el job no toca AWS ni tiene secretos.
- **Corre en cada PR, toque o no `infra/`.** Con un filtro por ruta, en los PRs que no tocan `infra/` el check no se reportaría, y si es obligatorio, GitHub deja esos PRs esperando para siempre.
- **No depende de los otros jobs, ni ellos de él.** `publicar` no lo espera: las imágenes no cambian por el Terraform, y un error en `infra/` no tiene por qué frenar la publicación.
- **`-lockfile=readonly`:** `init` falla si un provider no coincide con los hashes de `.terraform.lock.hcl`, en lugar de agregarlo.
- **Si falla un paso, sigue con los demás**, así el resumen de la corrida muestra los tres ambientes y no solo el primero que falla. Si falla `init`, corta ahí.
- **Es un check obligatorio** de la protección de `main` desde que entra la Lambda de alertas (#29), junto con el de la Lambda: así la protección y el [ADR 0002](0002-estrategia-de-ramas.md) cambian a la vez.

### SonarQube Cloud

Agregado el 2026-12-02, con el issue #20 (observación 4 de la auditoría). Semgrep busca patrones inseguros, pero no mide mantenibilidad: duplicación, complejidad ni code smells ([informe de análisis estático](../informes/analisis-estatico.md#interpretación)). El job `calidad` manda el código a SonarQube Cloud, que lo analiza y le aplica su quality gate. Los umbrales, y cómo se complementa con Semgrep, están en el [informe de análisis estático](../informes/analisis-estatico.md#sonarqube-cloud). Al 2026-12-04 todavía no está activo: falta la cuenta y `SONAR_TOKEN`, y el job pasa sin analizar. Lo que sigue es cómo funciona una vez activado.

- **Qué analiza.** Lo dice `sonar-project.properties`: `src/` (los seis servicios, con sus Dockerfiles) y `serverless/alertas/src`, sin dependencias ni archivos generados, y las pruebas de la Lambda como pruebas. `infra/`, `scripts/` y los workflows quedan afuera por ahora. SonarQube Cloud sabe analizar Terraform, shell y GitHub Actions, pero lo que pidió la auditoría es la mantenibilidad del código, y sumar carpetas es un cambio aparte, con su propia primera medición. El checkout trae todo el historial (`fetch-depth: 0`): SonarQube Cloud usa el blame de git para saber qué es código nuevo.
- **El quality gate es Sonar way, tal cual viene.** El plan Free, el de los repos públicos, no permite quality gates propios: eso queda para los planes Team y Enterprise. Sonar way mira solo el código nuevo y cubre lo que pedía el informe de análisis estático (0 bugs y 0 vulnerabilidades nuevas, duplicación de hasta 3 %). En lugar de un tope de code smells, limita la deuda técnica del código nuevo.
- **La cobertura queda afuera, por ahora.** Sonar way pide 80 % en el código nuevo. Los servicios no tienen pruebas unitarias, y la Lambda mide su cobertura en su job, pero no deja un reporte que SonarQube Cloud pueda leer. Sin reporte, SonarQube Cloud cuenta como no cubiertas todas las líneas ejecutables: cualquier PR con 20 líneas nuevas o más fallaría con 0 %. Por eso cada parte va en `sonar.coverage.exclusions` hasta tener su reporte: así su cobertura no se calcula y la condición no se evalúa. Cuando una parte tenga reporte, sale de la lista y se suma la ruta del reporte en el mismo PR (recomendación 2 del [informe de calidad](../informes/calidad.md#recomendaciones)).
- **Frena en el PR, no en `main`.** En un PR hacia `main`, el scanner espera el resultado del gate (`sonar.qualitygate.wait=true`, hasta 300 s) y falla si no pasa: el job queda en rojo y, cuando sea check obligatorio (paso 9 de "Activar SonarQube Cloud"), frena el merge. En un push a `main` solo sube el análisis, que es la base contra la que se comparan los PRs, sin esperar el gate. En `main` no lo espera por tres motivos:
  - En `main`, el código nuevo sale de la definición del proyecto (los últimos 30 días), no de un cambio. Entra, por ejemplo, lo que se mergeó antes de activar SonarQube Cloud, que nunca pasó por el gate: el de `main` podría fallar por eso, sin que el último merge tenga nada que ver.
  - En el primer análisis de una rama, el gate todavía no está calculado, y con `sonar.qualitygate.wait` el scanner falla igual. En el foro de SonarSource lo reconocieron como un problema abierto.
  - Un job en rojo pone en rojo la corrida de `main`, y el CD no despliega un SHA sin su CI en verde ([ADR 0007](0007-cd.md)).

  Si el análisis de `main` falla, por ejemplo porque SonarQube Cloud no respondió o venció el token, el job falla igual: es un aviso que hay que atender. Se vuelve a correr solo ese job, sin volver a publicar ([runbook](../runbooks/diagnosticar-un-pipeline.md#calidad-sonarqube-cloud)).
- **Cuándo no analiza.** Lo decide el primer paso del job. Si no analiza, el job pasa, con un aviso (`::notice::`) y el motivo en el resumen de la corrida, salvo cuando falta el token con SonarQube Cloud activado:
  - Sin el secret `SONAR_TOKEN`, mientras `SONARQUBE_ACTIVO` esté en `false`, en el `env` del workflow. Así el job puede entrar a `main` antes que la cuenta, y el check se vuelve obligatorio después. Cuando el dueño activa SonarQube Cloud, pasa a `true` con un PR (README, "Activar SonarQube Cloud", paso 10), y desde ahí, sin el token, el job falla con un `::error::`, salvo en un fork: un check obligatorio no puede quedar en verde sin analizar porque se borró el secret. Va en el `env` y no en una variable del repositorio, como `SEMGREP_MAX_WARNINGS`, para que el cambio pase por un PR. Si se suman los PRs de Dependabot (recomendación 4 del [informe de seguridad](../informes/seguridad.md#recomendaciones)), sus PRs no reciben los secrets de Actions: el token se carga también en los de Dependabot.
  - En un PR desde un fork, porque GitHub no les pasa los secrets. Para esos PRs, una guía del foro de SonarSource, escrita por un usuario, propone un segundo workflow con `workflow_run`, que corre con secrets sobre código ajeno. No lo sumamos: el repo no recibe PRs de forks, y ese patrón pide sus propios cuidados.
  - En un PR que no va a `main`, como el #52, porque el plan Free analiza solo la rama principal y los PRs hacia ella. Lo que traen se analiza en el PR que lo lleva a `main`.
- **No frena a `imagenes` ni a `publicar`,** como `infra` y `lambda`: el análisis no cambia las imágenes, y una caída de SonarQube Cloud no tiene por qué frenar una publicación. El merge sí lo va a frenar, cuando sea check obligatorio.
- **Permisos mínimos.** El job tiene solo `contents: read`, el del workflow. El PR lo decora SonarQube Cloud con su app de GitHub (el estado del gate y los hallazgos), no el workflow con el `GITHUB_TOKEN`. `SONAR_TOKEN` llega solo a los dos pasos que lo usan, por `env:`. Lo que no es mínimo es el token: tiene todos los permisos del dueño en SonarQube Cloud (ver "El token es personal").
- **La acción va fijada por SHA.** Es la primera acción de terceros del workflow, y es la oficial de SonarSource. Baja el scanner de `binaries.sonarsource.com` y verifica su firma antes de correrlo. En 2025 tuvo dos vulnerabilidades de inyección (CVE-2025-58178 y CVE-2025-59844, corregidas en la 5.3.1 y en la 6.0.0). La 8.5.1 no está afectada, y el único argumento que recibe sale del paso anterior (`true` o `false`), no del PR.
- **El token es personal.** Con un token guardado, en el plan Free tiene que ser personal: los de organización, que se pueden limitar a un proyecto, son de Team y Enterprise. Un token personal tiene todos los permisos de quien lo genera, y el dueño administra la organización: además de analizar, sirve para cambiar la configuración del proyecto o marcar hallazgos como falsos positivos, que son formas de saltear el gate. Se acepta porque llega solo a los dos pasos que lo usan, los PRs de forks no lo reciben, las acciones van fijadas por SHA y solo los dos integrantes, con escritura en el repo, pueden correr un workflow propio con los secrets. Se genera con vencimiento y se renueva antes de la fecha: vencido, el job falla en los PRs y en `main`. Si se filtra, se revoca en el momento (My Account > Access Tokens, Revoke) y se carga otro. El análisis sin secret, con OIDC, evitaría todo esto: es la mejora siguiente (ver "Alternativas consideradas").
- **El código sale del runner.** El scanner manda a SonarQube Cloud el código que analiza. El repo es público, así que no expone nada nuevo.
- **Merge commit.** SonarQube Cloud recomienda mergear sin merge commit, para que lo mergeado tenga fechas recientes en el blame. Usamos merge commit ([ADR 0002](0002-estrategia-de-ramas.md)), y con nuestras ramas no cambia nada: en un PR, el código nuevo son las líneas que cambia el PR, y en `main` las ramas duran uno o dos días, muy adentro de la ventana de 30.

### Publicación: solo desde main y solo después de los gates de seguridad y de imágenes

Cada job corre en una máquina virtual distinta, así que las imágenes tienen que llegar de alguna forma al job que publica. Se eligió:

- **imagenes** sube los tar como artifact (solo en `push` a `main`, con retención de un día), junto con `SHA256SUMS` y el ID de cada imagen.
- **publicar** los baja, verifica `sha256sum -c` (los mismos bytes que escaneó Trivy) y, después de `docker load`, que el ID de cada imagen sea el que corrió en la prueba de humo. Recién entonces hace login en `ghcr.io` con el `GITHUB_TOKEN` y publica `ghcr.io/ignaciocomp/tero-<servicio>:<SHA completo>`. Cuando subieron las seis, mueve también `:main`. Al final hace `docker logout`.
- **publicar** es el único job con `packages: write`. No hace checkout ni ejecuta código del repositorio: solo carga y sube imágenes.

El resto del workflow tiene solo `contents: read`, y el job de resumen no tiene ningún permiso.

### Tag = SHA del commit (observación 5)

El tag de cada imagen publicada es el SHA completo del commit, y la etiqueta `org.opencontainers.image.revision` lo repite adentro de la imagen. Con eso, de cualquier contenedor que esté corriendo se sabe exactamente qué código tiene, y un despliegue se repite pidiendo el mismo tag (o, mejor, el digest, que el resumen de la corrida lista para cada imagen). `:main` es solo una comodidad que se mueve con cada push: los despliegues deberían referenciar el SHA o el digest.

### Versiones fijadas

Todo lo que el pipeline ejecuta tiene versión fija, salvo las reglas de Semgrep y lo que SonarQube Cloud pone en cada análisis (ver abajo):

| Qué | Versión | Cómo se fija |
|---|---|---|
| `actions/checkout` | v7.0.1 | SHA `3d3c42e5aac5ba805825da76410c181273ba90b1` |
| `actions/upload-artifact` | v7.0.2 | SHA `cf430e030ddbb5b0abf93d22962f4752f3646cd9` |
| `actions/download-artifact` | v8.0.2 | SHA `9000827ccba6bdab643e8b6fd33ac0654aef8333` |
| `SonarSource/sonarqube-scan-action` | v8.5.1 | SHA `70bad232163b09d998ea0707ee80c0ec80798c16` |
| SonarScanner CLI, para SonarQube Cloud | 8.5.0.16571 | La versión que fija la acción, que la baja de `binaries.sonarsource.com` y verifica su firma |
| Gitleaks | `ghcr.io/gitleaks/gitleaks:v8.30.1` | digest `sha256:c00b6bd0aeb3071cbcb79009cb16a60dd9e0a7c60e2be9ab65d25e6bc8abbb7f` |
| Semgrep | `semgrep/semgrep:1.186.0` | digest `sha256:6e1b04340e60e910fbb4ddbf3c857ab0918f064417ad5ac530014ccb3cf8c8f1` |
| Trivy | `aquasec/trivy:0.76.2` | digest `sha256:8f6bb947dbc528902e11f2f5be52f7b519f6a39d5d148f41166f2040499768fb` |
| Node, para Newman | `node:24.22.3-alpine` | digest `sha256:116b800c3754b440ee0aa3ed2f20f5bf3d99a554bfd9adeea09ea8017f6e85f5` |
| Newman | 6.2.3 | `npx newman@6.2.3`, con las dependencias publicadas antes del 2026-11-27 a las 0:00 UTC (`npm_config_before`) |
| Terraform | `hashicorp/terraform:1.16.6` | digest `sha256:bfffc1ded5fbf0a17beaaf22eb4793980abdb19d0761ff6a3a0efb2ab4d9b316`. Los providers, con los hashes de `infra/.terraform.lock.hcl` (`-lockfile=readonly`) |
| actionlint (para validar el workflow) | `rhysd/actionlint:1.7.12` | digest `sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667` |
| Python, para las pruebas de la Lambda de alertas | `python:3.13.18-slim-trixie` | digest `sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7`. Las dependencias, con versión y hash en `serverless/alertas/tests/requirements.txt` (`pip --require-hashes`) |
| Runner | `ubuntu-24.04` | Versión explícita, no `ubuntu-latest` |

- Hay cuatro acciones: las tres de GitHub (`actions/*`) y, desde el #20, la oficial de SonarSource para SonarQube Cloud, la única de terceros. Las cuatro van fijadas por SHA, con la versión en un comentario.
- Las herramientas corren como contenedores con tag y digest. Un tag se puede mover; un digest, no.
- Los contenedores corren con el usuario del runner (`--user`), así no dejan archivos de root en el workspace y git no rechaza el checkout por "dubious ownership". El código se monta de solo lectura.
- Lo que no se fija: los packs de Semgrep, que se bajan del registry en cada corrida (recomendación 4 del [informe de análisis estático](../informes/analisis-estatico.md#recomendaciones)), y, en SonarQube Cloud, los analizadores de cada lenguaje, que el scanner baja de SonarQube Cloud en cada análisis, y las reglas de Sonar way, que actualiza SonarSource. La acción fija solo la versión del scanner. En los dos casos, el resultado puede cambiar sin cambios en el código (ver "Consecuencias").

### Otras decisiones del workflow

- `concurrency` por ref. En un PR, un push nuevo cancela la corrida anterior. En `main` no se cancela la que está corriendo (`cancel-in-progress` solo en PR): cortar una publicación a mitad dejaría `:main` apuntando a imágenes de commits distintos. Pero no hay cola: detrás de la que corre espera una sola, y si llega otro push, la que esperaba se cancela y la reemplaza la nueva. Pasó con el merge del #58: su corrida quedó cancelada, así que ese commit no tiene el CI en verde y el CD no lo despliega.
- `timeout-minutes` en cada job, para que un paso colgado no consuma horas.
- `persist-credentials: false` en cada checkout: el token no queda guardado en `.git/config` mientras corren las herramientas.
- `--metrics=off` en Semgrep: el escaneo no manda datos de uso del repositorio.

## Alternativas consideradas

- **`gitleaks-action`.**
  - A favor: es la forma "oficial" de correr Gitleaks en Actions.
  - En contra: pide una licencia para repositorios de organizaciones, y es código de terceros que corre con acceso al token. El contenedor hace lo mismo con una versión fija.
- **Acciones de terceros para cada herramienta** (`aquasecurity/trivy-action`, `semgrep/semgrep-action`, `docker/build-push-action`, `docker/login-action`).
  - A favor: menos shell en el workflow.
  - En contra: cada una es código ajeno con acceso al token y al workspace, y su tag puede moverse (el caso conocido es `tj-actions/changed-files`, en marzo de 2025). Con `docker run` y `docker push` alcanza.
- **CodeQL.**
  - A favor: análisis semántico más profundo, gratis en repositorios públicos.
  - En contra: no analiza Dockerfiles, es bastante más lento y para subir resultados pide `security-events: write`. Puede sumarse más adelante como complemento.
- **SonarQube Cloud como quality gate.**
  - A favor: mide además duplicación, complejidad y cobertura.
  - En contra: es un servicio externo con cuenta y token, y hoy no hay tests unitarios que den cobertura. El conteo de WARNING de Semgrep es un indicador más acotado, pero corre adentro del pipeline sin dependencias externas.
  - Desde el #20 (2026-12-02) está, pero sumado a Semgrep y no en su lugar: ver [SonarQube Cloud](#sonarqube-cloud).
- **Bloquear también las vulnerabilidades sin parche.**
  - A favor: más estricto.
  - En contra: el build queda rojo sin acción posible, y la salida práctica sería llenar `.trivyignore`, que es peor que reportarlas aparte.
- **Publicar desde el job `imagenes`, en un paso condicionado al push a main.**
  - A favor: no hace falta el artifact.
  - En contra: los permisos se dan por job, no por paso: el job que construye y ejecuta el código del PR tendría `packages: write` también en los PR de ramas del repositorio.
- **Reconstruir las imágenes en el job de publicación.**
  - A favor: más simple.
  - En contra: las imágenes base usan tags que se mueven (ADR 0001), así que lo que se publica podría no ser lo que se escaneó.
- **Un job por servicio (matriz).**
  - A favor: builds en paralelo.
  - En contra: la prueba de humo necesita las seis imágenes juntas, así que habría que pasarlas por artifacts igual. Para seis servicios no compensa.
- **Escanear la imagen a través del socket de Docker.**
  - A favor: no hay que exportarla.
  - En contra: montar el socket le da a un contenedor control total del daemon. Con el tar, además, lo escaneado y lo publicado son los mismos bytes.

Para Newman (2026-11-28, issue #19):

- **La imagen oficial, `postman/newman:6.1.3-alpine`, fijada por digest.**
  - A favor: es la convención del workflow tal cual, no baja nada de npm y tarda un segundo.
  - En contra: corre sobre Node 16 y Alpine 3.18, los dos sin soporte, y suma 41 vulnerabilidades CRITICAL o HIGH con parche a las 25 de Newman. Tampoco tiene el arreglo del reporte JUnit de la 6.2.0: todos los tests salen con el mismo `classname`.
- **`package.json` y `package-lock.json` en `tests/newman`, con `npm ci`.**
  - A favor: el árbol queda fijo, con hashes de integridad, y Trivy `fs` lo escanea en cada corrida.
  - En contra: Trivy `fs` marcaría las 25 de Newman y cortaría el gate de dependencias por algo que no podemos arreglar. Habría que forzar versiones con `overrides` (y la de faker no se puede: de la 5 a la 10 cambia la API que usa `postman-collection`) o cargar `.trivyignore`, que es para otra cosa.
- **`npx newman@6.2.3` sin fecha, o directo en el runner.**
  - A favor: más corto.
  - En contra: las dependencias cambian solas de una corrida a otra. En el runner, además, la versión de Node depende de la imagen del runner, y el comando en Windows sería otro.
- **`--network host`, contra `127.0.0.1:8080`.**
  - A favor: pasa también por el puerto publicado.
  - En contra: el contenedor ve toda la red del host, no solo el stack, y en Docker Desktop depende de la versión. El puerto publicado ya lo prueba la prueba de humo.

Para SonarQube Cloud (2026-12-02, issue #20):

- **Automatic Analysis, sin tocar el workflow.**
  - A favor: no hace falta token ni job: SonarQube Cloud analiza solo cada push y cada PR, también los de forks.
  - En contra: no importa cobertura, así que el gate nunca podría exigirla, y el análisis queda afuera del CI: no aparece en el resumen de la corrida ni sigue sus reglas. Además no convive con el análisis del CI: con los dos prendidos, el del CI falla.
- **El scanner en un contenedor (`sonarsource/sonar-scanner-cli`), fijado por digest, como las demás herramientas.**
  - A favor: sigue la convención del workflow, sin acciones de terceros.
  - En contra: el scanner detecta el PR, su rama y su base con las variables de GitHub Actions y el archivo del evento, que habría que pasarle al contenedor a mano. La acción es la forma que documenta SonarSource, fija la versión del scanner y verifica su firma.
- **Análisis sin secret, con OIDC (`SonarSource/sonarqube-auth-action`).**
  - A favor: no hay token guardado, ni que renovar o revocar. En cada corrida, la acción cambia el token OIDC del job por uno de SonarQube Cloud que dura 30 minutos y solo sirve para analizar el proyecto atado al repo, en lugar de un token con todos los permisos del dueño. Según el blog de SonarSource del 2026-11-18, anda en todos los planes, también en Free.
  - En contra: es muy nueva. La primera versión estable es del 2026-11-02 (v1.0.1), y la publicaron en el marketplace el 2026-11-16. Suma otra acción de terceros y el permiso `id-token: write`, se habilita para toda la organización (Administration > Organization settings > Analysis) y tampoco anda en PRs de forks. Sin la cuenta no la pudimos probar. Es la mejora siguiente: la acción antes del análisis, `id-token: write` en el job y, como ya no hay secret que mirar, la decisión de analizar solo con `SONARQUBE_ACTIVO`.
- **Esperar el gate también en `main`.**
  - A favor: el estado del gate en `main` se vería en el CI.
  - En contra: los tres motivos de [SonarQube Cloud](#sonarqube-cloud): en `main` el gate mira 30 días y no el último cambio, el primer análisis falla sin gate calculado, y un rojo en `main` frena el CD.
- **Exigir cobertura desde ahora.**
  - A favor: es lo que pide Sonar way.
  - En contra: sin reportes, cada PR con 20 líneas nuevas o más fallaría con 0 %. Primero van los reportes.
- **Un tope propio de code smells nuevos, controlado por el job.**
  - A favor: es lo que pide la letra, un máximo de code smells, y el #20, umbrales propios. El plan Free no deja cambiar el gate, pero el job puede leer, con el mismo token, las medidas del código nuevo del PR (`api/measures/component`, con `pullRequest`) y fallar si superan un tope versionado en el workflow, como `SEMGREP_MAX_WARNINGS`.
  - En contra: Sonar way ya limita los code smells del código nuevo con la nota A, que pesa cada uno por lo que cuesta arreglarlo y crece con el tamaño del cambio. Un conteo trata igual un nombre mal puesto que un método de 200 líneas, y el mismo tope es flojo para un PR chico y estricto para uno grande. Además, el PR tendría dos veredictos, el de SonarQube Cloud y el del job, y sería más código con el token, que no se puede probar sin la cuenta. Se revisa con los primeros análisis reales: si la nota A deja pasar smells que no queremos, se suma el tope.

## Consecuencias

### A favor

- Nada llega al registry sin pasar los gates de seguridad y de imágenes, y todo está definido en el repositorio. Los de Terraform y de la Lambda no la frenan: no cambian las imágenes.
- Lo que se publica es exactamente lo que se escaneó y se probó, con verificación de hash y de ID de imagen.
- Cada imagen publicada dice de qué commit sale (tag y etiqueta OCI).
- Un solo job puede escribir en el registry, y no ejecuta código del repositorio.

### En contra, o a tener en cuenta

- **El CI impide el merge.** Sus checks son obligatorios en la protección de `main` (issue #16, ver el [ADR 0002](0002-estrategia-de-ramas.md)): con uno en rojo, GitHub no deja mergear el PR. El registry, además, queda protegido, porque `publicar` corre solo si pasaron los gates de seguridad y de imágenes.
- **El pipeline puede ponerse rojo sin cambios en el código.** La base de Trivy se actualiza todos los días, y los packs de Semgrep se bajan del registry en cada corrida (no tienen versión fija). Para Trivy es lo buscado: una vulnerabilidad nueva con parche tiene que hacer fallar el gate. Para Semgrep, si una regla nueva rompe el gate, se ajusta con un PR. En SonarQube Cloud (desde el #20) tampoco se fijan los analizadores ni las reglas de Sonar way, pero como el gate mira solo el código nuevo, una regla nueva solo puede frenar un PR por las líneas que ese PR cambia.
- **Para que los gates pasen hubo que actualizar dependencias.** Con el código de `5f19eae`, Trivy marcaba 75 vulnerabilidades CRITICAL y HIGH con parche en los `go.mod` de catalog y orders y en el `yarn.lock` de checkout, más las de la biblioteca estándar de Go 1.24 (que ya no recibe parches) y las de starlette y zlib en la imagen de carts. Se subió el builder a Go 1.27, se actualizaron los módulos de Go, el `yarn.lock` de checkout y FastAPI en carts, y carts aplica los parches de Debian en el build. El detalle, con antes y después, está en `docs/informes/seguridad.md`.
- **carts ejecuta `apt-get upgrade` en el build.** Trae parches de Debian que la imagen base todavía no incluye. Hace que dos builds del mismo commit en días distintos puedan diferir, pero la imagen se construye una sola vez por commit y lo que se despliega es esa imagen, por SHA.
- **Dependencias transitivas de Python.** Sin lockfile, Trivy `fs` solo ve las dependencias directas de `requirements.txt`. Las transitivas sí se escanean en la imagen de carts, donde quedan instaladas.
- **Artifact de unos cientos de MB en cada push a main.** Se guarda un día.
- **Actualizar versiones es manual.** Dependabot puede actualizar los SHA de las acciones, pero no los digests de las herramientas, que están en el `env` del workflow.
- **Visibilidad del paquete en GHCR.** La primera publicación crea cada paquete como privado. Si se quieren públicos, hay que cambiarlo una vez en la configuración del paquete.
- **Los logs de diagnóstico** (`docker compose logs`) pueden incluir valores del `.env`; están ocultos por `::add-mask::`.
- **Tiempo.** La primera corrida en GitHub (PR #41, 2026-11-22) tardó unos 4 minutos y medio en total: secretos, SAST y dependencias en paralelo, menos de un minuto; el job de imágenes, que construye las seis sin caché, las escanea y corre la prueba de humo, 2 min 44 s. El tiempo de cada corrida se ve en la pestaña Actions.
- **Terraform baja los providers de AWS y random de `registry.terraform.io` en cada corrida.** Si el registry no responde, `infra` falla aunque el código esté bien, y hay que volver a correrlo.
- **Newman baja de npm en cada corrida** (agregado con el #19): 148 paquetes, unos 15 s. Si el registry de npm no responde, el paso falla sin reporte aunque la aplicación ande, y hay que volver a correrlo.
- **Se aceptan las 25 vulnerabilidades de las dependencias de Newman y las 6 del npm de la imagen de Node**, por lo que dice "Pruebas de integración (Newman)". Se revisan a más tardar el 2026-12-31, con cada versión nueva de Newman o de la imagen de Node, y antes si Newman pasa a leer datos que no son nuestros.
- **Cada corrida de Newman deja un carrito y una orden.** En el CI no importa, porque el stack se baja con `-v`. Contra un ambiente de AWS se acumulan: orders no tiene cómo borrar órdenes. Las de prueba se reconocen por el mail `newman@example.com`.
- **SonarQube Cloud es un servicio externo** (desde el #20). Una vez activado, si no responde, el job `calidad` falla. En un PR frena el merge hasta que se vuelve a correr. En `main` pone la corrida en rojo, y el CD no acepta ese SHA hasta que el job pase: se vuelve a correr solo ese job.
- **El token vence, y tiene todos los permisos del dueño.** Es personal y se renueva antes de la fecha (README, "Activar SonarQube Cloud"). Vencido, el job falla en todos los PRs. Si se filtra, quien lo tenga puede cambiar la configuración del proyecto o marcar hallazgos: se revoca en el momento y se carga otro. El análisis sin secret lo resolvería (ver "Alternativas consideradas").
- **Con SonarQube Cloud activado, un token que falta frena todo.** Si se borra el secret, el job falla en los PRs, salvo los de forks, y en `main`, y el CD no acepta esos SHA hasta que se cargue de nuevo. Es a propósito: el check obligatorio no pasa sin analizar.
- **Los PRs de forks y los que no van a `main` no se analizan.** Pasan en verde, con un aviso. Hoy no hay PRs de forks, y lo que traen los otros se analiza en el PR que lo lleva a `main`.
- **Las excepciones de SonarQube Cloud quedan en SonarQube Cloud.** Un falso positivo o un riesgo aceptado se marca en su interfaz, no en el repo, así que no queda en el historial de git. Por eso cada uno se explica en el PR (ver "Cómo se maneja una excepción").

## Cómo se maneja una excepción

Ninguna excepción se agrega en el mismo PR que la necesita sin explicarla en la descripción del PR.

**Vulnerabilidad con parche que no se puede aplicar todavía:** una entrada en `.trivyignore` con un comentario arriba que diga qué paquete y qué imagen afecta, por qué no se actualiza ahora, por qué el riesgo es aceptable mientras tanto y quién la revisa. Siempre con vencimiento: al pasar la fecha, Trivy deja de ignorarla y el build vuelve a fallar. El caso más probable es que Debian ya haya publicado el parche y la imagen distroless todavía no lo traiga: ahí el vencimiento es corto (una o dos semanas) y la entrada se borra en cuanto la imagen base se actualiza.

```text
# CVE-AAAA-NNNNN: <paquete> <versión> en tero-<servicio>. El parche requiere <cambio>,
# planificado en <bloque o issue>. No usamos <función afectada>. Revisa: <responsable>.
CVE-AAAA-NNNNN exp:2027-01-31
```

**Vulnerabilidad sin parche:** no hace fallar el gate y **no** va en `.trivyignore`. Se registra en la tabla de `docs/informes/seguridad.md`, con su justificación y una fecha de revisión, y el paso de informe la lista en cada corrida. En `.trivyignore` seguiría ignorada después de que salga el parche, hasta su vencimiento: justo cuando más importa que el gate avise (lo marcó la revisión del PR #41). Si una se vuelve explotable en nuestro uso, se mitiga aunque no haya parche (cambiar de imagen base o de dependencia).

**Secreto detectado por Gitleaks:**
1. Si es real, se rota primero. Que el commit se revierta no alcanza: ya quedó en el historial.
2. Solo después, y solo si ya no sirve o es un falso positivo, se agrega su fingerprint a `.gitleaksignore` con un comentario: qué era, cuándo se rotó o por qué es un falso positivo. El fingerprint sale del reporte de Gitleaks (campo `Fingerprint`).

**Hallazgo de Semgrep:**
- Falso positivo: `nosemgrep: <id-de-la-regla>` en esa línea, con un comentario que explique por qué. Nunca un `nosemgrep` sin regla, que apaga todas.
- Riesgo aceptado: un hallazgo real que responde a una decisión escrita en un ADR, con sus alternativas y la mejora prevista. Va con `nosemgrep: <id-de-la-regla>` en esa línea o en la anterior, más un comentario que nombre el ADR. Además se lista en la tabla de riesgos aceptados del [informe de análisis estático](../informes/analisis-estatico.md), con una fecha de revisión. Sin ADR no es un riesgo aceptado: se corrige o entra por el umbral. (Agregado el 2026-11-27, con el primer caso: el TLS sin verificar el certificado de admin, [ADR 0004](0004-tls-y-credenciales-hacia-los-datos.md).)
- WARNING real que no se corrige ahora: entra en el umbral solo si el umbral ya lo cubre. **El umbral no se sube**; se baja cuando se corrigen hallazgos.

**Hallazgo de SonarQube Cloud** (desde el #20):
- Lo normal es corregirlo en el mismo PR: Sonar way mira solo el código nuevo, así que cada hallazgo es del propio PR.
- Falso positivo: se marca en SonarQube Cloud como "False positive" (un issue) o "Safe" (un hotspot), con un comentario que explique por qué. Nunca un `NOSONAR` en el código: apaga todas las reglas de esa línea, como un `nosemgrep` sin regla.
- Riesgo aceptado: "Accept" (un issue) o "Acknowledged" (un hotspot), solo con un ADR que lo respalde, como en Semgrep.
- En los dos casos, la descripción del PR dice qué se marcó y por qué, y el revisor lo aprueba con el resto: así queda en el historial del repo, y no solo en SonarQube Cloud.

## Evidencia

Medido el 2026-11-22 con las mismas imágenes y opciones del workflow:

| Gate | Antes (`5f19eae`) | Después de este cambio |
|---|---|---|
| Secretos, reglas por defecto | 0 (no detecta las contraseñas viejas) | 0 |
| Secretos, con las reglas propias | 10, todos en `56fd8cb` | 0 (los 10 en `.gitleaksignore`) |
| SAST (ERROR/CRITICAL/HIGH) | 0 | 0 |
| Calidad (WARNING/MEDIUM) | 3 | 1 (2 falsos positivos silenciados con `nosemgrep`) |
| Dependencias con parche | 75 | 0 |
| Imágenes con parche | catalog 52, orders 45, checkout 24, carts 4, ui 0, admin 0 | 0 en las seis |
| Sin parche (informativo) | — | 12 CVE de paquetes de Debian, documentadas en `docs/informes/seguridad.md` |
| Prueba de humo | 27 de 27 | 27 de 27 |

Verificado al escribir este ADR, con el código de `5f19eae`:
- `actionlint` 1.7.12 (que incluye shellcheck) no reporta errores en el workflow.
- Los comandos de Gitleaks (sobre todo el historial, 7 commits), Semgrep (630 reglas, 91 archivos) y Trivy (`fs` y `image --input` sobre un tar de `docker save`) se corrieron en local con las mismas imágenes y opciones del workflow.
- Las cuentas por severidad del workflow se probaron con el JSON real de Semgrep, que usa las dos escalas: tenía hallazgos WARNING y MEDIUM.

**Cómo repetirlo** (en Git Bash, desde la raíz del repo):

```bash
# MSYS_NO_PATHCONV=1 evita que Git Bash reescriba las rutas del -v
MSYS_NO_PATHCONV=1 docker run --rm -v "$(pwd -W):/repo:ro" -w /repo rhysd/actionlint:1.7.12 -color .github/workflows/ci.yml
```

**Pruebas de integración (Newman)**, medido el 2026-11-28 en local, con las seis imágenes de `95956df` bajadas de GHCR y el script del paso de `ci.yml` tal cual (solo cambia el nombre de la red de compose):

| Caso | Aserciones que pasan | Código de salida |
|---|---|---|
| Stack completo, dos corridas seguidas | 12 de 12, las dos veces | 0 |
| Copia de la colección que espera 200 en el POST del carrito (da 201) | 11 de 12 | 1 |
| Copia que le manda al carrito otro precio (`unitPrice` 1), como si carts lo guardara mal | 9 de 12: fallan el carrito, el subtotal y la orden | 1 |
| Copia sin ningún test (Newman sale con 0) | 0 de 0 | 1 |
| checkout frenado (`docker compose stop checkout`) | 7 de 12: fallan el checkout, el submit y la búsqueda de la orden | 1 |
| checkout levantado de nuevo | 12 de 12 | 0 |

Trivy 0.76.2, con las opciones del gate de imágenes (CRITICAL y HIGH con parche):

| Qué | Hallazgos |
|---|---|
| `postman/newman:6.1.3-alpine` (la imagen oficial) | 66 (4 CRITICAL): 6 de Alpine 3.18, 35 del npm de la imagen y 25 de las dependencias de Newman |
| `node:24.22.3-alpine` (la que usa el CI) | 6 HIGH, del npm de la imagen; ninguna de Alpine 3.24 |
| Las dependencias de Newman 6.2.3, con la fecha del CI (`trivy fs` sobre un `package-lock.json` armado aparte, como se explica abajo) | 25 (3 CRITICAL), las mismas que en la 6.1.3 |

`actionlint` 1.7.12 no reporta errores en el workflow con los pasos nuevos.

Para la revisión de los riesgos aceptados, las vulnerabilidades de Newman se vuelven a medir así, en Git Bash y desde una carpeta vacía fuera del repo (con la versión y la fecha de `ci.yml`):

```bash
# Un package-lock.json de Newman con la fecha del CI, sin instalar nada ni correr scripts
MSYS_NO_PATHCONV=1 docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$(pwd -W):/w" -w /w \
  node:24.22.3-alpine@sha256:116b800c3754b440ee0aa3ed2f20f5bf3d99a554bfd9adeea09ea8017f6e85f5 \
  npm install --package-lock-only --ignore-scripts --before=2026-11-27T00:00:00Z newman@6.2.3

# Sus dependencias, con las opciones del gate: CRITICAL y HIGH con parche
MSYS_NO_PATHCONV=1 docker run --rm -v "$(pwd -W):/src:ro" -w /src aquasec/trivy:0.76.2 \
  fs --scanners vuln --severity CRITICAL,HIGH --ignore-unfixed .

# La imagen de Node, por digest: Trivy la baja del registry
docker run --rm aquasec/trivy:0.76.2 image --scanners vuln --severity CRITICAL,HIGH --ignore-unfixed \
  node:24.22.3-alpine@sha256:116b800c3754b440ee0aa3ed2f20f5bf3d99a554bfd9adeea09ea8017f6e85f5
```

**SonarQube Cloud (#20)**, verificado el 2026-12-02, antes de crear la cuenta:

- `actionlint` 1.7.12 no reporta errores en los dos workflows. Sobre una copia con dos errores a propósito en el job `calidad`, una variable sin comillas y el título del PR adentro de un `run`, marca los dos (SC2086 y "potentially untrusted") y sale con 1.
- El paso "Decidir si se analiza", sacado de `ci.yml` tal cual y corrido con el mismo bash que GitHub (`bash --noprofile --norc -eo pipefail`):

  | Caso | `SONARQUBE_ACTIVO` | `SONAR_TOKEN` | Resultado |
  |---|---|---|---|
  | PR desde una rama del repo hacia `main` | `false`, como hoy | vacío | No analiza: falta el secret, con el aviso |
  | PR desde una rama del repo hacia `main` | `false` | un valor falso | Analiza y espera el gate |
  | Push a `main` | `false` | vacío | No analiza, con el aviso |
  | Push a `main` | `false` | un valor falso | Analiza sin esperar el gate |
  | PR desde un fork, y desde un fork borrado | `false` | vacío | No analiza: viene de un fork |
  | PR hacia otra rama, como el #52 | `false` | un valor falso | No analiza: el PR no va a `main` |
  | PR hacia otra rama | `false` | vacío | No analiza: falta el secret |
  | PR hacia `main`, push a `main` y PR hacia otra rama | `true` | vacío | Falla, con el `::error::` y el motivo en el resumen |
  | PR desde un fork, y desde un fork borrado | `true` | vacío | No analiza: viene de un fork |
  | PR hacia `main`, push a `main` y PR hacia otra rama | `true` | un valor falso | Igual que con `false` |

  Con `false`, los ocho casos terminan en 0, y con `SONARQUBE_ACTIVO` vacío, también. Con `true`, los tres sin token que no vienen de un fork terminan en 1, con `detalle=falta SONAR_TOKEN`, y los otros cinco, en 0. En ningún caso el valor del token aparece en la salida, en `GITHUB_OUTPUT` ni en el resumen.
- Los dos pasos que escriben el resultado, el del job y la fila de `resumen`, con cada combinación: pasó, falló, falló porque falta el token, no corrió, sin analizar y `main` sin esperar el gate. Con un `report-task.txt` de ejemplo, el resumen trae el link al análisis; sin el archivo, no lo pone.
- `sonar-project.properties`, contra los archivos versionados y con las reglas de comodines de Sonar: los valores son ASCII y no hay claves repetidas. De los 93 archivos de `src/` y `serverless/alertas/src`, se excluyen 6 (los dos `package-lock.json`, los dos `go.sum`, el `yarn.lock` y el Yarn vendorizado de checkout) y quedan 87 como código: 33 de TypeScript, 15 de Go, 10 de Python, 6 Dockerfiles y configuración. Los 9 de `serverless/alertas/tests` van como pruebas, ninguno en los dos lados, y los 87 de código están en `sonar.coverage.exclusions`.
- Semgrep 1.186.0, con las opciones del CI: 745 reglas sobre 187 archivos y 2 hallazgos, los mismos que ya tenía `main` (`yarn-missing-minimal-age-gate`, MEDIUM, y `aws-lambda-x-ray-tracing-not-active`, INFO). Pasa el gate.
- Gitleaks 8.30.1 sobre el working tree, con `.gitleaks.toml` y `.gitleaksignore`: sin hallazgos. En una copia de `sonar-project.properties` con un token falso, la regla `sonar-api-token` lo marca: si alguien escribe el token en el archivo, el gate de secretos lo frena.
- La parte de lectura del comando que suma el check obligatorio (README, "Activar SonarQube Cloud", paso 9) arma la lista con los seis checks de hoy más `Calidad (SonarQube Cloud)`, todos con `app_id` 15368, y `strict: false`.

**Falta probarlo con la cuenta:** el análisis real, que las claves de `sonar-project.properties` sean las que propone SonarQube Cloud y que un PR que no pasa el gate quede bloqueado. Son los pasos 7 a 9 de "Activar SonarQube Cloud", en el README, y su evidencia va acá, con el PR del paso 10. Al 2026-12-04 siguen sin hacer, y el #20 queda abierto.
