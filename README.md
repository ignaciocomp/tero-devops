# Tero - Aplicación de ejemplo

Tero es una tienda en línea basada en microservicios. Permite explorar un catálogo de productos por categoría, gestionar un carrito de compras, realizar el checkout y consultar órdenes. Incluye un panel de administración para gestionar productos y ver órdenes.

> Los nombres técnicos (servicios `catalog`, `carts`, `orders`, `checkout`, variables `RETAIL_*`, usuario de base de datos `retail_user`) se mantienen tal como los dejó el equipo de desarrollo original.

## Requisitos previos

- [Docker](https://docs.docker.com/get-docker/) 24+ (en Linux, Docker Engine 28+: ver [Red y puertos](#red-y-puertos))
- [Docker Compose](https://docs.docker.com/compose/install/) v2.23.1+ (la configuración de Redis usa `configs` con `content`, que llegó en esa versión)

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
- **catalog, carts, orders y admin se conectan con TLS.** Cada uno tiene su variable de `sslmode` (ver [Variables de entorno](#variables-de-entorno)), que acepta `disable`, `require` (el valor por defecto) o `verify-full`. Con `require`, la conexión va cifrada, pero no se verifica el certificado del servidor. `verify-full` necesita el certificado de la CA de RDS en la imagen, que todavía no está: sin él, el servicio no se conecta. Con cualquier otro valor el servicio no arranca, incluidos `prefer` y `allow`, que pueden caer a texto plano.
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
| SAST y calidad | Semgrep, con los packs del registry y las reglas propias de `.semgrep/` | hay un hallazgo ERROR, o más WARNING/MEDIUM que el umbral |
| Dependencias | Trivy sobre el repo | hay una vulnerabilidad CRITICAL o HIGH con parche disponible |
| Lambda de alertas | pytest con botocore Stubber, sobre `serverless/alertas`, en un contenedor de Python fijado por digest. Corre en paralelo y no frena la publicación de las imágenes | falla alguna prueba |
| Imágenes | Trivy sobre cada una de las seis imágenes, antes de publicarlas | lo mismo, para paquetes del sistema y de cada lenguaje |
| Prueba de humo | `scripts/smoke-test.sh` con el stack levantado con esas mismas imágenes | falla alguna prueba |
| Pruebas de integración | Newman con la colección de `tests/newman`, contra el mismo stack | falla una aserción del flujo de compra, o no corre ninguna |
| Terraform | `terraform fmt`, `validate` y `terraform test` sobre `infra/`, con providers simulados | un archivo sin formato, un error de configuración o una prueba de los tres ambientes que falla |

Los gates del CI son checks obligatorios en la protección de `main` (issue #16): un PR con alguno en rojo no se puede mergear. Cuáles son, y por qué no se exige que la rama esté al día con `main`, está en el [ADR 0002](docs/adr/0002-estrategia-de-ramas.md).

Solo en un push a `main`, y si pasaron los gates de seguridad y de imágenes, las seis imágenes se publican en GHCR como `ghcr.io/ignaciocomp/tero-<servicio>:<SHA del commit>`. Así se sabe exactamente qué código corre cada imagen. El resultado de cada gate aparece en el resumen de la corrida, en la pestaña Actions. Los hallazgos, lo que se corrigió y las excepciones están en el [informe de seguridad](docs/informes/seguridad.md) y en el [informe de análisis estático](docs/informes/analisis-estatico.md).

## Entrega continua (CD)

El workflow [`.github/workflows/cd.yml`](.github/workflows/cd.yml) despliega un SHA de `main` en Dev, Test y Prod, en ese orden. Se dispara a mano (Actions > CD > Run workflow), con las credenciales de una sesión del Learner Lab cargadas en los secrets. Las decisiones están en el [ADR 0007](docs/adr/0007-cd.md).

- **Antes de desplegar**, verifica que el SHA sea de `main`, que su CI haya pasado y que las seis imágenes estén en GHCR: una imagen que no pasó los gates no se promueve.
- **En cada ambiente**, despliega y corre la colección de Newman contra la tienda. Si el apply o Newman fallan y el ambiente ya tenía otro SHA, vuelve a ese SHA, lo prueba y no sigue. Si el ambiente se creó en esta corrida, el job falla y el ambiente se destruye.
- **Test y Prod se crean en cada corrida**, con el primer apply en tres fases, y **se destruyen al final** para cuidar el crédito. Dev se pausa.
- **Prod pide aprobación** antes de empezar.

### Antes de la primera corrida

Lo hace el dueño del repo, una sola vez:

1. **Los environments `dev`, `test` y `prod`** (Settings > Environments), con "Deployment branches" limitado a `main` en los tres. En `prod`, "Required reviewers" con los dos integrantes y "Prevent self-review". Si el CD corre antes de que existan, GitHub los crea sin reglas y Prod no pide aprobación.
2. **En cada environment, los secrets fijos:**
   - `ALARM_EMAILS`: los mails de las alarmas, como lista en JSON (`["nombre@dominio.com"]`). Sin él, el CD no despliega, porque el apply borraría las suscripciones. Tiene que tener los mismos mails que `infra/alarmas.auto.tfvars`: Dev se aplica también a mano, y si las listas difieren, cada apply borra o crea las suscripciones de los mails que no están en las dos.
   - `CLAVE_ESTADO`: una clave al azar (por ejemplo, `openssl rand -hex 32`) para cifrar el estado si un apply se corta. Se genera una vez, se guarda en un gestor de contraseñas y se carga la misma en los tres environments: GitHub no la vuelve a mostrar, y sin ella el artifact no se descifra. Sin el secret, el CD no despliega.
3. **La simulación de la Lambda** de `serverless/alertas/README.md`, "Antes del primer apply", con una sesión del lab. Dev se levantó antes del #46 y del #56, así que la primera corrida es también el primer apply del dashboard, las alarmas y la Lambda, y rota la clave de Redis. Si el lab niega algo, el apply falla, el rollback aplica el mismo `infra/` y falla igual. Esa primera corrida va con `hasta = dev` y `pausar_dev` desmarcado.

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
- De Prod queda el snapshot final de la base, que se borra a mano cuando ya no sirve.
- **El resumen de la corrida** dice, por ambiente, qué SHA se desplegó, los planes, cuántas aserciones de Newman pasaron, si hubo rollback y qué quedó prendido. Los reportes JUnit quedan como artifact (`newman-<ambiente>`).
- **Si un apply se cortó** (por ejemplo, porque venció la sesión), el estado que no se pudo subir queda cifrado en el artifact `estado-<ambiente>`, por un día. Qué hacer con él está en el ADR 0007, en "Si la sesión vence en medio de un apply".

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

Las contraseñas y el secreto JWT no tienen valor por defecto: se definen en `.env` (ver `.env.example`). Si falta alguno, `docker compose` no levanta y dice cuál falta.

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
| Variable                        | Descripción                  | Default               |
|---------------------------------|------------------------------|-----------------------|
| `RETAIL_UI_ENDPOINTS_CATALOG`   | URL del servicio catalog     | `http://catalog:8080` |
| `RETAIL_UI_ENDPOINTS_CARTS`     | URL del servicio cart        | `http://carts:8080`   |
| `RETAIL_UI_ENDPOINTS_CHECKOUT`  | URL del servicio checkout    | `http://checkout:8080`|
| `RETAIL_UI_ENDPOINTS_ORDERS`    | URL del servicio orders      | `http://orders:8080`  |

### Catalog / Orders / Cart
| Variable                               | Descripción           | Default          |
|----------------------------------------|-----------------------|------------------|
| `RETAIL_CATALOG_PERSISTENCE_PROVIDER`  | Tipo de persistencia  | `postgres`       |
| `RETAIL_CATALOG_PERSISTENCE_ENDPOINT`  | Host:Puerto de la DB  | `db:5432`        |
| `RETAIL_CATALOG_PERSISTENCE_PASSWORD`  | Contraseña PostgreSQL | *(obligatoria)*  |
| `RETAIL_ORDERS_PERSISTENCE_PASSWORD`   | Contraseña PostgreSQL | *(obligatoria)*  |
| `CART_POSTGRES_PASSWORD`               | Contraseña PostgreSQL | *(obligatoria)*  |
| `RETAIL_CATALOG_PERSISTENCE_SSLMODE`   | TLS hacia la base: `disable`, `require` o `verify-full` (con otro valor, el servicio no arranca) | `require` |
| `RETAIL_ORDERS_PERSISTENCE_SSLMODE`    | Lo mismo, para orders | `require`        |
| `CART_POSTGRES_SSLMODE`                | Lo mismo, para carts  | `require`        |

### Checkout
| Variable                                   | Descripción              | Default               |
|--------------------------------------------|--------------------------|------------------------|
| `RETAIL_CHECKOUT_PERSISTENCE_PROVIDER`     | Tipo de persistencia     | `redis`               |
| `RETAIL_CHECKOUT_PERSISTENCE_REDIS_URL`    | URL de Redis (`rediss://` para TLS) | `redis://redis:6379`  |
| `RETAIL_CHECKOUT_PERSISTENCE_REDIS_PASSWORD` | Contraseña de Redis. Definirla solo si Redis tiene AUTH. Si la URL trae usuario o contraseña, se usa lo de la URL y esta variable se ignora | *(vacía: sin contraseña)* |
| `RETAIL_CHECKOUT_ENDPOINTS_ORDERS`         | URL del servicio orders  | `http://orders:8080`  |

### Admin
| Variable            | Descripción                | Default                   |
|---------------------|----------------------------|---------------------------|
| `ADMIN_USERNAME`    | Usuario administrador      | `admin`                   |
| `ADMIN_PASSWORD`    | Contraseña administrador   | *(obligatoria)*           |
| `ADMIN_JWT_SECRET`  | Secreto para tokens JWT    | *(obligatoria)*           |
| `DB_PASSWORD`       | Contraseña PostgreSQL      | *(obligatoria)*           |
| `DB_SSLMODE`        | TLS hacia la base: `disable`, `require` o `verify-full` (con otro valor, admin no arranca) | `require` |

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
- **Runbooks:** las alarmas de [5xx](docs/runbooks/alarma-5xx.md), de [memoria](docs/runbooks/alarma-memoria.md) y de la [Lambda de alertas](docs/runbooks/alarma-lambda-alertas.md), [volver a una versión anterior](docs/runbooks/volver-a-una-version-anterior.md) e [interpretar un `terraform plan`](docs/runbooks/interpretar-terraform-plan.md).
- **Informes** de [seguridad](docs/informes/seguridad.md) y de [análisis estático](docs/informes/analisis-estatico.md).
- **Gestión del proyecto:** el tablero y sus reglas, en [`docs/gestion/`](docs/gestion/README.md).
- **[Lecciones aprendidas](docs/lecciones-aprendidas.md)** y la **[declaración de uso de IA](docs/uso-de-ia.md)**.

## Estructura del repositorio

```
tero-devops/
├── .github/
│   └── workflows/
│       ├── ci.yml      # CI: gates de seguridad y calidad, imágenes y publicación
│       └── cd.yml      # CD: de Dev a Prod, con Newman como gate y rollback
├── .env.example        # Plantilla de variables (el .env real no se versiona)
├── .gitleaks.toml      # Reglas de secretos (y .gitleaksignore con las excepciones)
├── .trivyignore        # Excepciones de Trivy: CVE con parche que todavía no se puede aplicar
├── docker-compose.yml
├── init-db.sql
├── pg_hba.conf         # Acceso a PostgreSQL en compose: por la red, solo con TLS
├── docs/
│   ├── adr/            # Decisiones de arquitectura (ADR)
│   ├── diagramas/      # Arquitectura, CI, CD y ramas: fuentes en Mermaid y sus imágenes
│   ├── gestion/        # El tablero del proyecto y sus reglas
│   ├── informes/       # Informes de seguridad y de análisis estático
│   ├── runbooks/       # Las alarmas, volver a una versión anterior e interpretar un plan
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
