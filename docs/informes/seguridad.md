# Informe de seguridad

- **Fecha:** 2026-11-22
- **Código analizado:** `main` en `5f19eae` (antes) y la rama `ci/seguridad-y-build` con las correcciones (después).
- **Actualizado:** 2026-11-27, con los hallazgos de la revisión manual que resolvió el PR del #18; 2026-11-28, con el Redis de la nube del PR #44 y con la Lambda de alertas del #29; 2026-12-01, con la vulnerabilidad de `cross-spawn` que puso en rojo el gate de dependencias; 2026-12-02, con el ALB interno del #49, que en el Learner Lab deja a admin sin llegar a catalog; y 2026-12-04, con las alertas de Dependabot y las dependencias de desarrollo que el gate no mira.
- **Herramientas:** Gitleaks 8.30.1, Trivy 0.76.2 y Semgrep 1.186.0, con las mismas versiones y opciones que el pipeline (ver el [ADR 0003](../adr/0003-ci-y-quality-gates.md)).

## Resumen

| Control | Antes | Después | Qué se hizo |
|---|---|---|---|
| Secretos en el historial, reglas por defecto de Gitleaks | 0 | 0 | Nada: las reglas por defecto no ven las contraseñas viejas |
| Secretos con las reglas propias | 10, todos en `56fd8cb` | 0 | Ya estaban rotadas (PR #1). Quedan como excepción por fingerprint |
| Dependencias CRITICAL/HIGH con parche (Trivy sobre el repo) | 75 | 0 | Actualización de los módulos de Go y del `yarn.lock` de checkout |
| Imágenes CRITICAL/HIGH con parche (Trivy sobre cada imagen) | 125 | 0 | Go 1.27, dependencias, FastAPI en carts y parches de Debian |
| CRITICAL/HIGH sin parche publicado (informativo) | — | 12 CVE | Justificadas en este informe. El gate falla apenas tengan parche |
| Semgrep ERROR (gate de seguridad) | 0 | 0 | — |
| Semgrep WARNING/MEDIUM (quality gate) | 3 | 1 | 2 falsos positivos silenciados; 1 recomendación pendiente |

Las 125 de imágenes se reparten así: catalog 52, orders 45, checkout 24 y carts 4. ui y admin no tenían ninguna.

## Secretos (Gitleaks)

Con las reglas por defecto, Gitleaks no encuentra nada en el historial. Eso es engañoso: el commit inicial `56fd8cb` tenía contraseñas escritas en `docker-compose.yml` y en `src/admin/src/app.ts` (`retailpassword`, `admin`, `change-me-in-production`). Son de baja entropía, así que no se parecen a un token y las reglas por defecto las pasan por alto.

Por eso `.gitleaks.toml` suma seis reglas propias:
- una clave con `password` o `secret` y un valor literal en `docker-compose*.yml` o `.env.example`;
- una línea `requirepass` o `masterauth` de Redis con valor literal, en un `redis.conf` o en el `configs` del compose, donde la clave va separada por un espacio y la regla anterior no la ve. Un `--requirepass` en el `command` del compose no lo ve ninguna de las reglas propias;
- un valor por defecto literal en TypeScript o JavaScript (`process.env.X_PASSWORD || 'admin'`);
- en Go, un default literal en `getenv("X_PASSWORD", "valor")`;
- en Go, un default literal en un tag `env:"X_PASSWORD,default=valor"`;
- en Python, un default literal en `os.getenv("X_PASSWORD", "valor")` o en `os.environ.get(...)`, con comillas simples o dobles.

Con esas reglas aparecen los 10 hallazgos de `56fd8cb`, y ninguno en el código actual. Una contraseña nueva también se detecta: se probó en una copia del repo con `POSTGRES_PASSWORD: algoreal123` en el compose y con `os.getenv("CART_POSTGRES_PASSWORD", "admin")` en carts. La regla de Python se agregó en la revisión del PR #41: hasta ahí, una contraseña por defecto en el código de carts no la detectaba ninguna regla.

Esas contraseñas se rotaron y salieron del código en el PR #1, y hoy los valores salen del `.env`, que no se versiona. Siguen en el historial público, y reescribirlo no las vuelve secretas. Por eso cada hallazgo está en `.gitleaksignore` **por fingerprint** (commit, archivo, regla y línea): la excepción vale solo para ese commit. La misma contraseña en cualquier otro commit vuelve a frenar el pipeline.

## Dependencias (Trivy sobre el repo)

| Archivo | Hallazgos | Paquetes principales |
|---|---|---|
| `src/catalog/go.mod` | 29 (3 CRITICAL) | `pgx/v5` 5.6.0, `grpc` 1.73.0, `x/crypto` 0.45.0, `x/net` 0.47.0, `x/text`, `otel`, `klauspost/compress` |
| `src/orders/go.mod` | 22 (2 CRITICAL) | `pgx/v5` 5.6.0, `x/crypto` 0.41.0, `x/net` 0.43.0, `x/text` |
| `src/checkout/yarn.lock` | 24 (1 CRITICAL) | `proxy-addr` 2.0.7, `multer` 2.0.1 (8 CVE), `body-parser`, `path-to-regexp`, `lodash`, `js-yaml`, `minimatch`, `brace-expansion`, `glob` |
| `package-lock.json` de ui y admin | 0 | — |

Todas tenían versión corregida, así que ninguna se aceptó como excepción.

### Dependencias de desarrollo

Trivy `fs` no informa por defecto las dependencias de desarrollo de `yarn.lock` y `package-lock.json` (para eso existe `--include-dev-deps`), así que el gate de dependencias mira solo lo que llega a producción. Lo dejamos así a propósito: las de desarrollo (`@nestjs/cli`, `webpack`, `typescript`) corren solo en la etapa de build, y la imagen final de checkout se arma después de `yarn workspaces focus --production`. Esa imagen pasa además por Trivy `image`.

Las de desarrollo las ve Dependabot. Al 2026-12-04 son 23 de sus 39 alertas abiertas, todas en el `yarn.lock` de checkout: 12 HIGH, 5 MEDIUM y 6 LOW. Las 12 HIGH son `fast-uri` (8), `browserslist`, `glob` 11.0.1, `tmp` y `serialize-javascript`. `fast-uri` y `browserslist` (9 de las 12) se pueden subir con `yarn up -R`, dentro de sus rangos. Las otras 3 no: `@nestjs/cli` fija `glob` en 11.0.1, `external-editor` pide `tmp` ^0.0.33 y `terser-webpack-plugin` pide `serialize-javascript` ^6.0.2, y el parche está fuera de esos rangos. Para esas hace falta `resolutions` en `package.json` o una versión nueva de `@nestjs/cli`.

- **Hallazgo:** el gate de dependencias no ve las vulnerabilidades de las herramientas de build. No llegan a la imagen, pero corren en el CI y en las máquinas del equipo.
- **Recomendación:** subir `fast-uri` y `browserslist` con `yarn up -R`, en un PR aparte, y decidir `resolutions` para las otras tres. Se revisan a más tardar el 2026-12-31, con la tabla de vulnerabilidades sin parche.

## Imágenes (Trivy sobre cada imagen)

- **catalog y orders:** además de los módulos, la biblioteca estándar de Go 1.24.13 tenía 23 CVE HIGH. Go 1.24 ya no recibe parches, así que se pasó el builder a `golang:1.27-trixie` (Go 1.27.4).
- **checkout:** los mismos paquetes del `yarn.lock`, que llegan a `node_modules` de producción.
- **carts:** `starlette` 0.38.6 (3 HIGH) y `zlib1g` (CVE-2026-85091). Debian ya publicó el parche de zlib, pero la imagen `python:3.12-slim-trixie` todavía no lo trae.
- **ui y admin:** ninguna.

## Remediaciones

| Archivo | Cambio | Por qué |
|---|---|---|
| `src/catalog/Dockerfile`, `src/orders/Dockerfile` | `golang:1.24-trixie` → `golang:1.27-trixie` | 23 CVE de la biblioteca estándar de Go 1.24, que ya no tiene soporte |
| `src/catalog/go.mod` y `go.sum` | `pgx/v5` 5.9.0, `grpc` 1.83.2, `otel` 1.44.0, `x/net` 0.62.0, `x/crypto` 0.58.0, `klauspost/compress` 1.18.7 y dependencias que arrastran | 29 CVE. La directiva `go` pasa a 1.26 porque lo piden `x/net` y `grpc`. No hubo que cambiar código |
| `src/orders/go.mod` y `go.sum` | `pgx/v5` 5.9.0, `x/crypto` 0.58.0, `x/net` 0.62.0 | 22 CVE |
| `src/checkout/yarn.lock` | `yarn up -R` de los paquetes vulnerables y de los `@nestjs/*` que los fijaban, dentro de los rangos de `package.json` | 24 CVE. `package.json` no cambia y `yarn install --immutable` sigue pasando |
| `src/cart/requirements.txt` | `fastapi` 0.115.0 → 0.165.0, `starlette` 1.10.0 fijada y `prometheus-fastapi-instrumentator` 7.0.0 → 8.1.0 | La versión 7 del instrumentador limitaba starlette a menos de 1.0 |
| `src/cart/Dockerfile` | `apt-get update && apt-get upgrade` en la etapa final | Trae los parches de Debian que la imagen base todavía no incluye (zlib) |

Después de los cambios, la prueba de humo pasa las 27 pruebas con las imágenes nuevas.

### Una vulnerabilidad nueva en `cross-spawn` (2026-12-01)

El 2026-11-28, `cross-spawn` publicó la 7.1.0 con el advisory GHSA-ghv9-86vm-4v8m (CVE-2026-137199): en Windows, no escapaba bien los argumentos de los archivos `.bat` y `.cmd`, y se podían inyectar comandos. La base de advisories de GitHub lo sumó el 2026-11-30 a las 23:58 (hora de Uruguay), como CRITICAL. checkout tenía la 7.0.6, que llega por `rimraf` → `glob` → `foreground-child`. Como `rimraf` es dependencia de producción, también estaba en la imagen.

El #67 y el #68 se mergearon el 2026-12-01 a las 22:05, con el gate en verde: como PRs lo habían pasado a las 00:07, con una base de Trivy que todavía no tenía el advisory, y el CI no volvió a correr hasta esos merges. En `main`, el gate de dependencias falló en los dos (80ddaa5 y af0ae88), aunque ninguno de los dos cambios trajo la vulnerabilidad. Es lo que prevé el [ADR 0003](../adr/0003-ci-y-quality-gates.md): el pipeline puede ponerse rojo sin cambios en el código. Las imágenes de esos dos merges no se publicaron, así que lo más nuevo que podía desplegar el CD era `d5e3f82`, el merge del #66. El #69, que se abrió después y solo cambia documentación, tampoco se podía mergear.

`cross-spawn` se subió a la 7.1.2 con `yarn up -R cross-spawn`, dentro del rango `^7.0.6` que pide `foreground-child`. En el `yarn.lock` cambia solo su entrada, y `package.json` queda igual. Trivy da como corregida la 7.1.0, pero la 7.1.1 corrige otra inyección de comandos que la 7.1.0 dejaba abierta: la CVE-2026-137197 (GHSA-w3gc-668g-rf8f), HIGH según el advisory de `cross-spawn`. Todavía no está en la base de advisories de GitHub, así que con la 7.1.0 el gate volvería a fallar cuando llegue. La 7.1.2, además, corrige una regresión de la 7.1.0. El paquete de npm tiene el mismo código que el tag `v7.1.2` del repositorio de `cross-spawn`, y no tiene scripts de instalación.

En Linux, donde corren los contenedores y el CI, la falla no se puede explotar, y la versión nueva se comporta igual que la anterior: todo lo que cambia está en código que solo corre en Windows. Aun así, no correspondía una excepción en `.trivyignore`, que es para los parches que todavía no se pueden aplicar: este se podía aplicar sin tocar nada más.

Es el caso al que apunta la recomendación 4: Dependabot avisa cuando una vulnerabilidad entra a la base de advisories de GitHub, sin esperar a un push. Está hecho en parte: el repo tiene prendidas las alertas de Dependabot (las primeras son del 2026-12-02), pero no los PRs automáticos de actualización, y no hay `.github/dependabot.yml`. Al 2026-12-04 hay 39 alertas abiertas, ninguna CRITICAL. Las 12 HIGH son dependencias de desarrollo de checkout, que no llegan a la imagen ([Dependencias de desarrollo](#dependencias-de-desarrollo)). Las 16 de producción son MEDIUM (10) o LOW (6) y quedan debajo del umbral del gate: `pgx` en catalog y orders, `otel` en catalog, y `qs`, `uuid`, `glob` y `minimatch` en checkout.

## Vulnerabilidades sin parche

El gate falla con las CRITICAL y HIGH que **tienen** parche (`--ignore-unfixed`). Las que no tienen parche no lo hacen fallar: el paso de informe del pipeline las lista en cada corrida, y acá quedan registradas con su justificación y una fecha de revisión. Todas son paquetes del sistema operativo de las imágenes base (Debian 13).

No van en `.trivyignore`. Al principio estaban también ahí, y en la revisión del PR #41 apareció el problema: una entrada en `.trivyignore` ignora la CVE aunque salga el parche, así que hasta el vencimiento el gate habría pasado con una vulnerabilidad que ya tenía arreglo. `.trivyignore` queda solo para las que tienen parche y todavía no se pueden aplicar (hoy, ninguna: las dos de OpenSSL de la sección siguiente estuvieron del 2026-12-04 al 2026-12-06).

| CVE | Paquete | Imágenes | Por qué se acepta | Revisión |
|---|---|---|---|---|
| CVE-2026-76642, 78408, 78409, 78410 | util-linux 2.41.5 | carts | Fallas en helpers de `mount` y `nsenter`; el contenedor corre sin root, sin bits setuid y no monta nada | 2026-12-31 |
| CVE-2026-54369 | libacl1 2.3.2 | carts | La aplicación no usa ACLs y corre sin privilegios | 2026-12-31 |
| CVE-2025-69720 | ncurses 6.5 | carts | El servicio no usa terminal ni procesa terminfo externo | 2026-12-31 |
| CVE-2026-119373, 119374, 119379 | libsqlite3-0 3.46.1 | carts | carts usa PostgreSQL o memoria, no SQLite | 2026-12-31 |
| CVE-2026-16742 | libsystemd0 / libudev1 257 | carts | La falla es de `systemd-homed`, que no corre en el contenedor | 2026-12-31 |
| CVE-2026-9538 | perl-base 5.40.1 | carts | Debian no lo va a parchear por ahora; la aplicación no ejecuta Perl ni abre archivos tar | 2026-12-31 |

Cuando Debian publique un parche, el gate falla en la corrida siguiente, porque la vulnerabilidad deja de estar "sin parche". En carts el parche entra en el próximo build, por el `apt-get upgrade`. En ui, admin y checkout hay que esperar a que se reconstruya la imagen distroless, que el build trae con `--pull`. Si mientras tanto hace falta que el pipeline pase, la CVE va a `.trivyignore` con un vencimiento corto y se saca cuando la imagen base trae el parche. La imagen de carts concentra casi todas porque es la única que no es distroless (no hay distroless con Python 3.12; ver ADR 0001).

### Excepciones en `.trivyignore`

El 2026-12-04 pasó lo que describe el párrafo anterior. Debian publicó el parche de OpenSSL (`libssl3t64` 3.5.10-1~deb13u1) para la CVE-2026-124709, que estaba en esta tabla, y para la CVE-2026-107494, nueva. El gate de imágenes empezó a fallar en ui, checkout y admin, que la traen de `gcr.io/distroless/nodejs22-debian13` y no tienen `apt` para actualizarla. carts ya trae el parche, por su `apt-get upgrade`. Las dos son DoS en QUIC, y los servicios sirven HTTP/1.1 sobre TCP, sin QUIC: el riesgo es el mismo que se aceptaba antes del parche. Por eso fueron a `.trivyignore` con vencimiento el 2026-12-11. El 2026-12-06, la imagen distroless nueva (`gcr.io/distroless/nodejs22-debian13@sha256:df9874dc…`) ya traía el parche: Trivy 0.76.2 no le encuentra ninguna HIGH ni CRITICAL. Ese día se sacaron las dos entradas en el [#76](https://github.com/ignaciocomp/tero-devops/pull/76): su CI reconstruye ui, checkout y admin con `--pull` sobre la imagen nueva, y el gate de imágenes es el que confirma que el parche llegó.

## Análisis estático (Semgrep)

Ningún hallazgo ERROR. Los detalles, con los dos falsos positivos y la recomendación pendiente, están en el [informe de análisis estático](analisis-estatico.md). Hay además riesgos aceptados silenciados con `nosemgrep`: desde el #18, el TLS sin verificar el certificado de admin, y desde el #44, los listeners HTTP y los access logs de los ALB. Están listados en la [tabla de riesgos aceptados](analisis-estatico.md#riesgos-aceptados) de ese informe.

## Lambda de alertas (#29)

La función `tero-<ambiente>-alertas` lee el estado de ECS y los logs de los servicios, y manda avisos por mail ([ADR 0006](../adr/0006-lambda-de-alertas.md)). Lo que se miró, desde la seguridad:

| Tema | Cómo queda |
|---|---|
| Permisos | En el Learner Lab corre con `LabRole`, que tiene permisos casi de consola: no se pueden crear roles. En cuenta propia, Terraform crea un rol con ocho acciones: escribir sus logs, leer los de los seis servicios (`logs:FilterLogEvents`), mirar esos servicios y sus tareas en ECS (`DescribeServices`, `ListTasks` limitado al cluster, `DescribeTasks` y `DescribeTaskDefinition`) y publicar en el tópico de avisos. Ninguna escribe en ECS ni lee secretos |
| Entrada | Solo SNS, desde el tópico de las alarmas: el permiso de la función tiene `source_arn`. El mensaje se trata como datos. Los grupos de logs salen de la configuración de Terraform, no del mensaje, y del mensaje solo se usa el nombre del servicio para leer su estado en ECS, siempre en el cluster del ambiente |
| Salida | Un solo tópico, `tero-<ambiente>-avisos`. La función va fuera de la VPC y no acepta conexiones: solo llama a las APIs de AWS |
| Datos en el aviso | Extractos de los logs: método, path, status y error. Los ids de los clientes se tapan en los paths (`/carts/:cliente/...`), y la query string se saca. Los logs no llevan secretos ni cuerpos de los requests. La función no registra el `UnsubscribeUrl` ni la firma del evento de SNS |
| Tópicos sin KMS | CloudWatch publica en los dos tópicos y no puede hacerlo con la clave de AWS (`aws/sns`). El de avisos es un riesgo aceptado, con revisión el 2026-12-31 ([ADR 0006](../adr/0006-lambda-de-alertas.md#riesgo-aceptado-el-tópico-avisos-sin-kms)) |
| El mail crudo del respaldo | El JSON que manda `on_failure` trae el `UnsubscribeUrl` de la suscripción de la Lambda. Si alguien lo abre, la Lambda deja de recibir las alarmas: lo detecta la alarma `alarmas-sin-entregar`, y `terraform apply` vuelve a crear la suscripción. El runbook pide no abrir esos links |
| Dependencias | El zip no lleva dependencias: usa el boto3 del runtime. Las de las pruebas van con versión y hash en `serverless/alertas/tests/requirements.txt`, que Trivy `fs` escanea: 12 paquetes, 0 vulnerabilidades el 2026-11-28 |
| Secretos | Gitleaks, con las reglas de `.gitleaks.toml`, no encuentra nada en el árbol con el cambio. Las credenciales de las pruebas son falsas (`testing`), y Stubber no deja que ninguna llamada llegue a AWS |

## Hallazgos de la revisión manual

Estos problemas no los detecta ninguna de las herramientas, pero aparecieron al leer el código y al operar el stack:

| Hallazgo | Riesgo | Recomendación |
|---|---|---|
| `retail_user` es superusuario de PostgreSQL (lo crea `POSTGRES_USER`) y lo usan catalog, carts, orders y admin | Un servicio comprometido puede leer y borrar todas las bases | Un usuario por servicio, con permisos solo sobre su base |
| Redis sin contraseña | Hoy solo se llega desde la red interna de compose (PR #3), pero en la nube no alcanza | Autenticación y TLS en el Redis de la nube. **Del lado de la app, resuelto en el #18:** Redis pide contraseña en compose, y checkout la usa y se conecta con TLS si la URL es `rediss://`. **En la nube, resuelto en el #44:** ElastiCache es un replication group con AUTH y TLS, que solo acepta a checkout, y checkout se conecta con `rediss://` y la contraseña de Secrets Manager |
| catalog expone `/chaos/*` sin autenticación (`src/catalog/middleware/chaos.go`): agrega latencia, errores o marca el servicio como caído | Cualquiera que llegue a catalog puede degradar el servicio | No exponer catalog fuera de la red interna; deshabilitarlo o protegerlo en producción. **En la nube, acotado en el #49:** en el Learner Lab se llega a catalog por el ALB interno, que ahora acepta solo a ui y checkout. Ya no llegan admin, que está expuesto en el 8081, ni carts ni orders. En el código sigue pendiente |
| catalog (`/topology`) y el controlador raíz de checkout (`src/checkout/src/app.controller.ts`) devuelven el endpoint de la base y la URL de Redis | Exposición de detalles de infraestructura | Quitarlos o protegerlos. **Resuelto en el #18:** devuelven solo el tipo de persistencia |
| `sslmode=disable` fijo en catalog (`src/catalog/repository/repository.go`) y orders (`src/orders/main.go`) | Conexión a la base sin TLS. RDS con PostgreSQL 16 exige TLS, así que en la nube ni siquiera conectaría | Hacerlo configurable (issue #18). **Resuelto en el #18:** `sslmode` configurable en los cuatro servicios con base, `require` por defecto, y compose exige TLS como RDS. `require` cifra, pero no verifica el certificado del servidor: es un riesgo aceptado ([ADR 0004](../adr/0004-tls-y-credenciales-hacia-los-datos.md)) |
| El DSN de catalog y orders se arma con `fmt.Sprintf` sin escapar la contraseña | Una contraseña con espacios o comillas rompe la conexión | Armarlo con escape, o con los parámetros del driver. **Resuelto en el #18:** se arma como URL, con el usuario y la contraseña escapados. catalog además relee la contraseña tal cual, porque `go-envconfig` cambiaba los `$` |
| catalog (`src/catalog/httputil/error.go`) y orders (`createOrder` en `src/orders/main.go`) le devuelven al cliente el mensaje del driver cuando falla la base, con el usuario, la base y la dirección del servidor (encontrado en la revisión del #18) | Exposición de detalles de infraestructura a quien llegue a la tienda | Responder un mensaje fijo y dejar el detalle en el log. Pendiente |

Riesgos aceptados por el #18, con su justificación en el [ADR 0004](../adr/0004-tls-y-credenciales-hacia-los-datos.md): las conexiones a la base usan `sslmode=require`, que cifra pero no verifica el certificado del servidor, y desde el #44 también la tarea de `psql` del primer apply (se revisó el 2026-11-29, antes de la primera corrida del CD que llega a Prod, y se mantiene en el Learner Lab; se vuelve a revisar a más tardar el 2026-12-31), y en local y en el CI la base usa el certificado de prueba de la imagen `postgres:16`, cuya clave es pública.

Riesgos aceptados por el #19, con su justificación en el [ADR 0003](../adr/0003-ci-y-quality-gates.md#pruebas-de-integración-newman): Newman, que corre las pruebas de integración en el CI, trae en sus dependencias 25 vulnerabilidades CRITICAL o HIGH con parche (`handlebars`, `node-forge`, `lodash`, `flatted`, `underscore` y `@faker-js/faker`), que fijan con versión exacta los paquetes de Postman, y la imagen `node:24.22.3-alpine` en la que corre suma 6 HIGH del npm que trae adentro (`brace-expansion` y `undici`). No llegan a ninguna imagen de Tero: Newman corre solo en el CI y en las máquinas del equipo, contra nuestro stack. Se revisan a más tardar el 2026-12-31, y antes si sale una versión nueva de Newman o de la imagen de Node 24.

## Recomendaciones

1. Hacer obligatorios los checks del CI en la protección de `main` (issue #16), para que ningún merge saltee los gates. **Hecho en el #16:** seis jobs del CI son checks obligatorios de `main`, con una aprobación y sin excepción para administradores ([ADR 0002](../adr/0002-estrategia-de-ramas.md)). El de SonarQube Cloud se suma cuando se active.
2. Corregir los hallazgos de la revisión manual antes de desplegar en la nube: usuarios por servicio, TLS hacia la base, Redis con autenticación y los endpoints de diagnóstico fuera del alcance público. El #18 resolvió TLS hacia la base, la contraseña de Redis del lado de la app y `/topology`, y el #44, el ElastiCache con AUTH y TLS. Faltan los usuarios por servicio, `/chaos/*` (desde el #49, en el Learner Lab solo llegan a catalog ui y checkout) y los mensajes del driver en los errores de catalog y orders.
3. Agregar un lockfile para carts (por ejemplo `pip-compile --generate-hashes`), así el escaneo del repo también ve las dependencias transitivas. Hoy solo se ven en la imagen.
4. Sumar Dependabot (acciones, módulos de Go, npm y pip) para recibir PRs de actualización antes de que el gate frene el pipeline. **Hecho en parte:** las alertas están prendidas (39 abiertas al 2026-12-04). Faltan los PRs de actualización y `.github/dependabot.yml`, y atender las de desarrollo que el gate no ve ([Dependencias de desarrollo](#dependencias-de-desarrollo)).
5. Revisar la tabla de vulnerabilidades sin parche antes del 2026-12-31. Si antes sale un parche, el gate lo avisa solo. Las de Newman, en cambio, no las ve ningún gate: se vuelven a medir a mano, con los comandos de la evidencia del ADR 0003.
6. Sacar `rimraf` y el script `prebuild` de checkout. Yarn 4 no corre `prebuild` antes de `build`, así que el build no lo usa, y es lo único que lleva `cross-spawn` a la imagen. En el `yarn.lock` seguiría, por `@nestjs/cli`, como dependencia de desarrollo.

## Cómo repetirlo

En Git Bash, desde la raíz del repo (`MSYS_NO_PATHCONV=1` evita que Git Bash reescriba las rutas):

```bash
# Secretos en todo el historial
MSYS_NO_PATHCONV=1 docker run --rm -v "$(pwd -W):/repo:ro" -w /repo -e HOME=/tmp \
  -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0=/repo \
  ghcr.io/gitleaks/gitleaks:v8.30.1 git --config .gitleaks.toml --gitleaks-ignore-path .gitleaksignore --redact .

# Dependencias del repo: CRITICAL y HIGH con parche
MSYS_NO_PATHCONV=1 docker run --rm -v "$(pwd -W):/src:ro" -w /src aquasec/trivy:0.76.2 \
  fs --scanners vuln --severity CRITICAL,HIGH --ignore-unfixed --ignorefile .trivyignore --exit-code 1 .
```

El escaneo de imágenes y el de Semgrep están en el workflow (`.github/workflows/ci.yml`), con las mismas imágenes y opciones.
