# Tero

Tero es una tienda en línea basada en microservicios. Permite explorar un catálogo de productos por categoría, gestionar un carrito de compras, realizar el checkout y consultar órdenes. Incluye un panel de administración para gestionar productos y ver órdenes.

> Los nombres técnicos (servicios `catalog`, `carts`, `orders`, `checkout`, variables `RETAIL_*`, usuario de base de datos `retail_user`) se mantienen tal como los dejó el equipo de desarrollo original.

## Qué resolvimos de la auditoría

Las seis observaciones preliminares del auditor, qué las resuelve y dónde está la evidencia.

| Observación | Qué hicimos | Evidencia |
|---|---|---|
| Las contraseñas de la base y del panel de administración están en archivos del repo | Salieron del código y se rotaron: siguen en el historial público (`56fd8cb`), como excepción de Gitleaks por fingerprint. En compose, los valores salen del `.env`, que no se versiona. En AWS, de Secrets Manager, con claves que no quedan en el estado de Terraform. Gitleaks revisa todo el historial en cada PR, con seis reglas propias | [#1](https://github.com/ignaciocomp/tero-devops/pull/1), [informe de seguridad](docs/informes/seguridad.md#secretos-gitleaks), [ADR 0004](docs/adr/0004-tls-y-credenciales-hacia-los-datos.md) y [ADR 0008](docs/adr/0008-terraform-y-estado.md) |
| Las imágenes se construyen en un solo paso, sobre imágenes completas, y corren como root | Multi-stage, sobre imágenes mínimas (distroless en cinco servicios y `python:3.12-slim-trixie` en carts) y sin root. Trivy escanea cada imagen antes de publicarla | [#2](https://github.com/ignaciocomp/tero-devops/pull/2), [ADR 0001](docs/adr/0001-imagenes-de-contenedor.md) y [Integración continua](#integración-continua) |
| La base y Redis se publican en puertos del host | En compose no publican puertos, y ui y admin se publican solo en `127.0.0.1`. En AWS no tienen acceso público: solo les llegan los servicios que los usan, por security group, y con TLS | [#3](https://github.com/ignaciocomp/tero-devops/pull/3), [Red y puertos](#red-y-puertos), las 8 pruebas de red de la prueba de humo y el [ADR 0004](docs/adr/0004-tls-y-credenciales-hacia-los-datos.md) |
| No hay pruebas automatizadas, ni análisis de código ni de dependencias | Cada PR pasa por Gitleaks, Semgrep, Trivy (dependencias e imágenes), la prueba de humo, Newman, `terraform test` y las pruebas de la Lambda. Seis de esos jobs son obligatorios para mergear. SonarQube Cloud suma su quality gate sobre el código nuevo cuando el dueño lo active ([#20](https://github.com/ignaciocomp/tero-devops/issues/20)) | [ADR 0003](docs/adr/0003-ci-y-quality-gates.md), los informes de [calidad](docs/informes/calidad.md) y de [análisis estático](docs/informes/analisis-estatico.md) |
| No se sabe qué versión corre ni se puede repetir un despliegue | Cada imagen lleva el SHA de su commit y se promueve igual de Dev a Prod. La infraestructura es Terraform, con un estado por ambiente. El CD despliega solo un SHA de `main` con el CI en verde, con Newman como gate entre ambientes y rollback al SHA anterior | [ADR 0007](docs/adr/0007-cd.md), con sus primeras corridas, [ADR 0008](docs/adr/0008-terraform-y-estado.md) y [Entrega continua](#entrega-continua-cd) |
| Hay servicios que exponen métricas, pero nadie las recolecta ni las mira | CloudWatch junta las métricas de ECS, del ALB, de RDS y de ElastiCache, y los logs JSON de los seis servicios. Hay un dashboard, dos alarmas con su runbook y una Lambda que manda cada alarma con contexto. Los `/metrics` que exponen catalog, carts y orders siguen sin recolectarse: el ADR 0009 dice por qué | [ADR 0009](docs/adr/0009-observabilidad.md), [ADR 0006](docs/adr/0006-lambda-de-alertas.md), los runbooks de [5xx](docs/runbooks/alarma-5xx.md) y de [memoria](docs/runbooks/alarma-memoria.md), y el [informe de observabilidad](docs/informes/observabilidad.md), con las pruebas en Dev |

## Requisitos previos

- [Docker](https://docs.docker.com/get-docker/) 24+ (en Linux, Docker Engine 28+: ver [Red y puertos](#red-y-puertos))
- [Docker Compose](https://docs.docker.com/compose/install/) v2.23.1+ (la configuración de Redis usa `configs` con `content`, que llegó en esa versión)

Para desplegar en AWS, además:

- Una sesión del **AWS Academy Learner Lab** de Nacho, donde están el estado y los ambientes. Las credenciales duran lo que la sesión, unas 4 horas (ver [Credenciales](infra/README.md#credenciales)).
- El **CLI de AWS**, para crear el bucket del estado, pausar Dev a mano y correr los comandos de los runbooks.
- **Terraform 1.11 o posterior**, por los atributos write-only (el equipo usa la 1.16.6), para aplicar a mano y para leer los outputs, como la URL de la tienda. El CD y los scripts de `scripts/cd/` no lo necesitan instalado: corren Terraform y el CLI de AWS en contenedores de Docker, con las versiones de `cd.yml`.
- **bash**, que en Windows es Git Bash: los scripts de `scripts/cd/` están en bash. Los cuidados para Windows, con Git Bash y con PowerShell, están en [infra/README.md](infra/README.md#uso).

## Inicio rápido

1. Crear el archivo `.env` a partir de la plantilla y completar los valores. El `.env` no se versiona (está en `.gitignore`).

```bash
cp .env.example .env
```

Usar valores aleatorios de solo letras y números: los comentarios de `.env.example` explican por qué y cómo generarlos (por ejemplo, `openssl rand -hex 32` en Git Bash).

2. Levantar los servicios:

```bash
docker compose up --build
```

> Si la base de datos ya se había creado con otra contraseña (por ejemplo, con la configuración anterior del repo), catalog, carts y orders fallan al arrancar con `password authentication failed for user "retail_user"`, y admin falla con el mismo error recién al abrir el panel después del login. En ese caso, `docker compose down -v` borra el volumen de la base con todos sus datos, y el próximo `docker compose up --build` la vuelve a crear con la contraseña del `.env`.
>
> Un `.env` armado antes de que Redis tuviera contraseña no trae `REDIS_PASSWORD`, y compose no levanta: dice `Falta REDIS_PASSWORD en .env`. Alcanza con agregarla, generada igual que las otras.

| Servicio | URL                   |
|----------|-----------------------|
| Tienda   | http://127.0.0.1:8080 |
| Admin    | http://127.0.0.1:8081 |

Credenciales del admin: las definidas en `.env` (`ADMIN_USERNAME` / `ADMIN_PASSWORD`).

## Red y puertos

Solo la tienda y el panel de admin se publican en el host, y únicamente en `127.0.0.1`: no se puede llegar a ellos desde otra máquina de la red. La base de datos, Redis y los demás servicios no publican puertos y se comunican por la red interna de compose. Con Docker Engine en Linux hace falta la versión 28 o posterior: en las anteriores, otras máquinas de la misma red podían llegar a los puertos publicados en `127.0.0.1` y, según la configuración del firewall, directamente a los contenedores, aunque no publiquen puertos.

| Servicio                                | Desde el host    | Dentro de compose  |
|-----------------------------------------|------------------|--------------------|
| `ui`                                    | `127.0.0.1:8080` | `ui:8080`          |
| `admin`                                 | `127.0.0.1:8081` | `admin:8080`       |
| `db`                                    | no publicado     | `db:5432`          |
| `redis`                                 | no publicado     | `redis:6379`       |
| `catalog`, `carts`, `orders`, `checkout`| no publicados    | `<servicio>:8080`  |

`localhost` también funciona, pero en Windows algunos clientes prueban primero IPv6 (`::1`), donde no hay nada publicado, y tardan unos 2 segundos en pasar a IPv4. Por eso los ejemplos usan `127.0.0.1`.

Para consultar la base o Redis no hace falta publicarlos. psql entra por el socket Unix del contenedor, sin TLS ni contraseña. redis-cli toma la contraseña del archivo de configuración del contenedor, así no aparece en la pantalla ni en el historial:

```bash
docker compose exec db psql -U retail_user -d orders
docker compose exec redis sh -c 'REDISCLI_AUTH="$(sed -n "s/^requirepass .\(.*\).$/\1/p" /usr/local/etc/redis/redis.conf)" redis-cli'
```

Si se necesita un cliente gráfico, crear en la raíz del repo un `docker-compose.override.yml` (no se versiona) que publique la base solo en `127.0.0.1` y aplicarlo con `docker compose up -d`. El cliente se tiene que conectar con TLS (`sslmode=require`), porque la base rechaza las conexiones por la red sin TLS. Al terminar, borrarlo y volver a correr `docker compose up -d` para que la base deje de publicarse. Mientras `db` esté publicada, la prueba de humo marca como falla la prueba de red de `db`.

```yaml
services:
  db:
    ports:
      - "127.0.0.1:5433:5432"
```

> Cada `docker compose up -d` después de agregar o sacar el override (o de cualquier cambio en la configuración de `db`) recrea `db`. Los servicios se reconectan solos, sin reiniciarlos: ver [TLS y contraseñas](#tls-y-contraseñas).

## TLS y contraseñas

El stack local se comporta como la nube, así lo que se prueba acá y en el CI es lo que va a pasar en AWS. Las decisiones y las alternativas están en el [ADR 0004](docs/adr/0004-tls-y-credenciales-hacia-los-datos.md).

- **La base exige TLS**, como RDS con PostgreSQL 16 (`rds.force_ssl=1`). PostgreSQL arranca con `ssl=on` y el certificado de prueba (*snakeoil*) que trae la imagen, y [`pg_hba.conf`](pg_hba.conf) rechaza las conexiones por la red que no usan TLS.
- **catalog, carts, orders y admin se conectan con TLS.** Cada uno tiene su variable de `sslmode` (ver [Variables de entorno](#variables-de-entorno)), que acepta `disable`, `require` (el valor por defecto) o `verify-full`. Con `require`, la conexión va cifrada, pero no se verifica el certificado del servidor. `verify-full` necesita el certificado de la CA de RDS en la imagen, que todavía no está: sin él, el servicio no se conecta. Con cualquier otro valor, incluidos `prefer` y `allow`, que pueden caer a texto plano, el servicio no arranca: orders y admin, siempre, y catalog y carts, cuando usan PostgreSQL.
- **Redis pide contraseña** (`REDIS_PASSWORD`), como un ElastiCache con AUTH. checkout la recibe aparte de la URL, en `RETAIL_CHECKOUT_PERSISTENCE_REDIS_PASSWORD`. Con `rediss://` en la URL, checkout se conecta con TLS, que ElastiCache exige para usar AUTH. En local Redis no tiene TLS, así que ese camino recién se prueba en la nube. Si se cambia `REDIS_PASSWORD` en el `.env`, `docker compose up -d` recrea checkout pero no redis, que se queda con la clave vieja: hay que correr también `docker compose up -d --force-recreate redis`.
- **Las contraseñas de la base pueden tener cualquier carácter**, también `$`. catalog y orders arman la conexión a PostgreSQL como URL, con el usuario y la contraseña escapados, y catalog lee la contraseña tal cual del entorno.
- **Si la base se cae o se reinicia** (un mantenimiento o un failover de RDS), los servicios responden con error mientras tanto, pero no se caen, y cuando vuelve se reconectan solos. catalog y orders descartan las conexiones cortadas del pool. admin también, y responde 500 si una consulta falla. carts reabre su conexión y repite la operación una vez, con a lo sumo un intento de reconexión cada 2 s mientras la base no está. Cada servicio se identifica en la base con `application_name`, así en `pg_stat_activity` se ve de quién es cada conexión. En la nube la clave de la base no rota sola: se rota a mano, y Terraform redespliega los servicios que la usan (ver [Rotar una clave](infra/README.md#4-rotar-una-clave)).
- **`/topology`** de catalog y checkout devuelve solo el tipo de persistencia, sin el endpoint de la base ni la URL de Redis.

La prueba de humo, que corre en el CI en cada PR, comprueba casi todo esto. Intenta una conexión sin TLS, mira en `pg_stat_ssl` que estén cifradas las conexiones de los cuatro servicios (que en compose usan el `sslmode` por defecto, como en la nube), le pide a Redis un comando sin contraseña y consulta `/topology`. Después frena `db`: mientras está caída, carts y admin tienen que responder 500 sin caerse. Cuando vuelve, los cuatro servicios con base tienen que responder al primer intento, y ninguno se tiene que haber reiniciado. En el CI, además, la contraseña de la base lleva espacio, comillas y signos, así se prueba el escape. Lo que no cubre: `rediss://` y `verify-full`.

## Comandos útiles

```bash
# Detener los servicios
docker compose down

# Detener y eliminar volúmenes (resetear base de datos)
docker compose down -v

# Reconstruir un servicio específico
docker compose up --build <servicio>

# Ver logs de un servicio
docker compose logs -f <servicio>

# Prueba de humo: recorre los seis servicios (con el stack levantado y el .env completo).
# En el medio frena y vuelve a levantar db, para probar que los servicios se reconectan solos.
bash scripts/smoke-test.sh
```

## Pruebas de integración (Newman)

La colección [`tests/newman/tero.postman_collection.json`](tests/newman/tero.postman_collection.json) hace una compra completa a través de la UI: lista el catálogo, agrega el primer producto al carrito, carga el checkout con lo que devolvió el carrito, confirma la compra y busca la orden en orders. Los seis requests recorren cinco tramos (ui → catalog → base, ui → carts → base, ui → checkout → Redis, checkout → orders → base y ui → orders → base), con aserciones sobre el código y sobre el cuerpo. La prueba de humo mira que cada servicio responda; esta, que los datos pasen bien de un servicio al otro.

Corre en el CI después de la prueba de humo, contra el mismo stack, y una aserción fallida frena el pipeline. En local se corre con el stack levantado y el mismo comando que usa el CI, y también se puede correr contra un ambiente de AWS. Los comandos, qué prueba cada request y cómo se ve una falla están en [tests/newman/README.md](tests/newman/README.md).

## Logs

Los seis servicios escriben sus logs en JSON por la salida estándar, una línea por evento y con los mismos campos, así en CloudWatch Logs Insights se puede filtrar por campo sin importar el lenguaje del servicio.

| Campo | Contenido |
|-------|-----------|
| `time` | Fecha y hora en UTC, ISO 8601 |
| `level` | `info`, `warn` o `error` (y `debug` en checkout) |
| `service` | `ui`, `catalog`, `carts`, `orders`, `checkout` o `admin` |
| `msg` | El mensaje. Los requests usan `request` |
| `method`, `path`, `status`, `duration_ms` | En los requests. `method` y `path` también en `proxy error` (ui), y `path` en `unhandled error` (ui y admin) y en `panic` (orders) |
| `error` | Solo si hubo un error: el detalle o el stack |
| `component` | De dónde sale la línea cuando no es el propio servicio: `proxy` en ui y `gorm` en catalog y orders |

```json
{"time":"2026-11-24T00:52:10.123Z","level":"info","service":"orders","msg":"request","method":"GET","path":"/orders","status":200,"duration_ms":3.41}
```

- Los requests con estado 4xx salen como `warn` y los 5xx como `error`.
- Además de la línea del request, un error puede dejar otra línea con el detalle:
  - `proxy error` en ui;
  - `unhandled error` en ui y admin;
  - la del `ExceptionsHandler` en checkout;
  - las de gorm en catalog y orders. En gorm el detalle, con el archivo y el SQL, va dentro de `msg`.

  Para contar errores conviene usar solo las líneas del request: `msg = "request"` y `status >= 500`.
- No se registran la query string, la IP, el user agent ni los cuerpos de los requests. Los paths sí, con los ids que llevan, como el del cliente en carts y checkout.
- El SQL de gorm se registra con marcadores en lugar de los valores: `$1$`, `$2$`… con PostgreSQL, y `?` en el modo in-memory.
- Tampoco aparece ningún secreto del `.env`. La prueba de humo lo comprueba, y comprueba además que un login mal armado no deja su body en los logs.
- El health check no se registra, porque en la nube lo consulta el balanceador cada pocos segundos.
- En la nube, la Lambda de alertas escribe el mismo JSON, con `service` = `alertas`, en `/aws/lambda/tero-<ambiente>-alertas`: cada aviso deja las líneas `alarma recibida` y `aviso enviado` (ver [`serverless/alertas`](serverless/alertas/README.md#cómo-leer-sus-logs)).

Para ver solo los errores de todos los servicios:

```bash
docker compose logs --no-log-prefix | grep '"level":"error"'
```

## Integración continua

Cada PR y cada push a `main` corren el workflow [`.github/workflows/ci.yml`](.github/workflows/ci.yml). Las decisiones y los umbrales están en el [ADR 0003](docs/adr/0003-ci-y-quality-gates.md), y el diagrama del pipeline, en [docs/diagramas](docs/diagramas/README.md#pipeline-de-cicd).

| Gate | Herramienta | Frena el pipeline si |
|---|---|---|
| Secretos | Gitleaks sobre todo el historial, con las reglas de `.gitleaks.toml` | encuentra un secreto que no esté en `.gitleaksignore` |
| SAST y calidad | Semgrep, con los packs del registry y las reglas propias de `.semgrep/` | hay un hallazgo ERROR, CRITICAL o HIGH, o más WARNING/MEDIUM que el umbral |
| Calidad (SonarQube Cloud) | SonarQube Cloud, con el quality gate Sonar way, sobre el código de los seis servicios y de la Lambda (`sonar-project.properties`). Corre en paralelo y no frena la publicación de las imágenes | cuando se active (hoy pasa sin analizar y no frena nada): en un PR hacia `main`, el código nuevo trae un bug, una vulnerabilidad, un hotspot sin revisar, más deuda técnica que la nota A o más de 3 % de duplicación |
| Dependencias | Trivy sobre el repo, sin las dependencias de desarrollo de npm y Yarn, que no llegan a las imágenes ([informe de seguridad](docs/informes/seguridad.md#dependencias-de-desarrollo)) | hay una vulnerabilidad CRITICAL o HIGH con parche disponible |
| Lambda de alertas | pytest con botocore Stubber, sobre `serverless/alertas`, en un contenedor de Python fijado por digest, con la cobertura de líneas y ramas que mide pytest-cov. Corre en paralelo y no frena la publicación de las imágenes | falla alguna prueba, o la cobertura baja del mínimo de `serverless/alertas/.coveragerc` (93 %) |
| Imágenes | Trivy sobre cada una de las seis imágenes, antes de publicarlas | lo mismo, para paquetes del sistema y de cada lenguaje |
| Prueba de humo | `scripts/smoke-test.sh` con el stack levantado con esas mismas imágenes | falla alguna prueba |
| Pruebas de integración | Newman con la colección de `tests/newman`, contra el mismo stack | falla una aserción del flujo de compra, o no corre ninguna |
| Terraform | `terraform fmt`, `validate` y `terraform test` sobre `infra/`, con providers simulados | un archivo sin formato, un error de configuración o una prueba de los tres ambientes que falla |

Los gates del CI son checks obligatorios en la protección de `main` (issue #16), salvo `Calidad (SonarQube Cloud)`, hasta que se active: un PR con alguno en rojo no se puede mergear. Cuáles son, y por qué no se exige que la rama esté al día con `main`, está en el [ADR 0002](docs/adr/0002-estrategia-de-ramas.md).

SonarQube Cloud necesita una cuenta y el secret `SONAR_TOKEN`. Mientras no estén, el job `Calidad (SonarQube Cloud)` pasa sin analizar y lo avisa en la corrida: los pasos están en [Activar SonarQube Cloud](#activar-sonarqube-cloud). Al 2026-12-04 no está activo, y el [#20](https://github.com/ignaciocomp/tero-devops/issues/20) sigue abierto: el análisis estático que corta el CI es Semgrep. Cuando se activa, `SONARQUBE_ACTIVO` pasa a `true` en el `env` del workflow, y desde ahí, sin el token, el job falla. En un PR hacia `main` espera el quality gate y falla si no pasa. En un push a `main` solo sube el análisis, que es la base contra la que se comparan los PRs. No analiza los PRs de forks, que no reciben secrets, ni los que no van a `main`, que el plan Free no analiza: en los dos casos pasa, con un aviso. Los umbrales, y por qué, están en el [informe de análisis estático](docs/informes/analisis-estatico.md#sonarqube-cloud).

Solo en un push a `main`, y si pasaron los gates de seguridad y de imágenes, las seis imágenes se publican en GHCR como `ghcr.io/ignaciocomp/tero-<servicio>:<SHA del commit>`. Así se sabe exactamente qué código corre cada imagen. El resultado de cada gate aparece en el resumen de la corrida, en la pestaña Actions. Los hallazgos, lo que se corrigió y las excepciones están en el [informe de seguridad](docs/informes/seguridad.md) y en el [informe de análisis estático](docs/informes/analisis-estatico.md).

### Activar SonarQube Cloud

Lo hace el dueño del repo, una sola vez, en este orden, después de que el job `Calidad (SonarQube Cloud)` esté en `main`. Las decisiones están en el [ADR 0003](docs/adr/0003-ci-y-quality-gates.md#sonarqube-cloud).

1. **La cuenta y la organización.** Entrar a [SonarQube Cloud](https://sonarcloud.io) con GitHub, y crear la organización importando la cuenta: **+** > **Create new organization** > GitHub. GitHub pide instalar la app de SonarQube Cloud: en la cuenta `ignaciocomp`, con acceso solo a `tero-devops`. El plan es Free, el de los repos públicos. Abajo de todo se ve la clave de la organización: tiene que ser `ignaciocomp`, la de `sonar.organization` en `sonar-project.properties`.
2. **Importar el repo.** **+** > **Analyze new project**, y elegir `tero-devops`. En el proyecto, Information muestra su clave: tiene que ser `ignaciocomp_tero-devops`, la de `sonar.projectKey`. Si SonarQube Cloud propone otras claves, se cambian en `sonar-project.properties` con un PR.
3. **Apagar Automatic Analysis.** En el proyecto, Administration > Analysis Method. Al importarlo, SonarQube Cloud puede hacer un primer análisis solo: no molesta. Con Automatic Analysis prendido, el análisis del CI falla.
4. **El código nuevo.** Administration > New Code > **Number of days**, 30. El proyecto no declara versiones (`sonar.projectVersion`), así que "Previous version" no le sirve. Solo cambia lo que se ve de `main`: en un PR, el código nuevo es lo que cambia el PR.
5. **El quality gate.** Queda Sonar way, el que viene asignado: el plan Free no permite crear quality gates propios (solo Team y Enterprise), así que no hay nada que crear. Alcanza con ver que el proyecto use Sonar way. Sus umbrales están en el [informe de análisis estático](docs/informes/analisis-estatico.md#sonarqube-cloud).
6. **El token.** En SonarQube Cloud, My Account > Access Tokens > Generate Token, con vencimiento (por ejemplo, 90 días). Se copia en el momento, porque después no se vuelve a ver, y se carga sin escribirlo en el comando: `gh secret set` lo pide por la terminal.

   ```bash
   gh secret set SONAR_TOKEN --repo ignaciocomp/tero-devops
   ```

   Anotar cuándo vence: antes de esa fecha se genera otro y se carga igual. Vencido, el job falla en todos los PRs. El token tiene todos los permisos de la cuenta del dueño: si se filtra, se revoca en el momento (My Account > Access Tokens, Revoke) y se carga otro ([ADR 0003](docs/adr/0003-ci-y-quality-gates.md#sonarqube-cloud), "El token es personal").
7. **Correr el CI.** Volver a correr solo el job de SonarQube Cloud de la última corrida de `main`, para que `main` tenga su primer análisis. Vuelve a correr también `Resumen`, que depende de él, pero no `Publicar en GHCR`: las imágenes no se publican de nuevo.

   ```bash
   corrida="$(gh run list --repo ignaciocomp/tero-devops --workflow ci.yml --branch main --event push --limit 1 --json databaseId --jq '.[0].databaseId')"
   job="$(gh run view "$corrida" --repo ignaciocomp/tero-devops --json jobs --jq '.jobs[] | select(.name == "Calidad (SonarQube Cloud)") | .databaseId')"
   gh run rerun --job "$job" --repo ignaciocomp/tero-devops
   ```

   En el resumen de la corrida tiene que decir "Análisis de `main` subido", con el link al proyecto. Si `job` queda vacío, esa corrida es de antes de este cambio: alcanza con el próximo push a `main`. Si el job falla, la corrida queda en rojo y el CD no acepta ese SHA hasta que el job pase (runbook [Diagnosticar un pipeline](docs/runbooks/diagnosticar-un-pipeline.md#calidad-sonarqube-cloud)). Si hay que desplegar ese SHA, mejor no volver a correrlo y esperar al próximo push a `main`.
8. **Ver que frena.** En un PR hacia `main`, el job tiene que decir que el código nuevo pasó el quality gate, y SonarQube Cloud muestra el resultado en el PR. Para ver que frena, un PR de prueba que no se mergea, como el #52 con Newman, pero hacia `main`, porque el plan Free no analiza los otros: por ejemplo, con una copia de `src/checkout/src/checkout/checkout.service.ts` con otro nombre. El código nuevo queda duplicado entero, y el job tiene que quedar en rojo. El PR queda abierto hasta el paso 10.
9. **Recién entonces, sumarlo a los checks obligatorios** de `main`, con los seis de hoy. La primera parte lee los checks y arma la lista con el nuevo, y la segunda la guarda. `app_id` 15368 es GitHub Actions, como en los otros seis.

   ```bash
   gh api repos/ignaciocomp/tero-devops/branches/main/protection/required_status_checks \
     --jq '{strict, checks: ([.checks[] | select(.context != "Calidad (SonarQube Cloud)")] + [{context: "Calidad (SonarQube Cloud)", app_id: 15368}])}' \
     | gh api -X PATCH repos/ignaciocomp/tero-devops/branches/main/protection/required_status_checks --input -
   ```

   Se comprueba con el comando de la evidencia del [ADR 0002](docs/adr/0002-estrategia-de-ramas.md#evidencia). Los PRs abiertos que salieron de `main` antes de este cambio no tienen el job, así que quedan esperando el check hasta que mergeen `main` (runbook [Diagnosticar un pipeline](docs/runbooks/diagnosticar-un-pipeline.md), "Un check obligatorio que no termina").
10. **Cerrar el #20, con un PR, el mismo día.** Desde el paso 9, la protección exige siete checks, y la documentación dice seis. El PR lleva:
    - `SONARQUBE_ACTIVO: "true"` en el `env` de `.github/workflows/ci.yml`: desde ahí, sin el token, el job falla en lugar de pasar sin analizar.
    - Siete checks obligatorios en lugar de seis, con `Calidad (SonarQube Cloud)`: en este README (la tabla de la auditoría, y "Integración continua", que deja de decir "salvo"), en el ADR 0002 (una actualización nueva, "Controles automáticos" y "Consecuencias"), en el runbook [Diagnosticar un pipeline](docs/runbooks/diagnosticar-un-pipeline.md), en el [informe de calidad](docs/informes/calidad.md) y en [docs/diagramas](docs/diagramas/README.md).
    - En el ADR 0003, la evidencia en lugar de "Falta probarlo con la cuenta": el link al primer análisis de `main`, la corrida en rojo del PR de prueba del paso 8, la salida del `gh api` del paso 9 y la de `gh pr checks <PR de prueba> --required --repo ignaciocomp/tero-devops`, que tiene que mostrar `Calidad (SonarQube Cloud)` como obligatorio y en rojo. Es el "Hecho cuando" del #20: un PR que no cumple los umbrales queda bloqueado. Después, el PR de prueba se cierra sin mergear.
    - `Closes #20` en la descripción.

Para que el resto del equipo pueda revisar hotspots y marcar falsos positivos, el dueño lo suma a la organización de SonarQube Cloud. Cada integrante necesita su propia cuenta, y el plan Free admite hasta 5.

## Entrega continua (CD)

El workflow [`.github/workflows/cd.yml`](.github/workflows/cd.yml) despliega un SHA de `main` en Dev, Test y Prod, en ese orden. Se dispara a mano (Actions > CD > Run workflow), con las credenciales de una sesión del Learner Lab cargadas en los secrets. Las decisiones están en el [ADR 0007](docs/adr/0007-cd.md).

- **Antes de desplegar**, verifica que el SHA sea de `main`, que su CI haya pasado y que las seis imágenes estén en GHCR: una imagen que no pasó los gates no se promueve.
- **En cada ambiente**, despliega y corre la colección de Newman contra la tienda. Si el apply o Newman fallan y el ambiente ya tenía otro SHA, vuelve a ese SHA, lo prueba y no sigue. Si el ambiente se creó en esta corrida, el job falla, y el ambiente se destruye (Test y Prod, salvo con `mantener_test` o `mantener_prod`) o se pausa (Dev, salvo con `pausar_dev` desmarcado).
- **Test y Prod se crean en cada corrida**, con el primer apply en tres fases, y **se destruyen al final** para cuidar el crédito. Dev se pausa.
- **Prod pide aprobación** antes de empezar.

### Antes de la primera corrida

Lo hace el dueño del repo, una sola vez:

1. **Los environments `dev`, `test` y `prod`** (Settings > Environments), con "Deployment branches" limitado a `main` en los tres. En `prod`, "Required reviewers" con los dos integrantes y "Prevent self-review". Si el CD corre antes de que existan, GitHub los crea sin reglas y Prod no pide aprobación.
2. **En cada environment, los secrets fijos:**
   - `ALARM_EMAILS`: los mails de las alarmas, como lista en JSON (`["nombre@dominio.com"]`). Sin él, el CD no despliega, porque el apply borraría las suscripciones. Tiene que tener los mismos mails que `infra/alarmas.auto.tfvars`: Dev se aplica también a mano, y si las listas difieren, cada apply borra o crea las suscripciones de los mails que no están en las dos.
   - `CLAVE_ESTADO`: una clave al azar (por ejemplo, `openssl rand -hex 32`) para cifrar el estado si un apply se corta. Se genera una vez, se guarda en un gestor de contraseñas y se carga la misma en los tres environments: GitHub no la vuelve a mostrar, y sin ella el artifact no se descifra. Sin el secret, el CD no despliega.
3. **La simulación de la Lambda** de `serverless/alertas/README.md`, "Antes del primer apply", con una sesión del lab. Si el lab niega algo, el apply falla, y el rollback, que aplica el mismo `infra/`, falla igual. En Dev ya pasó: la primera corrida (46466863506, el 2026-11-30, con `hasta = dev` y `pausar_dev` desmarcado) fue también el primer apply del dashboard, las alarmas y la Lambda, rotó la clave de Redis, y el lab no negó nada (ADR 0007).

### Antes de cada corrida

1. **Start Lab** en el lab de Nacho, donde están el estado y los ambientes, para tener las 4 horas enteras.
2. **Las credenciales de esa sesión** en cada environment: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` y `AWS_SESSION_TOKEN`, por ejemplo con `gh secret set --env`. Las carga Nacho, justo antes de correr.
3. **El SHA:** el completo, de 40 caracteres, de un commit de `main` con el CI en verde. Sale de `git log --first-parent --format='%H %s' origin/main`.
4. Si la corrida llega a Prod, la otra persona tiene que estar para aprobarlo enseguida: la espera corre con el mismo reloj que la sesión.

### Entradas

| Entrada | Por defecto | Para qué |
|---|---|---|
| `sha` | (obligatoria) | El commit de `main` que se despliega |
| `hasta` | `prod` | Hasta qué ambiente llegar: `dev`, `test` o `prod` |
| `probar_rollback` | no | Solo Dev: el gate falla a propósito y se ve el rollback. Necesita otro SHA desplegado en Dev, y saltea Test y Prod |
| `pausar_dev` | sí | Pausar Dev al terminar. Desmarcado, Dev queda prendido, por ejemplo para una sesión de trabajo |
| `mantener_test` | no | No destruir Test al terminar |
| `mantener_prod` | no | No destruir Prod al terminar, por ejemplo para la defensa. Se baja con otra corrida sin la marca, o a mano |

### Al terminar

- **Dev** queda pausado (salvo con `pausar_dev` desmarcado), y **Test y Prod**, destruidos (salvo con `mantener_test` o `mantener_prod`).
- De Prod queda el snapshot final de la base, que se borra a mano cuando ya no sirve. Si la base de Prod se reemplazó desde que se creó el ambiente, el destroy choca con el snapshot de la base vieja: antes hay que borrarlo ([Si el snapshot final ya existe](infra/README.md#si-el-snapshot-final-ya-existe), en el README de `infra/`).
- **El resumen de la corrida** dice, por ambiente, qué SHA se desplegó, los planes, cuántas aserciones de Newman pasaron, si hubo rollback y qué quedó prendido. Los reportes JUnit quedan como artifact (`newman-<ambiente>`).
- **Si un apply se cortó** (por ejemplo, porque venció la sesión), el estado que no se pudo subir queda cifrado en el artifact `estado-<ambiente>`, por un día. Qué hacer con él está en el ADR 0007, en "Si la sesión vence en medio de un apply".

### Desplegar Dev desde cero

El CD crea Dev si no existe. En orden:

1. **El bucket del estado**, si el lab todavía no lo tiene: `tero-tfstate-<cuenta>`, con los comandos de [Crear el bucket del estado](infra/README.md#1-crear-el-bucket-del-estado-una-sola-vez-a-mano). Es lo único que se crea a mano: el CD guarda ahí el estado de los tres ambientes.
2. **Lo de una sola vez**, de [Antes de la primera corrida](#antes-de-la-primera-corrida): los environments, sus secrets y la simulación de la Lambda.
3. **Lo de cada corrida**, de [Antes de cada corrida](#antes-de-cada-corrida): Start Lab, las credenciales de esa sesión en los environments y el SHA.
4. **Actions > CD > Run workflow**, con ese SHA, `hasta = dev` y `pausar_dev` desmarcado si se va a usar Dev después.
5. **El CD ve que Dev no existe y lo crea** con el primer apply en tres fases: todo con catalog y carts en 0, una tarea única de `psql` que crea `catalogdb`, `cartdb` y `cart_items`, y el apply normal. Después corre Newman contra la tienda. El primer apply tarda unos 15 minutos.
6. **Cada mail de `ALARM_EMAILS` confirma su suscripción**, con el link del mail que manda AWS. Hasta entonces, los avisos de Dev no le llegan a nadie.
7. **La URL de la tienda** no aparece en el log de la corrida, que es público. Se lee con `terraform output -raw ui_url`, desde `infra/` y después del `init` de Dev (ver [Elegir el ambiente y planificar](infra/README.md#2-elegir-el-ambiente-y-planificar)). El panel de admin queda cerrado mientras `admin_allowed_cidrs` esté vacío.

Si la corrida falla, Dev no se destruye: queda pausado, o prendido con `pausar_dev` desmarcado. Si lo que falló es la tarea de `psql`, la corrida siguiente no la repite, porque la base ya está en el estado: se corre a mano la fase 2 de [Primer apply de un ambiente](infra/README.md#primer-apply-de-un-ambiente), donde están también los pasos para hacerlo todo sin el CD. Si el CD pausó Dev, antes hay que arrancar la base, esperando a que termine de pararse: paso 5 de "Antes de empezar" del runbook [Volver a una versión anterior](docs/runbooks/volver-a-una-version-anterior.md#antes-de-empezar).

**Sin el CD**, por ejemplo con los secrets de la sesión vencidos, el mismo script corre desde una terminal: Git Bash o Linux, desde la raíz del repo, con Docker, `jq` (en Windows, `winget install jqlang.jq`) y la sesión del lab de Nacho en `~/.aws/credentials`. Las versiones de Terraform, del CLI de AWS y de Newman salen de `cd.yml`:

```bash
eval "$(aws configure export-credentials --format env | tr -d '\r')"
export ALARM_EMAILS='["nombre@dominio.com"]'   # los mismos mails de infra/alarmas.auto.tfvars
bash scripts/cd/desplegar.sh dev <SHA completo>
```

Hace lo mismo que el job de Dev: las tres fases si Dev no existe, el apply y Newman. No hace lo del job "Verificar el SHA": el SHA tiene que ser de `main`, con el CI en verde y las seis imágenes en GHCR. La infra, los scripts y el código de la Lambda salen de la copia local, no de `main`: se corre desde `main` al día y sin cambios locales. No lo pausa al final: para eso, `bash scripts/cd/pausar.sh`. Así se recreó Dev el 2026-12-02, con `40be34c`: 20 minutos de punta a punta y Newman 12 de 12, porque los secrets de los environments eran de una sesión vencida.

## Infraestructura

Los tres ambientes (Dev, Test y Prod) se definen con Terraform en [`infra/`](infra/README.md): ECS Fargate detrás de un ALB, RDS PostgreSQL, ElastiCache Redis y los secretos en Secrets Manager. Cada ambiente tiene su `.tfvars` y su estado en S3. Corren en el AWS Academy Learner Lab: la decisión y sus consecuencias están en el [ADR 0005](docs/adr/0005-learner-lab-e-infraestructura.md). Los diagramas de la arquitectura están en [docs/diagramas](docs/diagramas/README.md#arquitectura-en-aws).

Cada ambiente tiene además dos alarmas, con su runbook en [`docs/runbooks/`](docs/runbooks/), un dashboard de CloudWatch y un componente serverless: la **Lambda de alertas** ([`serverless/alertas`](serverless/alertas/README.md)). Su propósito es de observabilidad. Recibe por SNS cada cambio de estado de una alarma y manda por mail un aviso con lo que el mail de CloudWatch no trae: qué SHA corre y desde cuándo, cómo está cada servicio en ECS, qué tareas se detuvieron y los últimos errores de sus logs, con los links al runbook, al dashboard y a Logs Insights. Si la Lambda falla, el aviso llega crudo y dos alarmas de respaldo avisan sin pasar por ella. La decisión está en el [ADR 0006](docs/adr/0006-lambda-de-alertas.md).

---

## Arquitectura de microservicios

```
          ┌──────────────────────────────────────────────────┐
          │               Usuario / Navegador                │
          └────────────────────────┬─────────────────────────┘
                                   │ HTTP
          ┌────────────────────────▼─────────────────────────┐
          │                   UI  :8080                      │
          │            Node.js 22 / Express                  │
          └───────┬──────────┬──────────┬────────────┬───────┘
                  │          │          │            │  HTTP (proxy)
        ┌─────────▼────┐ ┌───▼─────┐ ┌──▼────────┐ ┌▼──────────┐
        │   Catalog    │ │  Cart   │ │ Checkout  │ │  Orders   │
        │    :8080     │ │  :8080  │ │  :8080    │ │  :8080    │
        │  Go / Gin    │ │ Python  │ │ NestJS/TS │ │ Go / Gin  │
        └──────┬───────┘ └────┬────┘ └─────┬─────┘ └─────┬─────┘
               │              │            │  HTTP        │
               │              │            └─────────────►│
               │              │     ┌───────────────┐     │
               │              │     │    Redis 7    │◄────┤
               │              │     └───────────────┘     │
               └──────────────┴───────────────────────────┘
                                          │
        ┌─────────────────────────────────▼──────────────────────┐
        │                      PostgreSQL 16                     │
        │          catalogdb     │    cartdb    │    orders      │
        └────────────────────────────────────────────────────────┘

          ┌──────────────────────────────────────────────────┐
          │                  Admin  :8081                    │
          │            Node.js 22 / Express                  │
          └────────────────────────┬─────────────────────────┘
                                   │ SQL directo
          ┌────────────────────────▼─────────────────────────┐
          │                  PostgreSQL 16                   │
          └──────────────────────────────────────────────────┘
```

### Flujo de comunicación

| Origen     | Destino    | Protocolo | Descripción                              |
|------------|------------|-----------|------------------------------------------|
| UI         | Catalog    | HTTP REST | Listar y consultar productos             |
| UI         | Cart       | HTTP REST | Agregar, quitar y consultar carrito      |
| UI         | Checkout   | HTTP REST | Iniciar y confirmar el proceso de pago   |
| UI         | Orders     | HTTP REST | Consultar historial de órdenes           |
| Checkout   | Orders     | HTTP REST | Crear orden al confirmar checkout        |
| Checkout   | Redis      | TCP       | Persistencia de sesión de checkout       |
| Catalog    | PostgreSQL | TCP       | Base de datos `catalogdb`                |
| Cart       | PostgreSQL | TCP       | Base de datos `cartdb`                   |
| Orders     | PostgreSQL | TCP       | Base de datos `orders`                   |
| Admin      | PostgreSQL | TCP       | Acceso directo a todas las bases         |

---

## Tecnologías por servicio

| Servicio     | Lenguaje    | Framework     | Imagen final                     | Persistencia | Puerto externo |
|--------------|-------------|---------------|----------------------------------|--------------|----------------|
| **ui**       | TypeScript  | Express       | `distroless/nodejs22-debian13`   | —            | 127.0.0.1:8080 |
| **catalog**  | Go 1.27     | Gin + GORM    | `distroless/base-nossl-debian13` | PostgreSQL   | —              |
| **carts**    | Python 3.12 | FastAPI       | `python:3.12-slim-trixie`        | PostgreSQL   | —              |
| **checkout** | TypeScript  | NestJS        | `distroless/nodejs22-debian13`   | Redis        | —              |
| **orders**   | Go 1.27     | Gin + GORM    | `distroless/static-debian13`     | PostgreSQL   | —              |
| **admin**    | TypeScript  | Express       | `distroless/nodejs22-debian13`   | PostgreSQL   | 127.0.0.1:8081 |
| **db**       | —           | PostgreSQL 16 | `postgres:16`                    | —            | —              |
| **redis**    | —           | Redis 7       | `redis:7-alpine`                 | —            | —              |

La columna *Imagen final* abrevia los nombres: los tags exactos (por ejemplo `gcr.io/distroless/nodejs22-debian13:nonroot`) están en el `Dockerfile` de cada servicio.

### Imágenes de contenedor

Cada servicio se construye en dos etapas: una de *build*, con el compilador y las herramientas, y una final mínima que solo tiene lo necesario para ejecutar. Las imágenes finales corren con un usuario sin privilegios y, salvo la de carts, no tienen shell: para diagnosticar se usan los logs (`docker compose logs -f <servicio>`), porque `docker compose exec <servicio> sh` no funciona. Cada servicio tiene su `.dockerignore`, así que archivos como `.env` o `node_modules` nunca entran al build. Para comprobar que el stack responde de punta a punta: `bash scripts/smoke-test.sh`. Detalle, alternativas y mediciones en el [ADR 0001](docs/adr/0001-imagenes-de-contenedor.md).

### Dependencias clave

| Servicio     | Dependencias destacadas                                               |
|--------------|-----------------------------------------------------------------------|
| **catalog**  | `gin-gonic/gin`, `gorm`, `go-gorm/postgres`, OpenTelemetry           |
| **carts**    | `FastAPI`, `Uvicorn`, `Pydantic`, `psycopg2`, Prometheus client       |
| **checkout** | `NestJS`, `ioredis`, `class-validator`, `@nestjs/swagger`             |
| **orders**   | `gin-gonic/gin`, `gorm`, `go-gorm/postgres`, Prometheus              |
| **ui**       | `express`, `http-proxy-middleware`                                    |
| **admin**    | `express`, `pg`, `jsonwebtoken`, `cookie-parser`                      |

---

## Variables de entorno

Los servicios se configuran con variables de entorno. En local se las pasa `docker-compose.yml`, y en AWS, la task definition de cada servicio, que arma [`infra/services.tf`](infra/services.tf). Dev, Test y Prod reciben las mismas variables. Cambian los hosts de la base, de Redis y del ALB interno, y cada ambiente tiene sus propios secretos.

En las tablas de cada servicio:

- **Default** es lo que usa el servicio si nadie define la variable: el valor de su `Dockerfile` o, si no está ahí, el del código.
- **Compose** y **AWS** son los valores que pasan `docker-compose.yml` y la task definition. *(no se define)* quiere decir que rige el default.
- **`<ALB interno>`** es el nombre DNS del ALB interno del ambiente, que se llama `tero-<ambiente>-interno`. En el Learner Lab los servicios se llaman entre ellos a través de él, con un puerto por servicio. Con Service Connect (`service_connect = true`, en una cuenta propia) usan las mismas URL que en compose.

En local, las contraseñas y el secreto JWT van en `.env` (ver `.env.example`), sin valor por defecto: si falta alguno, `docker compose` no levanta y dice cuál falta. En AWS salen de Secrets Manager (ver [Secretos de cada ambiente](#secretos-de-cada-ambiente)).

### Archivo `.env`
| Variable            | Descripción                               | Default         |
|---------------------|-------------------------------------------|-----------------|
| `POSTGRES_PASSWORD` | Contraseña de `retail_user` en PostgreSQL | *(obligatoria)* |
| `REDIS_PASSWORD`    | Contraseña de Redis                       | *(obligatoria)* |
| `ADMIN_USERNAME`    | Usuario del panel de administración       | `admin`         |
| `ADMIN_PASSWORD`    | Contraseña del panel de administración    | *(obligatoria)* |
| `ADMIN_JWT_SECRET`  | Secreto para firmar los JWT del admin     | *(obligatoria)* |

`docker-compose.yml` le pasa `POSTGRES_PASSWORD` a cada servicio con el nombre que ese servicio espera: `POSTGRES_PASSWORD` (db), `RETAIL_CATALOG_PERSISTENCE_PASSWORD` (catalog), `CART_POSTGRES_PASSWORD` (carts), `RETAIL_ORDERS_PERSISTENCE_PASSWORD` (orders) y `DB_PASSWORD` (admin). `REDIS_PASSWORD` va a la configuración de redis (`requirepass`) y a checkout (`RETAIL_CHECKOUT_PERSISTENCE_REDIS_PASSWORD`). Las tablas de abajo usan esos nombres.

### UI

| Variable | Descripción | Default | Compose | AWS |
|---|---|---|---|---|
| `RETAIL_UI_ENDPOINTS_CATALOG` | URL de catalog: ui le reenvía lo que llega a `/api/catalog` | `http://catalog:8080` | `http://catalog:8080` | `http://<ALB interno>:8080` |
| `RETAIL_UI_ENDPOINTS_CARTS` | URL de carts, para `/api/carts` | `http://carts:8080` | `http://carts:8080` | `http://<ALB interno>:8081` |
| `RETAIL_UI_ENDPOINTS_CHECKOUT` | URL de checkout, para `/api/checkout` | `http://checkout:8080` | `http://checkout:8080` | `http://<ALB interno>:8083` |
| `RETAIL_UI_ENDPOINTS_ORDERS` | URL de orders, para `/api/orders` | `http://orders:8080` | `http://orders:8080` | `http://<ALB interno>:8082` |

### Catalog

| Variable | Descripción | Default | Compose | AWS |
|---|---|---|---|---|
| `GIN_MODE` | Modo de Gin, el framework HTTP. En `debug` escribe texto, como las rutas, que el servicio igual descarta para que los logs sean solo JSON | `release` | `release` | `release` |
| `RETAIL_CATALOG_PERSISTENCE_PROVIDER` | Dónde guarda los productos: `postgres`, o con cualquier otro valor, SQLite en memoria, que se pierde al reiniciar | `in-memory` | `postgres` | `postgres` |
| `RETAIL_CATALOG_PERSISTENCE_ENDPOINT` | Host y puerto de PostgreSQL. Sin puerto, usa el 5432 | *(vacía)* | `db:5432` | host y puerto de RDS |
| `RETAIL_CATALOG_PERSISTENCE_DB_NAME` | Nombre de la base | `catalogdb` | `catalogdb` | `catalogdb` |
| `RETAIL_CATALOG_PERSISTENCE_USER` | Usuario de PostgreSQL. El default, `catalog_user`, no existe ni en compose ni en RDS | `catalog_user` | `retail_user` | `retail_user` |
| `RETAIL_CATALOG_PERSISTENCE_PASSWORD` | Contraseña de ese usuario. catalog la lee tal cual, con cualquier carácter | *(obligatoria con `postgres`)* | `POSTGRES_PASSWORD` del `.env` | secreto `tero-<ambiente>/db`, campo `password` |
| `RETAIL_CATALOG_PERSISTENCE_SSLMODE` | TLS hacia la base: `disable`, `require` o `verify-full`. Con `postgres` y otro valor, catalog no arranca | `require` | *(no se define)* | *(no se define)* |

### Carts

| Variable | Descripción | Default | Compose | AWS |
|---|---|---|---|---|
| `CART_PERSISTENCE_PROVIDER` | Dónde guarda los carritos: `postgres`, o con cualquier otro valor, en memoria | `in-memory` | `postgres` | `postgres` |
| `CART_POSTGRES_HOST` | Host de PostgreSQL | `localhost` | `db` | host de RDS |
| `CART_POSTGRES_PORT` | Puerto de PostgreSQL | `5432` | `5432` | puerto de RDS |
| `CART_POSTGRES_DB` | Nombre de la base. carts no crea su tabla, `cart_items`: la crean `init-db.sql` en compose y el primer apply en AWS | `cartdb` | `cartdb` | `cartdb` |
| `CART_POSTGRES_USER` | Usuario de PostgreSQL | `retail_user` | `retail_user` | `retail_user` |
| `CART_POSTGRES_PASSWORD` | Contraseña de ese usuario | *(obligatoria con `postgres`)* | `POSTGRES_PASSWORD` del `.env` | secreto `tero-<ambiente>/db`, campo `password` |
| `CART_POSTGRES_SSLMODE` | TLS hacia la base, con los mismos valores que en catalog. Con `postgres` y otro valor, carts no arranca | `require` | *(no se define)* | *(no se define)* |
| `PORT` | Puerto en el que escucha | `8080` | `8080` | `8080` |

### Checkout

| Variable | Descripción | Default | Compose | AWS |
|---|---|---|---|---|
| `RETAIL_CHECKOUT_PERSISTENCE_PROVIDER` | Dónde guarda los checkouts en curso: `redis`, o con cualquier otro valor, en memoria | `in-memory` | `redis` | `redis` |
| `RETAIL_CHECKOUT_PERSISTENCE_REDIS_URL` | URL de Redis. Con `rediss://`, checkout se conecta con TLS | *(vacía)* | `redis://redis:6379` | `rediss://<host de ElastiCache>:6379` |
| `RETAIL_CHECKOUT_PERSISTENCE_REDIS_PASSWORD` | Contraseña de Redis. Definirla solo si Redis tiene AUTH. Si la URL trae usuario o contraseña, se usa lo de la URL y esta variable se ignora | *(vacía: sin contraseña)* | `REDIS_PASSWORD` del `.env` | secreto `tero-<ambiente>/redis`, campo `password` |
| `RETAIL_CHECKOUT_ENDPOINTS_ORDERS` | URL de orders, donde checkout crea la orden al confirmar la compra. Vacía, checkout usa un orders simulado: confirma la compra, pero la orden no se guarda | *(vacía)* | `http://orders:8080` | `http://<ALB interno>:8082` |

### Orders

| Variable | Descripción | Default | Compose | AWS |
|---|---|---|---|---|
| `GIN_MODE` | Modo de Gin, como en catalog | `release` | `release` | `release` |
| `RETAIL_ORDERS_PERSISTENCE_ENDPOINT` | Host y puerto de PostgreSQL. Sin puerto, usa el 5432. orders siempre usa PostgreSQL: no tiene modo en memoria | `localhost:5432` | `db:5432` | host y puerto de RDS |
| `RETAIL_ORDERS_PERSISTENCE_NAME` | Nombre de la base. Ojo: en catalog es `_DB_NAME` | `orders` | `orders` | `orders` |
| `RETAIL_ORDERS_PERSISTENCE_USERNAME` | Usuario de PostgreSQL. Ojo: en catalog es `_USER` | `retail_user` | `retail_user` | `retail_user` |
| `RETAIL_ORDERS_PERSISTENCE_PASSWORD` | Contraseña de ese usuario | *(obligatoria)* | `POSTGRES_PASSWORD` del `.env` | secreto `tero-<ambiente>/db`, campo `password` |
| `RETAIL_ORDERS_PERSISTENCE_SSLMODE` | TLS hacia la base, con los mismos valores que en catalog. Con otro valor, orders no arranca | `require` | *(no se define)* | *(no se define)* |

### Admin

| Variable | Descripción | Default | Compose | AWS |
|---|---|---|---|---|
| `DB_HOST` | Host de PostgreSQL. admin usa las bases `catalogdb` y `orders`, con los nombres fijos en el código | `db` | `db` | host de RDS |
| `DB_PORT` | Puerto de PostgreSQL | `5432` | `5432` | puerto de RDS |
| `DB_USER` | Usuario de PostgreSQL | `retail_user` | `retail_user` | `retail_user` |
| `DB_PASSWORD` | Contraseña de ese usuario | *(obligatoria)* | `POSTGRES_PASSWORD` del `.env` | secreto `tero-<ambiente>/db`, campo `password` |
| `ADMIN_USERNAME` | Usuario del panel. En AWS es fijo, en `infra/services.tf` | `admin` | `ADMIN_USERNAME` del `.env`, o `admin` | `admin` |
| `ADMIN_PASSWORD` | Contraseña del panel | *(obligatoria)* | `ADMIN_PASSWORD` del `.env` | secreto `tero-<ambiente>/admin`, campo `password` |
| `ADMIN_JWT_SECRET` | Clave con la que admin firma los JWT de las sesiones. Si cambia, las sesiones abiertas se cierran | *(obligatoria)* | `ADMIN_JWT_SECRET` del `.env` | secreto `tero-<ambiente>/admin`, campo `jwt_secret` |
| `DB_SSLMODE` | TLS hacia la base: `disable`, `require` o `verify-full`. Con otro valor, admin no arranca | `require` | *(no se define)* | *(no se define)* |

Sin `DB_PASSWORD`, `ADMIN_PASSWORD` o `ADMIN_JWT_SECRET`, admin no arranca, y el log dice cuál falta.

### Otras variables de los servicios

Los servicios leen también estas, que ni compose ni AWS definen:

| Variable | Servicio | Descripción | Default |
|---|---|---|---|
| `PORT` | ui, catalog, checkout, orders y admin | Puerto en el que escucha. Los seis usan el 8080, y compose, la task definition y los target groups de los ALB cuentan con eso | `8080` |
| `RETAIL_CATALOG_PERSISTENCE_CONNECT_TIMEOUT` | catalog | Segundos que espera al abrir una conexión a la base | `5` |
| `RETAIL_CHECKOUT_PERSISTENCE_REDIS_READER_URL` | checkout | URL de Redis para las lecturas, con la misma contraseña | la de `RETAIL_CHECKOUT_PERSISTENCE_REDIS_URL` |
| `RETAIL_CHECKOUT_SHIPPING_NAME_PREFIX` | checkout | Texto que va delante del nombre de las dos opciones de envío, que son simuladas | *(vacía)* |
| `OTEL_SERVICE_NAME` | catalog | Si está definida, catalog manda trazas con OpenTelemetry, por OTLP sobre HTTP. No hay un colector ni en compose ni en AWS | *(no definida)* |

Además, cada `Dockerfile` fija variables para el runtime, como `NODE_ENV=production` en ui, checkout y admin, o `PYTHONUNBUFFERED=1` en carts. El código de Tero no las lee.

### db y redis (solo en compose)

| Variable | Descripción | Compose |
|---|---|---|
| `POSTGRES_USER` | Usuario que crea la imagen de PostgreSQL | `retail_user` |
| `POSTGRES_PASSWORD` | Su contraseña | `POSTGRES_PASSWORD` del `.env` |
| `POSTGRES_DB` | Base que crea la imagen. `catalogdb` y `cartdb` las crea `init-db.sql` | `orders` |

La imagen de PostgreSQL las usa solo la primera vez, con el volumen `db-data` vacío. Por eso, cambiar la contraseña en el `.env` no cambia la de una base que ya existe (ver [Inicio rápido](#inicio-rápido)). redis no recibe variables: compose le arma el archivo de configuración, con `requirepass` y la `REDIS_PASSWORD` del `.env`.

En AWS no hay contenedores de base ni de Redis: son RDS y ElastiCache, y los crea Terraform. RDS arranca con el usuario `retail_user` y la base `orders`, y `catalogdb` y `cartdb` las crea el primer apply.

### Lambda de alertas (solo en AWS)

Las pone Terraform, en [`infra/alertas.tf`](infra/alertas.tf). Las seis son obligatorias y ninguna lleva secretos: son nombres, ARN y URLs.

| Variable | Descripción | Valor |
|---|---|---|
| `ENVIRONMENT` | Ambiente, para el asunto y el cuerpo del aviso | `dev`, `test` o `prod` |
| `ALERTS_TOPIC_ARN` | Tópico donde publica el aviso. Un evento que llega desde ese mismo tópico no se publica, para no armar un loop | ARN de `tero-<ambiente>-avisos` |
| `CLUSTER_NAME` | Cluster de ECS del que lee el estado de los servicios y las tareas detenidas | `tero-<ambiente>` |
| `SERVICES` | Los seis servicios, en JSON, con el grupo de logs de cada uno, de donde lee los últimos errores | `{"admin": "/tero/<ambiente>/admin", ...}` |
| `DASHBOARD_URL` | Link al dashboard que va en cada aviso | el de `terraform output dashboard_url` |
| `RUNBOOKS_URL` | Link a los runbooks. Va en el aviso cuando la alarma no nombra el suyo | la carpeta `docs/runbooks` de este repo, en GitHub |

Además lee dos que pone el runtime de Lambda, y que no se configuran: `AWS_REGION` (o, si falta, `AWS_DEFAULT_REGION`), para los links de la consola, y `AWS_LAMBDA_FUNCTION_NAME`, que el pie del aviso nombra junto con su grupo de logs. Sin ellas, usa `us-east-1` y `alertas`.

### Secretos de cada ambiente

| Secreto | Local | AWS (Dev, Test y Prod) |
|---|---|---|
| Contraseña de `retail_user` en PostgreSQL | `POSTGRES_PASSWORD`, en `.env` | `tero-<ambiente>/db`, campo `password` |
| Contraseña de Redis | `REDIS_PASSWORD`, en `.env` | `tero-<ambiente>/redis`, campo `password` |
| Contraseña del panel de admin | `ADMIN_PASSWORD`, en `.env` | `tero-<ambiente>/admin`, campo `password` |
| Clave de los JWT de admin | `ADMIN_JWT_SECRET`, en `.env` | `tero-<ambiente>/admin`, campo `jwt_secret` |

- **En local los elige quien arma el `.env`**, con valores aleatorios (ver [Inicio rápido](#inicio-rápido)).
- **En AWS no los carga nadie.** Terraform los genera para cada ambiente y los guarda en Secrets Manager, sin que queden en el plan ni en el estado. La task definition lleva el ARN del secreto y el campo, no el valor: ECS lo lee al arrancar cada tarea. Para cambiar uno, se sube su versión en `infra/envs/<ambiente>.tfvars` y se aplica (ver [Rotar una clave](infra/README.md#4-rotar-una-clave)).
- **El CD tiene sus propios secrets**, en los environments de GitHub: las credenciales de la sesión del lab, `ALARM_EMAILS` y `CLAVE_ESTADO` (ver [Antes de la primera corrida](#antes-de-la-primera-corrida)). Los usan Terraform y los scripts del CD, no los servicios.

Lo demás que cambia entre Dev, Test y Prod, como el tamaño, el NAT, los backups o la retención de logs, no son variables de entorno: son variables de Terraform, en `infra/envs/<ambiente>.tfvars`. Cada una tiene su descripción en [`infra/variables.tf`](infra/variables.tf), y las diferencias están en [infra/README.md](infra/README.md#diferencias-entre-ambientes).

---

## Documentación

**Decisiones de arquitectura (ADR):**

| ADR | Qué decide |
|---|---|
| [0001](docs/adr/0001-imagenes-de-contenedor.md) | Imágenes de contenedor multi-stage, mínimas y sin root |
| [0002](docs/adr/0002-estrategia-de-ramas.md) | La estrategia de ramas: GitHub Flow |
| [0003](docs/adr/0003-ci-y-quality-gates.md) | El CI, con gates de seguridad y calidad |
| [0004](docs/adr/0004-tls-y-credenciales-hacia-los-datos.md) | TLS y credenciales hacia la base y Redis |
| [0005](docs/adr/0005-learner-lab-e-infraestructura.md) | AWS Academy Learner Lab y la infraestructura en Terraform |
| [0006](docs/adr/0006-lambda-de-alertas.md) | La Lambda de alertas |
| [0007](docs/adr/0007-cd.md) | El CD de Dev a Prod, con Newman como gate y rollback |
| [0008](docs/adr/0008-terraform-y-estado.md) | Terraform: un estado por ambiente y los secretos fuera del estado |
| [0009](docs/adr/0009-observabilidad.md) | La observabilidad: logs, métricas, alarmas y runbooks |

**El resto:**

- **Diagramas** de la arquitectura en AWS, del CI y del CD, y de las ramas: [`docs/diagramas/`](docs/diagramas/README.md), con la estrategia de ramas en [`ramas.md`](docs/diagramas/ramas.md) y cómo contribuir en [`CONTRIBUTING.md`](CONTRIBUTING.md).
- **Runbooks:** las alarmas de [5xx](docs/runbooks/alarma-5xx.md), de [memoria](docs/runbooks/alarma-memoria.md) y de la [Lambda de alertas](docs/runbooks/alarma-lambda-alertas.md), [volver a una versión anterior](docs/runbooks/volver-a-una-version-anterior.md), [interpretar un `terraform plan`](docs/runbooks/interpretar-terraform-plan.md), [rotar una credencial](docs/runbooks/rotar-una-credencial.md) y [diagnosticar un pipeline que falló](docs/runbooks/diagnosticar-un-pipeline.md).
- **Informes** de [seguridad](docs/informes/seguridad.md), de [análisis estático](docs/informes/analisis-estatico.md), de [calidad](docs/informes/calidad.md) y de [observabilidad](docs/informes/observabilidad.md).
- **Gestión del proyecto:** el tablero y sus reglas, en [`docs/gestion/`](docs/gestion/README.md).
- **La entrega:** cómo se arma el zip y qué contiene, en [`scripts/entrega/`](scripts/entrega/README.md).
- **[Lecciones aprendidas](docs/lecciones-aprendidas.md)** y la **[declaración de uso de IA](docs/uso-de-ia.md)**.

## Estructura del repositorio

```
tero-devops/
├── .github/
│   └── workflows/
│       ├── ci.yml      # CI: gates de seguridad y calidad, imágenes y publicación
│       └── cd.yml      # CD: de Dev a Prod, con Newman como gate y rollback
├── .env.example        # Plantilla de variables (el .env real no se versiona)
├── .gitattributes      # LF donde CRLF rompe algo: scripts, Lambda, pg_hba.conf, Gitleaks y Trivy
├── .gitleaks.toml      # Reglas de secretos (y .gitleaksignore con las excepciones)
├── .semgrep/           # Reglas propias de Semgrep (tero.yml)
├── .trivyignore        # Excepciones de Trivy: CVE con parche que todavía no se puede aplicar
├── docker-compose.yml
├── init-db.sql
├── pg_hba.conf         # Acceso a PostgreSQL en compose: por la red, solo con TLS
├── sonar-project.properties  # Qué analiza SonarQube Cloud (job calidad del CI)
├── CONTRIBUTING.md     # Cómo trabajamos: ramas, PRs, revisiones y el tablero
├── docs/
│   ├── adr/            # Decisiones de arquitectura (ADR)
│   ├── diagramas/      # Arquitectura, CI, CD y ramas: fuentes en Mermaid y sus imágenes
│   ├── gestion/        # El tablero del proyecto y sus reglas
│   ├── informes/       # Informes de seguridad, de análisis estático, de calidad y de observabilidad
│   ├── runbooks/       # Las alarmas, volver a una versión anterior, interpretar un plan,
│   │                   # rotar una credencial y diagnosticar un pipeline
│   ├── lecciones-aprendidas.md
│   └── uso-de-ia.md    # Declaración de uso de IA
├── infra/              # Terraform: Dev, Test y Prod en AWS (ver infra/README.md)
│   ├── envs/           # Un .tfvars por ambiente
│   ├── backends/       # Estado en S3, uno por ambiente
│   ├── modules/        # network, ecs-service y data
│   └── tests/          # terraform test, con providers simulados
├── serverless/
│   └── alertas/        # Lambda de alertas: el handler y sus pruebas (ver serverless/alertas/README.md)
├── scripts/
│   ├── cd/             # Pasos del CD: desplegar, destruir Test y Prod, pausar Dev
│   ├── entrega/        # El zip de la entrega: el repo, los documentos en PDF y las capturas
│   ├── historial-tablero.sh # La evolución del tablero, desde el historial de GitHub (ver docs/gestion)
│   └── smoke-test.sh   # Prueba de humo del stack
├── tests/
│   └── newman/         # Pruebas de integración: la colección de Postman que corre Newman
└── src/
    ├── catalog/        # Go - Catálogo de productos
    ├── cart/           # Python - Carrito de compras (servicio carts)
    ├── checkout/       # TypeScript/NestJS - Proceso de pago
    ├── orders/         # Go - Gestión de órdenes
    ├── ui/             # TypeScript/Express - Frontend
    └── admin/          # TypeScript/Express - Panel de administración
```
