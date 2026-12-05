# Runbook: rotar una credencial

## Cuándo se usa

- **Una credencial pudo quedar expuesta:** en un log, un issue, un PR, el chat o una captura. Se rota en el momento, en cualquier ambiente ([ADR 0005](../adr/0005-learner-lab-e-infraestructura.md), "Rotación de las claves").
- **Gitleaks encontró una credencial en un PR:** el check `Secretos (Gitleaks)` está en rojo. Ver "Si Gitleaks encuentra una credencial en un PR", más abajo.
- **Toca rotar.** Ninguna clave rota sola. Las tres de Dev se rotan a más tardar el 2026-12-31, salvo que antes Dev se destruya y se vuelva a crear, porque estrena claves. Test y Prod estrenan claves cada vez que se crean: se rotan solo si uno queda prendido más de un mes (ADR 0005).
- **La base o Redis quedaron con otra clave que el secreto:** `password authentication failed` en los logs de catalog, carts, orders o admin, o `WRONGPASS` en los de checkout. Se arregla igual que una rotación ([README de `infra/`](../../infra/README.md), "Si la base o Redis quedan con otra clave que el secreto").
- **Antes de cada corrida del CD:** las credenciales de la sesión del lab vencen, y hay que cargar las de una sesión nueva.

**Límites:** rotar deja sin uso la clave vieja desde ese momento, pero no deshace lo que alguien haya hecho con ella. En Redis, además, la anterior sigue entrando hasta la rotación siguiente.

**Tiempo:** una clave de un ambiente lleva un plan, un apply y el despliegue de los servicios que la usan: unos minutos. Si Dev está pausado, suma unos 10 minutos para arrancar la base.

## Qué credenciales hay

| Credencial | Dónde está | Cómo se rota | Qué se redespliega |
|---|---|---|---|
| Clave de PostgreSQL (`retail_user`) | RDS y el secreto `tero-<ambiente>/db` | Subir `db_password_version` en `envs/<ambiente>.tfvars` y aplicar | catalog, carts, orders y admin |
| Clave del panel de admin y de los JWT | El secreto `tero-<ambiente>/admin` | Subir `admin_secret_version` y aplicar | admin. Las sesiones abiertas se cierran |
| Clave de Redis | ElastiCache y el secreto `tero-<ambiente>/redis` | Subir `redis_password_version` y aplicar | checkout |
| Credenciales de la sesión del lab | `~/.aws/credentials` de quien aplica, y los secrets `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` y `AWS_SESSION_TOKEN` de los environments `dev`, `test` y `prod` | Cargar las de una sesión nueva | Nada: vencen solas con la sesión |
| `CLAVE_ESTADO` | El secret de los tres environments, y el gestor de contraseñas | Generar otra y cargarla en los tres | Nada |
| `ALARM_EMAILS` | El secret de los tres environments | No es una credencial: se cambia cuando cambian los mails | Las suscripciones de las alarmas, en el apply siguiente |

Las tres claves de cada ambiente no se escriben ni se leen a mano. Terraform genera un valor nuevo en cada corrida y lo manda a AWS solo cuando crea el recurso o cuando sube la versión, con atributos write-only: no queda en el plan ni en el estado (README de `infra/`, "Secretos"). Rotar es subir la versión.

## Primeros minutos

1. **¿Qué credencial es?** La tabla dice dónde está y cómo se rota. Si es de otro servicio, como un token de GitHub, se rota en ese servicio: este runbook no lo cubre.
2. **¿Dónde quedó?** El repo y los logs de Actions son públicos. Lo que llegó ahí se da por filtrado, aunque después se borre: cualquier clon lo conserva (ADR 0003, "Credenciales del commit inicial").
3. **¿El ambiente existe?** Test y Prod viven solo durante una corrida del CD, salvo con `mantener_test` o `mantener_prod`. Si ya se destruyó, no hay nada que rotar: se vuelve a crear con claves nuevas. El resumen de la última corrida del CD dice qué quedó prendido. Con el `init` del ambiente, un `terraform state list` vacío, o con "No state file was found!", quiere decir que no existe.
4. **¿Hay una sesión del lab de Nacho?** Todo lo que toca AWS la necesita. Los secrets de GitHub los carga Nacho, el dueño del repo ([README](../../README.md), "Entrega continua (CD)").
5. **¿Es urgente?** Una clave filtrada de un ambiente prendido se rota ya, a mano, y el PR va después. Una rotación programada va primero por PR, y se aplica con el CD o desde `main`.

## Qué hacer

### Una clave de un ambiente: base, admin o Redis

Se sube en 1 la versión de la clave en `envs/<ambiente>.tfvars` y se aplica. ECS lee los secretos solo al arrancar cada tarea: el `triggers` nuevo de cada servicio fuerza un despliegue, y las tareas nuevas leen la clave nueva. El plan tiene que mostrar esto:

| Versión | Qué muestra el plan |
|---|---|
| `db_password_version` | `aws_secretsmanager_secret_version.db` en `-/+`, con `# forces replacement` en `secret_string_wo_version`. La base en `~`, con `password_wo_version` de N a N+1. catalog, carts, orders y admin en `~`, con `triggers` nuevo. `Plan: 1 to add, 5 to change, 1 to destroy.` |
| `admin_secret_version` | `aws_secretsmanager_secret_version.admin` en `-/+`, y admin en `~`, con `triggers` nuevo. `Plan: 1 to add, 1 to change, 1 to destroy.` |
| `redis_password_version` | `aws_secretsmanager_secret_version.redis` en `-/+`, el replication group en `~`, con `auth_token_wo_version` de N a N+1, y checkout en `~`, con `triggers` nuevo. `Plan: 1 to add, 2 to change, 1 to destroy.` |

- **La clave no aparece:** se ve el número de versión.
- **Arriba aparece además** `data.aws_iam_policy_document.alertas will be read during apply`, con `<=`: la política de la Lambda de alertas lee `module.service`, que espera a los tres secretos (`depends_on`), así que con cualquiera de las tres claves Terraform la lee recién en el apply. Se vio al rotar la de la base. No es un cambio ni cuenta en el resumen ([cómo interpretar un terraform plan](interpretar-terraform-plan.md)).
- **Las task definitions no cambian.** Si aparecen, el `image_tag` no es el del último apply, o el `.tfvars` trae otro cambio.
- **Con Dev pausado,** los seis servicios aparecen además con `desired_count` de 0 a lo del `.tfvars`, y el resumen cambia.
- **Cualquier otra cosa, frená:** `main` trae otro cambio de infraestructura, o alguien cambió algo a mano ([cómo interpretar un terraform plan](interpretar-terraform-plan.md)).

#### Con el CD

Solo para Dev: Test y Prod se crean de cero en cada corrida, con claves nuevas.

1. **Un PR** que sube la versión en `envs/dev.tfvars`, revisado y mergeado como cualquier cambio ([ADR 0002](../adr/0002-estrategia-de-ramas.md)).
2. **Las credenciales de una sesión nueva** en los environments (ver "Las credenciales de la sesión del lab").
3. **Actions > CD > Run workflow**, desde `main`, con `hasta = dev` y, como `sha`, el del último apply de Dev: `terraform output -raw image_tag`, o el que dejó la última corrida del CD. Así el plan es solo la rotación.
4. **En el resumen**, la línea "Plan `dev`" tiene que coincidir con la tabla, y al final tiene que decir "Resultado: ... desplegado en dev, y Newman pasa". Newman prueba la base y Redis con las claves nuevas.

El CD aplica el plan sin esperar a que alguien lo lea. Si `main` puede traer cambios de `infra/` que Dev todavía no tiene, generá antes el plan a mano y leelo. Si Dev estaba pausado, el CD arranca la base. Al terminar, con `pausar_dev` marcado, que es el valor por defecto, lo pausa aunque estuviera prendido: desmarcalo si alguien trabaja en Dev o si después vas a seguir con "Verificar".

#### A mano, con Terraform

Sirve en cualquier ambiente, y es el camino si la clave se filtró. En Git Bash:

1. **Una rama** sobre `main` al día, con la versión subida en 1 en `infra/envs/<ambiente>.tfvars`:

   ```bash
   git switch main && git pull --ff-only && git switch -c infra/rotar-<clave>-<ambiente>
   ```

2. **Los pasos 2 a 5 de "Antes de empezar"** del runbook [Volver a una versión anterior](volver-a-una-version-anterior.md): las credenciales del lab de Nacho, `infra/alarmas.auto.tfvars`, el `init` del ambiente y, si es Dev y está pausado, la base arrancada.
3. **El plan**, desde `infra/`, con el SHA del último apply, así no cambia ninguna imagen:

   ```bash
   terraform plan "-var-file=envs/<ambiente>.tfvars" "-var=image_tag=$(terraform output -raw image_tag | tr -d '\r')" "-out=rotacion.tfplan"
   ```

4. **Leelo contra la tabla.** Si coincide:

   ```bash
   terraform apply rotacion.tfplan
   ```

   El apply espera a que terminen los despliegues (`wait_for_steady_state`). Con la base, desde que RDS cambia la clave hasta que terminan, las tareas viejas fallan al abrir conexiones nuevas: conviene rotar cuando no hay uso (README de `infra/`, "Rotar una clave"). Con Redis no pasa: la clave anterior sigue entrando. En Prod, con Dev prendido, el despliegue puede pasarse de la cuota de Fargate: pausá Dev antes (README de `infra/`, "Qué queda prendido").
5. **El PR con el `.tfvars`**, enseguida. Hasta que entre a `main`, un apply desde `main`, como el del CD o el de un rollback, baja la versión, y eso es otra rotación.

#### Redis: revocar una clave filtrada

ElastiCache rota con `ROTATE`: agrega la clave nueva y guarda la anterior, que sigue entrando hasta la rotación siguiente. Para que la filtrada deje de servir hacen falta dos apply seguidos, uno con N+1 y otro con N+2 (README de `infra/`, "Rotar una clave"), y el PR deja N+2. A mano es más corto: con el CD serían dos PRs y dos corridas.

### Las credenciales de la sesión del lab

Las usan quien aplica desde su máquina y el CD. Duran lo que la sesión, unas 4 horas: no se rotan, se reemplazan por las de una sesión nueva.

1. **Start Lab** en el lab de Nacho, y el bloque de **AWS CLI** de **AWS Details** a `~/.aws/credentials` (README de `infra/`, "Credenciales").
2. **`aws sts get-caller-identity`** tiene que mostrar el rol `voclabs`.
3. **Para el CD, cargarlas en los tres environments**, justo antes de correr. Las carga Nacho, en Git Bash:

   ```bash
   eval "$(aws configure export-credentials --format env | tr -d '\r')"
   for ambiente in dev test prod; do
     for nombre in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN; do
       printf '%s' "${!nombre}" | gh secret set "$nombre" --env "$ambiente" --repo ignaciocomp/tero-devops
     done
   done
   ```

   Sin `--body`, `gh secret set` lee el valor de la entrada estándar: no queda en la línea de comandos ni en el historial. `tr -d '\r'` saca el fin de línea de Windows que deja el CLI de AWS en Git Bash (README de `infra/`, "Uso").

**Si se filtraron:** vencen con la sesión. Avisá al equipo y cargá las de una sesión nueva antes de la próxima corrida. Nunca van en un issue, un PR ni el chat.

### `CLAVE_ESTADO`

Cifra el `errored.tfstate` cuando un apply del CD se corta ([ADR 0007](../adr/0007-cd.md)). Es una sola para los tres environments y está también en el gestor de contraseñas, porque GitHub no la vuelve a mostrar. Se cambia si se filtró, o si se perdió la copia del gestor.

1. **Si una corrida del último día dejó un artifact `estado-*`, descifralo antes:** está cifrado con la clave anterior (runbook [Diagnosticar un pipeline que falló](diagnosticar-un-pipeline.md), "Recuperar un estado sin guardar").
2. **Generá la nueva y guardala en el gestor** antes de cargarla: `openssl rand -hex 32` (README, "Antes de la primera corrida").
3. **Cargala en los tres environments**, pegándola desde el gestor cuando `read` la pide:

   ```bash
   read -rs CLAVE_ESTADO
   for ambiente in dev test prod; do
     printf '%s' "$CLAVE_ESTADO" | gh secret set CLAVE_ESTADO --env "$ambiente" --repo ignaciocomp/tero-devops
   done
   unset CLAVE_ESTADO
   ```

### `ALARM_EMAILS`

No es una credencial, pero es un secret de los tres environments y se carga igual. Lleva los mismos mails que `infra/alarmas.auto.tfvars`, como lista en JSON, con el formato del README ("Antes de la primera corrida"). Si las dos listas difieren, cada apply en Dev, a mano o con el CD, borra y crea las suscripciones de los mails que no están en las dos (README de `infra/`, "Quién recibe los avisos").

```bash
read -r ALARM_EMAILS   # la lista en JSON, la misma de alarmas.auto.tfvars
for ambiente in dev test prod; do
  printf '%s' "$ALARM_EMAILS" | gh secret set ALARM_EMAILS --env "$ambiente" --repo ignaciocomp/tero-devops
done
unset ALARM_EMAILS
```

Si la lista no es válida, el CD corta antes del plan (`cargar_mails`, en `scripts/cd/lib.sh`). Cada mail nuevo tiene que confirmar la suscripción con el link que manda AWS.

### Si Gitleaks encuentra una credencial en un PR

El check `Secretos (Gitleaks)` falla con cualquier hallazgo que no esté en `.gitleaksignore`, y con él en rojo GitHub no deja mergear (ADR 0002). Gitleaks escanea todo el historial: el commit que trajo el valor sigue fallando aunque otro commit lo saque.

1. **Mirá qué encontró.** El resumen de la corrida dice cuántos hallazgos hay. El log del paso "Gitleaks sobre todo el historial" los lista (`--verbose`) con la regla, el archivo, la línea, el commit y el fingerprint, con el valor tapado (`--redact`). El reporte JSON no se sube. En local, el comando de "Cómo repetirlo" del [informe de seguridad](../informes/seguridad.md), con `--verbose` como en el CI.
2. **¿Es real?** Las reglas propias de `.gitleaks.toml` encuentran contraseñas de baja entropía: un valor literal en el compose o en `.env.example`, un `requirepass` de Redis y un valor por defecto en el código, como `process.env.X_PASSWORD || 'admin'`. Las reglas por defecto encuentran tokens y claves con formato conocido.
   - **Si es real**, porque sirve o sirvió en algún lado, rotala primero, con la sección de arriba que corresponda. Si es un valor del `.env` de compose, se cambia en el `.env` de cada máquina que lo use: la base toma la clave nueva recién después de `docker compose down -v`, que borra sus datos, y Redis, con `docker compose up -d --force-recreate redis` (README, "Inicio rápido" y "TLS y contraseñas"). Revertir el commit no alcanza: ya quedó en el historial ([ADR 0003](../adr/0003-ci-y-quality-gates.md), "Cómo se maneja una excepción").
   - **Si es un falso positivo**, no hay nada que rotar.
3. **Sacá el valor** en un commit nuevo de la rama. En compose, las claves salen del `.env`; en el código, no llevan valor por defecto (README, "Variables de entorno").
4. **Recién después, el fingerprint a `.gitleaksignore`**, con un comentario arriba: qué era, y cuándo se rotó o por qué es un falso positivo. El formato es `<commit>:<archivo>:<regla>:<línea>`, como las entradas que ya están. Si lo editás en Windows, que quede en LF: con CRLF, los fingerprints no coinciden cuando Gitleaks corre en local (`.gitattributes`).
5. **La excepción, explicada en la descripción del PR:** ninguna se agrega sin eso (ADR 0003).

Los comentarios `gitleaks:allow` en el código no cuentan (`--ignore-gitleaks-allow`): las excepciones están todas en `.gitleaksignore`, para revisarlas en un solo lugar.

## Verificar

**Una clave de un ambiente:**

1. **El apply terminó bien.** Espera a que terminen los despliegues, y falla si las tareas nuevas no arrancan.
2. **Los servicios tienen sus tareas y el despliegue terminó:**

   ```bash
   aws ecs describe-services --cluster "tero-<ambiente>" \
     --services ui catalog carts checkout orders admin \
     --query 'services[].[serviceName, runningCount, desiredCount, deployments[0].rolloutState]' --output table
   ```

   Justo después del apply, `rolloutState` puede seguir en `IN_PROGRESS` con las tareas ya corriendo: en la prueba del 2026-12-02 pasó a `COMPLETED` medio minuto después.

3. **Newman pasa contra la tienda**, desde la raíz del repo ([README de `tests/newman`](../../tests/newman/README.md), "Contra un ambiente de AWS"). Recorre catalog, carts y orders, que usan la base, y checkout, que usa Redis. A admin no lo prueba: su panel está cerrado mientras `admin_allowed_cidrs` esté vacío. El paso 2 muestra que sus tareas nuevas arrancaron con el secreto nuevo, pero el 4 no ve sus errores de clave: admin se conecta a la base recién cuando alguien usa el panel, y su health check no la toca. Su clave de la base es el mismo campo de `tero-<ambiente>/db` que usan los otros tres, y esa la prueba Newman.
4. **Ningún error de clave después del despliegue.** En CloudWatch → Logs Insights, con los grupos `/tero/<ambiente>/*`:

   ```text
   fields @timestamp, service, @message
   | filter @message like /password authentication failed|WRONGPASS/
   | sort @timestamp desc
   | limit 20
   ```

   Mientras el despliegue no terminó, puede haber alguno de las tareas viejas. Después, ninguno.
5. **La alarma de 5xx sigue en OK.**

Para verificar no hace falta leer el valor del secreto: alcanza con que los servicios se conecten.

**Los secrets del CD:** `gh secret list --env <ambiente> --repo ignaciocomp/tero-devops` muestra cuándo se cargó cada uno, en cada environment. Las credenciales de la sesión se prueban de verdad en la corrida siguiente: si sirven, el log del job sigue con `terraform init (<ambiente>)`; si no, corta con "No se pudo leer la cuenta de AWS".

**Gitleaks:** el check `Secretos (Gitleaks)` del PR en verde, y en el resumen, "Hallazgos en todo el historial: **0**".

## Qué no hacer

- **No pegar una credencial** en un issue, un PR, el chat o una captura, ni commitearla (README de `infra/`, "Credenciales").
- **No cambiar una clave a mano** en la consola de RDS, ElastiCache o Secrets Manager. El recurso y el secreto quedan con claves distintas, y Terraform no se entera, porque no guarda las claves. Se rota siempre subiendo la versión.
- **No usar `-target` para rotar.** El mismo apply tiene que escribir la clave en los dos lados y redesplegar los servicios que la usan.
- **No subir de a dos la versión de Redis en un solo apply** para revocar una clave: es una sola rotación, y la filtrada queda como la anterior, que sigue entrando.
- **No dejar la versión nueva solo en tu rama.** Hasta que el `.tfvars` entre a `main`, un apply desde `main` baja la versión y vuelve a rotar.
- **No agregar el fingerprint antes de rotar** una credencial real, ni usar `gitleaks:allow`.
- **No reescribir la rama del PR** para sacar el commit: el valor ya se publicó, y después de pedir revisión no se reescribe la historia ([CONTRIBUTING.md](../../CONTRIBUTING.md)).
- **No cambiar `CLAVE_ESTADO` sin guardarla antes en el gestor**, ni con un `estado-*` sin descifrar.
- **No cargar en `ALARM_EMAILS` otros mails que los de `alarmas.auto.tfvars`.**

## Después

- Si se rotó a mano, el PR con el `.tfvars`, revisado por la otra persona.
- Si algo se filtró, un issue con qué fue, dónde quedó, desde cuándo y cuándo se rotó. Sin el valor.

## Cómo probarlo

**La base, probada en Dev el 2026-12-02**, con "A mano, con Terraform" y Dev recién creado con `40be34c`: `db_password_version` de 1 a 2. El plan coincidió con la tabla: `Plan: 1 to add, 5 to change, 1 to destroy.`, con `secret_string_wo_version = 1 -> 2 # forces replacement`, `password_wo_version = 1 -> 2` y `triggers` nuevo en catalog, carts, orders y admin, más la política de la Lambda en `<=`. El apply tardó 4 minutos. Al terminar, los cuatro servicios tenían su tarea, con `rolloutState` todavía en `IN_PROGRESS`, que pasó a `COMPLETED` medio minuto después. Newman pasó 12 de 12, Logs Insights no encontró errores de clave, ni durante el despliegue ni después, y la alarma de 5xx siguió en OK.

**Gitleaks, probado el 2026-12-02** en una copia local del repo, con la imagen y las opciones del CI. `main` dio 0 hallazgos. Un commit con `POSTGRES_PASSWORD: algoreal123` en el compose dio 1, de la regla `tero-compose-env-literal-password`, con el valor tapado y el fingerprint `<commit>:docker-compose.yml:tero-compose-env-literal-password:19`. Sacar el valor en un commit nuevo lo dejó en 1, porque Gitleaks revisa todo el historial. Con el fingerprint en `.gitleaksignore`, en LF y con su comentario, volvió a 0.

**No se probaron** dos partes, porque usan las credenciales y los secrets de Nacho:

- **Las credenciales de la sesión en los environments:** el bucle de arriba. Se ejercita en la próxima corrida del CD, antes de la defensa: el job tiene que pasar `terraform init` con los secrets recién cargados.
- **`CLAVE_ESTADO`:** cifrar un archivo cualquiera con el comando de `scripts/cd/guardar-estado.sh` y descifrarlo con el de su encabezado, con la clave del gestor.

**Redis, ya probado:** la primera corrida del CD en Dev (46466863506, 2026-11-30) rotó la clave, porque Dev se había creado con `redis_password_version` en 1 y el `.tfvars` dice 2. El plan mostró `secret_string_wo_version = 1 -> 2 # forces replacement` y `auth_token_wo_version = 1 -> 2`, junto con el dashboard, las alarmas y la Lambda (`Plan: 26 to add, 7 to change, 7 to destroy.`), y después Newman pasó 12 de 12, con checkout contra Redis.

**La clave de admin** (`admin_secret_version`) no se rotó nunca, así que su fila de la tabla no se vio en un plan real. El mecanismo es el de la base, con un solo servicio, admin, y Newman no la prueba: se verifica con los pasos 1 y 2 de "Verificar".

## Guion para la defensa

Si el auditor pide rotar una credencial, la de la base de Dev muestra todo en pocos minutos, con Dev prendido. Dev está destruido desde el 2026-12-02: se vuelve a crear antes, con una sesión del lab (README de `infra/`, ["Qué queda prendido"](../../infra/README.md#qué-queda-prendido)). Como el Dev nuevo arranca con `db_password_version` en 2, en la defensa se sube a 3:

1. **Qué es y dónde está:** el secreto `tero-dev/db` y RDS, y los cuatro servicios que la leen al arrancar.
2. **Subir `db_password_version`** en `envs/dev.tfvars` y generar el plan.
3. **Leer el plan en voz alta:** el secreto se reemplaza, la base cambia de versión, los cuatro servicios se redespliegan y la clave no aparece.
4. **Aplicar y verificar** con Newman.
5. **Explicar por qué no rota sola:** RDS la rotaría cada 7 días, y las tareas que corren se quedarían con la vieja (ADR 0005). Y qué cambia con Redis (`ROTATE`) y con las credenciales del CD.
