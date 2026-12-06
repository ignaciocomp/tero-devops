# Infraestructura de Tero (Terraform)

La misma configuración levanta los tres ambientes (Dev, Test y Prod) en AWS. Cambian el `.tfvars` y el estado: cada ambiente tiene su archivo en `envs/` y su estado en S3.

Los ambientes corren en el **AWS Academy Learner Lab**. La decisión, lo que se probó y los riesgos aceptados están en el [ADR 0005](../docs/adr/0005-learner-lab-e-infraestructura.md).

> Las imágenes que se despliegan tienen que incluir el #45 (TLS hacia la base y Redis con contraseña), que ya está en `main`: RDS con PostgreSQL 16 rechaza las conexiones sin TLS, y Redis pide contraseña. Un `image_tag` anterior a ese merge no se conecta.
>
> **El primer apply de un ambiente nuevo va en tres pasos** (ver "Primer apply de un ambiente"): RDS crea solo la base `orders`, y catalog y carts no arrancan sin `catalogdb` y `cartdb`.

Los diagramas de un ambiente (red, servicios y datos, y observabilidad) están en [docs/diagramas](../docs/diagramas/README.md#arquitectura-en-aws).

## Qué crea cada ambiente

```text
                     internet
                        │
       ALB público  :80 ─► ui              (abierto)
                  :8081 ─► admin           (solo admin_allowed_cidrs)
                        │
   ECS Fargate ── ui, checkout ─► ALB interno ─► catalog :8080, carts :8081, orders :8082, checkout :8083
                        │
    RDS PostgreSQL 16, con TLS          ElastiCache Redis, con AUTH y TLS
    (orders, catalogdb, cartdb)         (checkout)
```

| Pieza | Dónde | Notas |
|---|---|---|
| VPC con 2 subredes públicas y 2 privadas | `modules/network` | Una /16 distinta por ambiente. El security group por defecto queda sin reglas |
| ALB público y target groups de ui y admin | `alb.tf` | Health check en `/health` |
| ALB interno y target groups de catalog, carts, orders y checkout | `alb.tf` | Cómo se llaman los servicios entre ellos: en el lab no hay Service Connect. Acepta solo a ui y checkout, los únicos que llaman a otros servicios |
| Cluster de ECS | `main.tf` | Container Insights por ambiente, apagado |
| Los seis servicios | `services.tf` + `modules/ecs-service` | Las mismas variables de entorno que `docker-compose.yml`. Rollback automático, y el apply espera a que termine el despliegue |
| PostgreSQL y Redis | `modules/data` | En subredes privadas. La base solo acepta a catalog, carts, orders y admin; Redis, solo a checkout |
| Secretos | `secrets.tf` | Ver "Secretos" |
| Roles de ECS | `iam.tf` | Ver "Learner Lab o cuenta propia" |
| Grupos de logs | `modules/ecs-service` y `modules/data` | `/tero/<ambiente>/<servicio>` para los servicios, con los logs JSON tal cual (#24), y los de PostgreSQL, con vencimiento |
| Alarmas, los dos tópicos de SNS y dashboard | `observability.tf` | Ver "Observabilidad" |
| Lambda de alertas, con sus alarmas de respaldo | `alertas.tf` e `iam.tf`, con el código en [`serverless/alertas`](../serverless/alertas/README.md) | Arma el aviso de cada alarma, con el SHA, el estado en ECS y los últimos errores. Ver "Observabilidad" y el [ADR 0006](../docs/adr/0006-lambda-de-alertas.md) |

## Diferencias entre ambientes

| | Dev | Test | Prod |
|---|---|---|---|
| Tareas por servicio | 1 | 1 | 2 (admin, 1) |
| Tareas en | Subredes públicas, con IP pública | Igual que Dev | Subredes privadas, detrás de un NAT |
| PostgreSQL | `db.t4g.micro`, una zona | Igual que Dev | `db.t4g.small`, Multi-AZ |
| Redis | `cache.t4g.micro`, un nodo, sin failover | Igual que Dev | Igual que Dev |
| Backups de la base | 1 día | 1 día | 7 días y snapshot final |
| Protección contra borrado | No | No | Base y ALB |
| Retención de logs | 7 días | 7 días | 30 días |

Redis tiene un solo nodo también en Prod, por costo (`num_cache_clusters = 1` en `modules/data`): la base tiene Multi-AZ y Redis no. Ahí checkout guarda solo los checkouts en curso, que son datos efímeros. Si el nodo se cae, hasta que ElastiCache lo reemplace checkout no puede empezar ni terminar compras, y las que estaban a medio hacer se pierden: el cliente las vuelve a empezar. El resto de la tienda sigue andando, porque el catálogo, los carritos y los pedidos están en la base. Ese corte de checkout es el riesgo que aceptamos por costo: una réplica con failover automático duplicaría el costo de Redis.

En Dev y Test no hay NAT, para ahorrar: cuesta unos 32 USD por mes cada uno. Las tareas tienen IP pública para bajar las imágenes de GHCR, pero solo aceptan el 8080 desde los dos ALB.

`terraform test` comprueba las reglas de Prod: Multi-AZ, protección contra borrado de la base y del ALB, snapshot final, NAT con tareas sin IP pública, y dos tareas por servicio. Si alguien las afloja en `envs/prod.tfvars`, la prueba falla. Multi-AZ y el NAT los mira también en lo que planifican los módulos: si alguien los saca de `modules/data` o de `modules/network`, la prueba de Prod falla igual.

## Learner Lab

### Credenciales

Las credenciales del lab duran lo que la sesión, unas 4 horas:

1. Iniciar el lab en AWS Academy y esperar a que el indicador se ponga verde.
2. En **AWS Details**, copiar el bloque de **AWS CLI** en `~/.aws/credentials`. Trae `aws_access_key_id`, `aws_secret_access_key` y `aws_session_token`.
3. Comprobar con `aws sts get-caller-identity`. Tiene que mostrar el rol `voclabs`.

La región no viene en ese bloque, y `aws ecs` o `aws rds` la piden. Se configura una sola vez: `aws configure set region us-east-1`.

Cuando vence la sesión, Terraform falla con `ExpiredToken`: hay que repetir los pasos 1 y 2. Antes de un apply largo (el primero de un ambiente tarda unos 15 minutos), conviene apretar **Start Lab** para reiniciar el reloj de 4 horas y volver a copiar las credenciales. Nunca se commitean las credenciales, y tampoco se pegan en un issue ni en el chat.

#### Si la sesión vence en medio de un apply

Repetir los pasos 1 y 2 no alcanza. Sin credenciales, Terraform no puede subir el estado ni soltar el lock: deja el estado en `errored.tfstate`, en la carpeta donde se corrió, y lo que estaba esperando (la base, el replication group o un servicio) queda *tainted*. En este orden:

1. Renovar las credenciales y comprobarlas con `aws sts get-caller-identity`.
2. `terraform force-unlock <ID>`, con el ID del lock que sale en el error. Va primero porque `state push` también toma el lock.
3. `terraform state push errored.tfstate`. Aplicar sin subirlo bifurca el estado.
4. `terraform plan`, y revisar lo que quedó *tainted*. Si el plan crea o reemplaza la base o el replication group sin su `aws_secretsmanager_secret_version`, o al revés, se sube la versión de esa clave en el mismo apply (ver "Si la base o Redis quedan con otra clave que el secreto").

Si el apply lo corría el CD, el `errored.tfstate` quedó cifrado en el artifact `estado-<ambiente>` de la corrida, por un día: se baja, se descifra con el comando del encabezado de `scripts/cd/guardar-estado.sh` y se sigue desde el paso 1, en `infra/` (ver el ADR 0007). La clave es la que se guardó en el gestor de contraseñas al crear el secret `CLAVE_ESTADO`, porque GitHub no la vuelve a mostrar. Para que no quede en el historial de la terminal, se carga con `read -rs CLAVE_ESTADO && export CLAVE_ESTADO`, pegándola cuando la pide.

### Qué queda prendido

Según la estimación del ADR 0005, Dev y Test cuestan unos USD 4,8 por día cada uno, y Prod unos 8,1. El crédito es de USD 40: con cualquiera de los tres prendido todo el día, no llega a la defensa. Por eso:

- **Dev está destruido** desde el 2026-12-02, al terminar las pruebas del [informe de observabilidad](../docs/informes/observabilidad.md): pausado gastaba unos USD 2 por día, y con el crédito no llegaba a la defensa ([ADR 0005](../docs/adr/0005-learner-lab-e-infraestructura.md#costo)). Hoy no hay ningún ambiente. Para los ensayos y la defensa se vuelve a crear, con una sesión del lab, con el CD (`hasta = dev` y `pausar_dev` desmarcado) o con `scripts/cd/desplegar.sh` ([README](../README.md#desplegar-dev-desde-cero)), en dos despliegues con dos SHA de `main`, así el rollback tiene a qué volver. Cada mail de `ALARM_EMAILS` confirma su suscripción. Al terminar, se destruye ("Apagar un ambiente"), no se pausa.
- **Test y Prod** existen solo durante una corrida del CD, que los crea y los destruye al final (ver "Apagar un ambiente"). Para mostrar el dashboard de Prod con tráfico y un aviso que llega, una corrida con `mantener_prod` un rato antes, y después se baja.

**Prender Dev para una sesión**, si Dev existe y está pausado. Si no existe, como desde el 2026-12-02, se crea como dice el punto anterior. Con Dev pausado, de una de estas dos formas:
- **Con el CD**: `hasta = dev` y `pausar_dev` desmarcado. Despliega el SHA que se elija y arranca la base si está parada.
- **A mano**: primero la base, `aws rds start-db-instance --db-instance-identifier tero-dev` y `aws rds wait db-instance-available --db-instance-identifier tero-dev`, y después el `plan` y el `apply` de siempre, que devuelven los servicios a las tareas del `.tfvars`. Con la base parada, los servicios no arrancan y el apply falla por el circuit breaker.

**Pausarlo al terminar**, desde la raíz del repo, en Git Bash. Lee de `cd.yml` las imágenes de Terraform y del CLI de AWS. Las credenciales tienen que estar exportadas en la terminal, porque los contenedores no ven `~/.aws`:

```bash
eval "$(aws configure export-credentials --format env | tr -d '\r')"   # de ~/.aws/credentials, sin el \r que deja el CLI de AWS en Windows
bash scripts/cd/pausar.sh
```

Deja `infra/` inicializado contra el estado de Dev: antes de un plan a mano de otro ambiente, va su `init`. No hay que correrlo mientras otra persona trabaja en Dev.

Además, la cuota de Fargate por defecto es de 6 vCPU, y con los tres ambientes prendidos un despliegue de Prod puede no entrar.

### En qué cuenta

Cada persona tiene su propio lab. Los tres ambientes y el bucket del estado van en **el lab de Nacho** (`ignaciocomp`). Así, el `plan` y el `apply` se corren con las credenciales de una sesión de ese lab, y el CD (#26) también.

## Uso

Requisitos: Terraform 1.11 o posterior (por los atributos write-only) y credenciales de AWS en el entorno.

Los comandos están en bash. En Windows, tres cuidados:

- **Git Bash:** el CLI de AWS termina la salida con CRLF, así que un `$(aws ... --output text)` deja un `\r` al final. Se saca con `| tr -d '\r'`, como en el paso 1.
- **Git Bash, con argumentos que empiezan con `/`:** antes de pasárselos a un programa de Windows, como el CLI de AWS, Git Bash los convierte en rutas de Windows. `aws logs tail /aws/lambda/tero-dev-alertas` busca el grupo `C:/Program Files/Git/aws/lambda/tero-dev-alertas`, que no existe. Esos comandos van con `MSYS_NO_PATHCONV=1` adelante, como `MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/tero-dev-alertas`.
- **PowerShell 5.1:** un argumento con un punto, como `-var-file=envs/dev.tfvars`, le llega cortado a Terraform (`-var-file=envs/dev` y `.tfvars`). Pasa igual con `-backend-config=...`, `-out=...` y `-target=...`. Van entre comillas: `"-var-file=envs/dev.tfvars"`.

### 1. Crear el bucket del estado (una sola vez, a mano)

Es lo único que no crea Terraform: el estado tiene que existir antes que todo lo demás.

```bash
export TF_STATE_BUCKET="tero-tfstate-$(aws sts get-caller-identity --query Account --output text | tr -d '\r')"
aws s3api create-bucket --bucket "$TF_STATE_BUCKET" --region us-east-1
aws s3api put-bucket-versioning --bucket "$TF_STATE_BUCKET" --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket "$TF_STATE_BUCKET" \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

El lock lo hace S3 (`use_lockfile`), sin tabla de DynamoDB. El versionado guarda las versiones anteriores del estado, por si un archivo se corrompe. Para volver a una versión anterior de la aplicación, no se toca el estado (ver "Volver a una versión anterior").

### 2. Elegir el ambiente y planificar

```bash
# El bucket del paso 1. Si ya existía, o en otra terminal, la variable se define igual:
export TF_STATE_BUCKET="tero-tfstate-$(aws sts get-caller-identity --query Account --output text | tr -d '\r')"
cd infra
terraform init -reconfigure \
  -backend-config=backends/dev.s3.tfbackend \
  -backend-config="bucket=$TF_STATE_BUCKET"

terraform plan -var-file=envs/dev.tfvars -var="image_tag=<SHA de main>" -out=dev.tfplan
terraform apply dev.tfplan
```

- **`-reconfigure`** es necesario al cambiar de ambiente: cada uno tiene su propio estado (`tero/<ambiente>/terraform.tfstate`). Ojo: nada impide planificar Dev contra el estado de Prod si te olvidás del `init`. Antes de aplicar, mirá que el plan diga `tero-<ambiente>`.
- **El zip de la Lambda de alertas se arma en el plan**, en `infra/.build/alertas.zip` (git lo ignora). El `apply` de un plan guardado lo necesita, así que el plan y el apply van en la misma máquina. Por eso el CD planea y aplica en el mismo job ([ADR 0007](../docs/adr/0007-cd.md)).
- **`image_tag`** es el SHA completo de un commit de `main` que el CI publicó en GHCR. No va en el `.tfvars`: el CD (#26) pasa el mismo SHA a Dev, Test y Prod. Una etiqueta como `latest` o `main` no se acepta.
- **`admin_allowed_cidrs`** está vacío en los tres ambientes, así que el panel de admin no es accesible hasta que se agregue un rango (por ejemplo, la IP de quien lo usa, con `/32`). `0.0.0.0/0` no se acepta.
- **El `apply` espera a que terminen los despliegues** (`wait_for_steady_state`). Si las tareas nuevas no arrancan, ECS vuelve a la versión anterior y el `apply` falla.
- **Los planes guardados** (`*.tfplan`) no se commitean.

### Primer apply de un ambiente

RDS crea solo la base `orders`. catalog sale con error si no encuentra `catalogdb`, y carts no levanta sin `cartdb` y su tabla `cart_items`, que en compose crea `init-db.sql`. Con `wait_for_steady_state`, el circuit breaker corta esos dos despliegues y el apply falla. Por eso, el primer apply de un ambiente (y cada vez que se recrea Test o Prod) va en tres pasos. Así se levantó Dev el 28/11, en PowerShell (`$dir` es una carpeta fuera del repo y `$sha`, el `image_tag`):

**Fase 1: todo, con catalog y carts en 0.** Un `-var-file` aparte pisa solo `services`: es el mismo mapa del `.tfvars` del ambiente, con `desired_count = 0` en esos dos.

```powershell
@'
services = {
  ui       = { cpu = 256, memory = 512, desired_count = 1 }
  catalog  = { cpu = 256, memory = 512, desired_count = 0 }
  carts    = { cpu = 256, memory = 512, desired_count = 0 }
  orders   = { cpu = 256, memory = 512, desired_count = 1 }
  checkout = { cpu = 256, memory = 512, desired_count = 1 }
  admin    = { cpu = 256, memory = 512, desired_count = 1 }
}
'@ | Set-Content -Encoding ascii "$dir\fase1.tfvars"
terraform plan "-var-file=envs/dev.tfvars" "-var-file=$dir\fase1.tfvars" "-var=image_tag=$sha" "-out=dev.tfplan"
terraform apply dev.tfplan
```

**Fase 2: una tarea única con `psql`** que crea `catalogdb`, `cartdb` y `cart_items`. Usa `LabRole` como rol de ejecución, la clave sale del secreto y la red es la de catalog: sus subredes, sus security groups (`app` y `db-clients`) y, en Dev y Test, IP pública, porque no hay NAT. `$dir\db-init.json` es esta task definition, con `<LabRole>`, `<db_address>` y `<db_secret_arn>` reemplazados (el ambiente va en `family` y en el grupo de logs):

```json
{
  "family": "tero-dev-db-init",
  "requiresCompatibilities": ["FARGATE"],
  "networkMode": "awsvpc",
  "cpu": "256",
  "memory": "512",
  "executionRoleArn": "<LabRole>",
  "containerDefinitions": [{
    "name": "db-init",
    "image": "public.ecr.aws/docker/library/postgres:16-alpine@sha256:f2f98726820d0342055351c6e9d36e705f5bfffb3dd53ff556325114b08afb6d",
    "essential": true,
    "environment": [
      { "name": "PGHOST", "value": "<db_address>" },
      { "name": "PGUSER", "value": "retail_user" },
      { "name": "PGDATABASE", "value": "orders" },
      { "name": "PGSSLMODE", "value": "require" }
    ],
    "secrets": [{ "name": "PGPASSWORD", "valueFrom": "<db_secret_arn>:password::" }],
    "entryPoint": ["sh", "-c"],
    "command": ["psql -c 'CREATE DATABASE catalogdb'; psql -c 'CREATE DATABASE cartdb'; psql -v ON_ERROR_STOP=1 -d cartdb -c 'CREATE TABLE IF NOT EXISTS cart_items (customer_id VARCHAR(255) NOT NULL, item_id VARCHAR(255) NOT NULL, quantity INTEGER NOT NULL, unit_price INTEGER NOT NULL, PRIMARY KEY (customer_id, item_id))' && psql -l"],
    "logConfiguration": {
      "logDriver": "awslogs",
      "options": {
        "awslogs-group": "/tero/dev/catalog",
        "awslogs-region": "us-east-1",
        "awslogs-stream-prefix": "db-init"
      }
    }
  }]
}
```

```powershell
aws iam get-role --role-name LabRole --query Role.Arn --output text   # <LabRole>
terraform output -raw db_address                                    # <db_address>
terraform output -raw db_secret_arn                                 # <db_secret_arn>
aws ecs register-task-definition --cli-input-json "file://$dir\db-init.json"
$net = aws ecs describe-services --cluster tero-dev --services catalog --query 'services[0].networkConfiguration' --output json
[IO.File]::WriteAllText("$dir\db-init-net.json", ($net -join "`n"))
$task = aws ecs run-task --cluster tero-dev --launch-type FARGATE --task-definition tero-dev-db-init --network-configuration "file://$dir\db-init-net.json" --query 'tasks[0].taskArn' --output text
aws ecs wait tasks-stopped --cluster tero-dev --tasks $task
aws ecs describe-tasks --cluster tero-dev --tasks $task --query 'tasks[0].containers[0].exitCode'
```

El `wait` termina bien aunque falle `psql`: lo que importa es que el `exitCode` dé 0. Si no, el detalle está en `/tero/<ambiente>/catalog`, en los streams `db-init`.

**Fase 3: el apply normal**, sin `fase1.tfvars`. Tiene que dar dos cambios: catalog y carts pasan a sus tareas. Con `force_new_deployment`, ECS arma un despliegue nuevo y reemplaza las tareas recién creadas, sin otro efecto.

El CD hace estas tres fases solo cuando el ambiente no existe (`scripts/cd/desplegar.sh`, ver el [ADR 0007](../docs/adr/0007-cd.md)). Los pasos de arriba quedan para hacerlo a mano.

### 3. Volver a una versión anterior

Está en el runbook [Volver a una versión anterior](../docs/runbooks/volver-a-una-version-anterior.md): qué SHA corre y cuál estaba, cómo volver con el CD o a mano, qué tiene que mostrar el plan antes de aplicar y cómo verificar. `terraform output image_tag` es el SHA del último apply, aunque haya fallado: no prueba que sea el que corre.

No se restaura una versión vieja del estado: el estado quedaría describiendo recursos que ya no son así, y el próximo `apply` podría dejar recursos huérfanos.

### 4. Rotar una clave

Cada clave tiene su versión en el `.tfvars` de cada ambiente. Para rotar, se sube la versión y se aplica:

| Variable | Qué cambia | Qué se redespliega |
|---|---|---|
| `db_password_version` | La contraseña de PostgreSQL, en RDS y en el secreto `tero-<ambiente>/db` | catalog, carts, orders y admin |
| `admin_secret_version` | La contraseña del panel y la clave de los JWT, en `tero-<ambiente>/admin` | admin. Las sesiones abiertas se cierran |
| `redis_password_version` | La contraseña de Redis, en ElastiCache y en `tero-<ambiente>/redis` | checkout |

Terraform genera el valor nuevo, lo escribe y fuerza el despliegue de los servicios que lo usan, porque ECS lee los secretos solo al arrancar cada tarea. Con la base, desde que RDS cambia la clave hasta que terminan los despliegues (unos minutos), las tareas viejas fallan al abrir conexiones nuevas: admin, por ejemplo, cierra las inactivas a los 10 s. Conviene rotar cuando no hay uso.

En Redis la clave anterior sigue entrando hasta la rotación siguiente, porque ElastiCache rota con `ROTATE` y guarda las dos últimas. Para revocar una que se filtró, se sube `redis_password_version` dos veces, en dos apply seguidos. Ninguna clave rota sola: cada cuánto se rotan está en el [ADR 0005](../docs/adr/0005-learner-lab-e-infraestructura.md#rotación-de-las-claves).

#### Si la base o Redis quedan con otra clave que el secreto

Terraform no guarda las claves: genera una nueva en cada corrida, y solo la manda a AWS cuando crea el recurso o cuando sube su versión. Si en una corrida se escribe solo uno de los dos lados, el recurso y el secreto quedan con claves distintas. Pasa en tres casos:

- **Se reemplaza la base o el replication group.** El plan lo marca con `must be replaced`, por ejemplo al cambiar el motor, el subnet group o el cifrado. El recurso nuevo arranca con la clave de esa corrida, y el secreto se queda con la anterior.
- **Un `apply` falla en el medio.** Por ejemplo, crea el secreto y falla al crear la base. El `apply` siguiente crea la base con otra clave.
- **Se vuelve a crear el secreto** (por ejemplo, si cambia su nombre) y la base o Redis siguen.

Se nota porque los servicios no se conectan: `password authentication failed` en los logs de catalog, carts, orders o admin, o `WRONGPASS` en los de checkout. La alarma de 5xx también se dispara.

Se arregla igual que una rotación: subir la versión de esa clave y aplicar. Esa corrida escribe la misma clave nueva en los dos lados y redespliega los servicios que la usan:

```bash
# en envs/<ambiente>.tfvars: db_password_version = 2 (o redis_password_version)
terraform apply -var-file=envs/<ambiente>.tfvars -var="image_tag=<SHA desplegado>"
```

Para no llegar a eso, si el plan va a reemplazar la base, el replication group o un secreto, conviene subir la versión de esa clave en el mismo `apply`. Si se destruye y se vuelve a crear todo el ambiente, no pasa: los dos lados se crean en la misma corrida, con la misma clave.

### 5. Apagar un ambiente

Dev y Test se destruyen directo:

```bash
terraform destroy -var-file=envs/test.tfvars -var="image_tag=$(terraform output -raw image_tag)"
```

Prod tiene protección contra borrado. Primero se apaga la protección y después se destruye. El apply va con el SHA desplegado, así no redespliega nada. Si Prod quedó a medio crear, ese apply retomaría lo pendiente: en ese caso se limita a los dos recursos con `-target=module.data.aws_db_instance.this -target=aws_lb.this` (solo los que estén en `terraform state list`), como hace `scripts/cd/destruir.sh`:

```bash
terraform apply   -var-file=envs/prod.tfvars -var="image_tag=$(terraform output -raw image_tag)" -var="deletion_protection=false"
terraform destroy -var-file=envs/prod.tfvars -var="image_tag=$(terraform output -raw image_tag)" -var="deletion_protection=false"
```

Un `destroy` de Prod sin apagar antes la protección falla en la base y en el ALB, pero borra lo demás, incluidos los tres secretos, sin recuperación. La base queda con una clave que el secreto nuevo no va a tener: al volver a aplicar, hay que subir `db_password_version` (y `redis_password_version`, si el replication group sigue).

Queda un snapshot final de la base, `tero-prod-final-<sufijo>`. Los secretos se borran en el momento (`secret_recovery_window_days = 0`), así que Prod se puede volver a crear enseguida. Los snapshots viejos se borran a mano cuando ya no sirven, con `aws rds delete-db-snapshot` (abajo).

#### Si el snapshot final ya existe

El sufijo (`random_id.final_snapshot`, en `modules/data`) se crea con el ambiente. Si Prod se destruye y se vuelve a crear, el snapshot siguiente lleva otro nombre. Pero si se reemplaza solo la base (el plan dice `must be replaced`), el sufijo sigue igual: la base vieja deja `tero-prod-final-<sufijo>`, y la nueva quiere dejar otro con el mismo nombre. RDS no lo acepta: el borrado siguiente de la base, sea el destroy o un segundo reemplazo, falla con `DBSnapshotAlreadyExists`. En Prod, el reemplazo solo llega a pasar con la protección contra borrado apagada: con ella, RDS no deja borrar la base vieja y el apply falla antes.

Por eso, si la base de Prod se reemplazó desde que se creó el ambiente, antes del destroy (o de reemplazarla otra vez) hay que borrar el snapshot de la base vieja. Solo pasa en Prod: Dev y Test no dejan snapshot final. Desde `infra/`, con el estado de Prod:

```bash
# El nombre que va a usar el destroy
terraform state show -no-color module.data.aws_db_instance.this | grep final_snapshot_identifier

# Los snapshots finales de Prod que hay en la cuenta
aws rds describe-db-snapshots --snapshot-type manual \
  --query "DBSnapshots[?starts_with(DBSnapshotIdentifier, 'tero-prod-final-')].[DBSnapshotIdentifier,SnapshotCreateTime,Status]" \
  --output table
```

Si ese nombre está en la lista, ese snapshot es el respaldo de la base vieja. Si todavía sirve, primero se copia con otro nombre:

```bash
aws rds copy-db-snapshot --source-db-snapshot-identifier tero-prod-final-<sufijo> --target-db-snapshot-identifier tero-prod-final-<sufijo>-copia
aws rds wait db-snapshot-available --db-snapshot-identifier tero-prod-final-<sufijo>-copia
```

Después se borra, y se espera a que RDS termine de borrarlo:

```bash
aws rds delete-db-snapshot --db-snapshot-identifier tero-prod-final-<sufijo>
aws rds wait db-snapshot-deleted --db-snapshot-identifier tero-prod-final-<sufijo>
```

Si el destroy ya falló con `DBSnapshotAlreadyExists`, la base sigue prendida, y cobrando. Se copia el snapshot si todavía sirve, se borra igual que arriba y se vuelve a correr el `terraform destroy` de Prod. El destroy que falló ya borró las salidas, así que `terraform output -raw image_tag` sale vacío: el SHA va a mano, y sirve cualquier SHA completo, porque el destroy no lo usa.

### 6. Pruebas sin AWS

```bash
terraform init -backend=false
terraform fmt -check -recursive
terraform validate
terraform test -var-file=envs/dev.tfvars    # y lo mismo con test y prod
```

El CI corre lo mismo en cada PR y en cada push a `main` (job `Terraform (fmt, validate y pruebas)`, ver el [ADR 0003](../docs/adr/0003-ci-y-quality-gates.md#terraform)), con Terraform 1.16.6.

`terraform test` arma el plan completo de cada ambiente con providers simulados, sin credenciales ni costo. Además comprueba:

- los seis servicios y sus grupos de logs;
- que los seis esperan a que el despliegue termine (`wait_for_steady_state`) y se pueden redesplegar sin cambiar la imagen (`force_new_deployment`);
- el ALB interno con sus cuatro listeners, o Service Connect;
- las llaves de cada servicio: la base para catalog, carts, orders y admin, Redis para checkout, y el ALB interno para ui y checkout, y para nadie más;
- las reglas de Prod, también en lo que planifican los módulos (Multi-AZ y el NAT);
- los dos caminos de IAM, y que en el lab las tareas van sin rol;
- que la versión de cada clave llega a su secreto y a RDS o ElastiCache, y redespliega los servicios que la usan;
- que no se acepten un `image_tag` que no sea un SHA, un admin abierto a internet ni un mapa de servicios incompleto;
- las alarmas: una de 5xx, que también ve la tienda caída (los 503 sin target), y una de memoria por servicio, con sus umbrales, y que sin datos no se disparen;
- que cada mail de `alarm_emails` se suscriba al tópico de avisos, y que no se acepten mails inválidos ni umbrales fuera de rango;
- la Lambda de alertas (`tests/alertas.tftest.hcl`): en el lab usa `LabRole`, y en cuenta propia, un rol con solo ocho acciones; escucha en el tópico de las alarmas, con el permiso solo desde ahí, y publica en el de avisos, así que no hay loop; si falla, el evento va a avisos (`on_failure`, un reintento y 15 minutos), y las dos alarmas de respaldo avisan directo a avisos; la función, con su grupo de logs, Python 3.13, fuera de la VPC y los seis grupos de los servicios; el interruptor `alertas_apagada`, y el dashboard con la Lambda.

`plan.tftest.hcl` mira lo que planifican los módulos, y no solo las variables que reciben: `data`, `network` y `ecs-service` tienen outputs para eso. Así, si alguien saca Multi-AZ o el NAT de un módulo, el `force_new_deployment` de los servicios, o abre la base o Redis a otro security group, la prueba falla. Para comparar security groups les da IDs fijos con `override_during = plan`, porque en el plan no se conocen.

`alertas.tftest.hcl` necesita que los ARN tengan valor ya en el plan, así que usa `override_during = plan` y valores fijos en los mocks. Arma el zip de verdad: si falta `serverless/alertas/src/alertas.py`, falla.

## Observabilidad

Está en `observability.tf` y en `alertas.tf`. Usa solo las métricas que AWS publica sin costo (`AWS/ApplicationELB`, `AWS/ECS`, `AWS/RDS`, `AWS/ElastiCache`, `AWS/Lambda` y `AWS/SNS`) y los logs JSON de los servicios (#24). No hace falta Container Insights.

### Cómo llega un aviso

```text
alarma ──> SNS tero-<ambiente>-alarmas ──> Lambda tero-<ambiente>-alertas ──> SNS tero-<ambiente>-avisos ──> mails
```

- **Las alarmas avisan al tópico `tero-<ambiente>-alarmas`**, al dispararse y al volver a OK. Su único suscriptor es la Lambda de alertas.
- **La Lambda arma el aviso** con lo que el mail de CloudWatch no trae: el SHA que corre y desde cuándo, el estado de cada servicio en ECS, las tareas que ECS detuvo y los últimos errores de los logs, con los links al runbook, al dashboard y a Logs Insights. Lo publica en `tero-<ambiente>-avisos`, donde están los mails. Cómo funciona y qué trae: [`serverless/alertas`](../serverless/alertas/README.md) y el [ADR 0006](../docs/adr/0006-lambda-de-alertas.md).
- **Si la Lambda falla**, la alarma no se pierde: Lambda reintenta una vez y manda el evento crudo a avisos (`on_failure`), y dos alarmas de respaldo avisan directo a avisos (ver la tabla de abajo).
- **Para apagar la Lambda** sin borrarla, `alertas_apagada = true`: los avisos llegan crudos. En una emergencia alcanza con la CLI, pero el próximo `apply` la vuelve a prender si la variable sigue en `false` (ver el runbook).

### Alarmas

| Alarma | Se dispara si | Avisa a | Runbook |
|---|---|---|---|
| `tero-<ambiente>-alb-5xx` | Más del 5 % de los requests al ALB público (la tienda y admin) terminan en 5xx, de un servicio o del ALB, en 3 de los últimos 5 minutos, con al menos 20 requests por minuto. También con la tienda entera caída (ui sin tareas) | alarmas, y de ahí, la Lambda | [alarma-5xx.md](../docs/runbooks/alarma-5xx.md) |
| `tero-<ambiente>-<servicio>-memoria` (una por servicio) | La tarea que más memoria usa pasa el 85 % de lo reservado, 3 minutos seguidos. Al 100 %, ECS la mata | alarmas, y de ahí, la Lambda | [alarma-memoria.md](../docs/runbooks/alarma-memoria.md) |
| `tero-<ambiente>-alertas-errores` | La Lambda de alertas falló al menos una vez en los últimos 5 minutos | avisos, directo | [alarma-lambda-alertas.md](../docs/runbooks/alarma-lambda-alertas.md) |
| `tero-<ambiente>-alarmas-sin-entregar` | Un cambio de estado no le llegó a la Lambda: SNS no la pudo invocar, o el tópico de alarmas ya no tiene su suscripción | avisos, directo | [alarma-lambda-alertas.md](../docs/runbooks/alarma-lambda-alertas.md) |

Los umbrales se cambian por ambiente con `alarm_5xx_percent`, `alarm_min_requests` y `alarm_memory_percent`. Cada runbook explica cómo probar su alarma: solo el aviso, con `aws cloudwatch set-alarm-state`, o de punta a punta en Dev.

**Quién recibe los avisos.** Los mails no se versionan. Van en `infra/alarmas.auto.tfvars`, que git ignora y Terraform carga solo en cada `plan` y `apply` desde `infra/`, así ningún comando del README ni de los runbooks necesita pasarlos:

```bash
cp alarmas.auto.tfvars.example alarmas.auto.tfvars   # y poner los mails
```

- **Sin ese archivo, un `apply` borra las suscripciones.** Lo tiene que tener quien aplica, en la carpeta desde la que aplica.
- **Cada mail tiene que confirmar la suscripción:** AWS manda un mail con un link, y recién después llegan los avisos.
- **Los mails están en `tero-<ambiente>-avisos`** desde la Lambda de alertas (#29). Se mira con `aws sns list-subscriptions-by-topic --topic-arn "$(terraform output -raw avisos_topic_arn | tr -d '\r')"`.
- **En Test y Prod hay que confirmar de nuevo cada vez que se recrean**, porque el tópico es otro. Hasta que alguien confirma, las alarmas de ese ambiente no avisan. Antes de la defensa, confirmar los de Prod.
- **Los mails aparecen en el plan**, porque son la clave de cada suscripción (`for_each` no acepta valores sensibles).
- **El CD toma los mails del secret `ALARM_EMAILS`** y los enmascara uno por uno en el log, que es público (ADR 0007). Tiene que tener los mismos mails que `alarmas.auto.tfvars`: si no, cada apply en Dev, desde la máquina o desde el CD, borra y crea las suscripciones de los mails que no están en las dos listas, y esos mails no reciben avisos hasta confirmar de nuevo.

### Dashboard

`terraform output dashboard_url` da el link. Se lee de arriba abajo:

1. **Alarmas:** el estado de todas, de un vistazo. El texto de arriba lleva el link a los runbooks.
2. **La tienda (ALB público):**
   - **Requests por minuto:** sirven de referencia; una caída brusca también es una señal.
   - **Errores 5xx:** distingue los que devuelve un servicio de los del ALB. Un 503 del ALB indica que ui no tiene tareas sanas, o ninguna registrada.
   - **Latencia p50 y p95.**
3. **Cada servicio:** CPU y memoria por servicio. La memoria tiene marcado el umbral de la alarma.
4. **Los datos:** CPU, conexiones y espacio libre de PostgreSQL, y CPU y conexiones de Redis. Muchas conexiones de golpe suelen ser reconexiones después de un corte.
5. **Errores de los logs:** cuántos requests con 5xx registró cada servicio, y la tabla con los últimos errores (`service`, `msg`, `path`, `status`, `error`).
6. **La Lambda de alertas:** sus invocaciones, errores y duración, y lo que el tópico de alarmas publicó, le entregó y no le pudo entregar. Es lo que miran las dos alarmas de respaldo.
7. **Llamados entre servicios:** requests y 5xx del ALB interno, solo en el Learner Lab. Si la tienda da 5xx y acá también, el problema está en un backend.

## Learner Lab o cuenta propia

| | Learner Lab (hoy) | Cuenta propia |
|---|---|---|
| `lab_role_name` | `"LabRole"`: rol de ejecución. Las tareas van sin rol | `null`: Terraform crea un rol de ejecución que solo baja imágenes, escribe logs y lee los secretos del ambiente, y un rol de tarea sin permisos |
| Rol de la Lambda de alertas (sale de `lab_role_name`) | `LabRole`, cuya confianza incluye `lambda.amazonaws.com` | `tero-<ambiente>-alertas`, que solo escribe sus logs, lee los de los seis servicios, mira esos servicios y sus tareas en ECS y publica en avisos |
| `service_connect` | `false`: ALB interno (Cloud Map está denegado) | `true`: los servicios se llaman por nombre, como en compose |

## Secretos

Ningún secreto queda en el repositorio, en el plan ni en el estado:

- **Terraform los genera** con valores efímeros (`ephemeral "random_password"`). Los escribe con atributos write-only: `secret_string_wo` en Secrets Manager, `password_wo` en RDS y `auth_token_wo` en ElastiCache.
- **Hay tres secretos por ambiente:** `db` (usuario y contraseña de PostgreSQL), `admin` (contraseña del panel y clave de los JWT) y `redis` (contraseña de Redis).
- **ECS los lee** de Secrets Manager al arrancar cada tarea (`secrets` en la task definition). No van como variables de entorno en texto plano.
- **La contraseña de la base no la maneja RDS**, porque RDS la rotaría cada 7 días sin que las tareas se enteren. Se rota a mano (ver "Rotar una clave").

## Imágenes

Los seis paquetes de GHCR son públicos, así que ECS los baja sin credenciales. Si alguien los hace privados, el despliegue falla con `CannotPullContainerError`: haría falta `repositoryCredentials` con un token en Secrets Manager, o copiar las imágenes a ECR.

## Análisis estático

`infra/` pasa por el mismo Semgrep del CI, que trae reglas de Terraform. Los `nosemgrep` son de dos tipos, según el [ADR 0003](../docs/adr/0003-ci-y-quality-gates.md):

- **Riesgos aceptados**, con su ADR, su mejora prevista y su fecha de revisión, en el [ADR 0005](../docs/adr/0005-learner-lab-e-infraestructura.md#riesgos-aceptados): los listeners HTTP de los dos ALB y los access logs.
- **Falsos positivos:** los grupos de logs, los secretos y las variables de entorno de la Lambda de alertas "sin cifrar". Ya los cifran claves de AWS, y la regla solo pide una CMK propia (las variables de la Lambda, además, no llevan secretos: ver el [ADR 0006](../docs/adr/0006-lambda-de-alertas.md)).

## Pendiente

- **Crear `catalogdb` y `cartdb` desde Terraform.** Hoy las crea el CD con una tarea única de `psql` (fase 2 del primer apply). Desde Terraform haría falta un bastión o una Lambda solo para eso, porque la base está en subredes privadas ([ADR 0007](../docs/adr/0007-cd.md#alternativas-consideradas)). Queda como mejora.
- **Flow Logs de la VPC**, a un bucket S3 (ver el ADR 0005).
- **Health check de contenedor.** Las imágenes son distroless, sin shell ni `curl`. Hoy el circuit breaker se guía por el health check de los ALB.
- **HTTPS y access logs de los ALB:** son riesgos aceptados, con fecha de revisión en el ADR 0005.
- **La fase 2 de la Lambda de alertas:** una regla de EventBridge con las tareas de ECS que se detienen solas, para que un ciclo de OOM rápido o una tarea que no arranca avisen aunque las alarmas no lo vean (ver el ADR 0006).
