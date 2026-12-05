# Runbook: volver a una versión anterior

## Cuándo se usa

Un despliegue nuevo rompió algo y la versión anterior andaba. Por ejemplo:

- La [alarma de 5xx](alarma-5xx.md) o una de [memoria](alarma-memoria.md) se disparó justo después de un despliegue.
- Newman falla contra el ambiente con el SHA nuevo.
- Un servicio no arranca con la imagen nueva y el circuit breaker de ECS lo dejó en la versión anterior, pero el estado de Terraform dice otra cosa.

Si el problema no empezó con un despliegue, este runbook no lo arregla: volvé al runbook de la alarma.

**Límites:** vuelve el código, no los datos. catalog y orders migran la base al arrancar, así que si el SHA nuevo cambió el esquema, el anterior arranca sobre el esquema nuevo. Y vuelve las imágenes, no la infra: el `infra/` es el de tu copia de trabajo (ver "Antes de empezar").

**Tiempo:** unos 5 minutos, más lo que tarda ECS en cambiar las tareas: los seis servicios se despliegan a la vez, en unos minutos. Si Dev está pausado, suma unos 10 minutos para arrancar la base.

## Qué es "una versión" acá

Cada imagen se publica con el SHA completo del commit de `main` (ADR 0003), y los seis servicios de un ambiente corren el mismo SHA: la variable `image_tag` de Terraform. Volver atrás es **aplicar con el SHA anterior**. No se reconstruye nada ni se toca el estado de Terraform.

## Antes de empezar

Los comandos van en Git Bash. En PowerShell 5.1, los argumentos con punto sin comillas (`-var-file=envs/dev.tfvars`) se parten en dos: por eso acá van siempre entre comillas, que anda igual en los dos.

1. **El código de `main`, al día:** el plan aplica el `infra/` que haya en la copia de trabajo. Desde una rama vieja podría borrar lo que se agregó después, por ejemplo la Lambda de alertas.

   ```bash
   git switch main && git pull --ff-only && git status   # tiene que decir "nothing to commit"
   ```

2. **Las credenciales de una sesión del lab de Nacho**, donde están el estado y los ambientes (README de `infra/`, "Credenciales"). Si el ambiente no existe, como Dev desde el 2026-12-02, no hay a qué volver: primero se crea, en dos despliegues con dos SHA de `main` (README de `infra/`, "Qué queda prendido").
3. **`infra/alarmas.auto.tfvars`** con los mails de las alarmas (README de `infra/`, "Quién recibe los avisos"). Sin ese archivo, el plan borra las suscripciones.
4. **El `init` del ambiente**, en una terminal nueva:

   ```bash
   cd infra   # desde la raíz del repo
   export TF_STATE_BUCKET="tero-tfstate-$(aws sts get-caller-identity --query Account --output text | tr -d '\r')"
   terraform init -reconfigure "-backend-config=backends/<ambiente>.s3.tfbackend" "-backend-config=bucket=$TF_STATE_BUCKET"
   terraform output -raw cluster_name   # tiene que decir tero-<ambiente>
   ```

5. **Si es Dev y está pausado** (los servicios en 0 y la base parada, ver el README de `infra/`, "Qué queda prendido"), arrancar la base primero. Con la base parada, los servicios no arrancan, el circuit breaker corta y el apply falla, aunque la imagen ande. Antes, mirá en qué estado está: si dice `stopping` (por ejemplo, porque el CD acaba de pausar Dev), esperá a que diga `stopped`, porque recién ahí se puede arrancar:

   ```bash
   aws rds describe-db-instances --db-instance-identifier tero-dev --query 'DBInstances[0].DBInstanceStatus' --output text
   aws rds start-db-instance --db-instance-identifier tero-dev   # solo si dice stopped
   aws rds wait db-instance-available --db-instance-identifier tero-dev
   ```

## Primeros minutos: qué SHA está y cuál estaba

Qué corre ahora sale del servicio, no de la familia de task definitions. Después de un apply, la revisión más nueva de la familia es la del SHA nuevo, aunque el circuit breaker haya vuelto el servicio a la anterior. Primero, la task definition de cada servicio, y después su imagen:

```bash
aws ecs describe-services --cluster "tero-<ambiente>" --services ui catalog carts checkout orders admin \
  --query 'services[].[serviceName, taskDefinition]' --output table
aws ecs describe-task-definition --task-definition "tero-<ambiente>-ui:<revisión de arriba>" \
  --query 'taskDefinition.containerDefinitions[0].image' --output text
```

`terraform output -raw image_tag` es **el SHA del último apply**, aunque haya fallado: no prueba que sea el que corre.

El SHA al que volver sale de alguna de estas, en este orden:

1. **El resumen de la corrida del CD que desplegó el SHA que rompió** (pestaña Actions, workflow CD): en "SHA del último apply" está el que había antes. O el resumen de la corrida que pasó antes de esa, que además prueba que Newman pasó con él. Si el plan con ese SHA da `No changes.`, ese SHA es el que ya corre, no el anterior.
2. **La revisión anterior de la task definition** en ECS. El aviso de memoria de la Lambda trae la que corre como `familia:revisión`. Las anteriores se listan con `aws ecs list-task-definitions --family-prefix "tero-<ambiente>-ui" --status INACTIVE --sort DESC --max-items 3`, y cada una se mira con la misma consulta de arriba. Si AWS ya no la muestra, queda la fuente 3.
3. **El historial de `main`:** `git log --first-parent --format='%H %s' origin/main`. Como el CD se dispara a mano, el merge anterior no es necesariamente el que estaba desplegado. Para completar un SHA corto: `git rev-parse <corto>`.

El aviso de la Lambda de alertas sirve para saber qué corre y desde cuándo (trae el SHA que rompió, recortado a 7 caracteres), no cuál estaba antes. Terraform y el CD piden el SHA completo, de 40 caracteres.

Antes de volver, confirmá que el anterior **está en GHCR** (el CI lo publicó) y que **andaba**: si el problema ya estaba antes, volver no lo arregla.

```bash
for s in ui catalog carts checkout orders admin; do
  docker manifest inspect "ghcr.io/ignaciocomp/tero-$s:<SHA anterior>" > /dev/null && echo "$s publicada"
done
```

## Qué hacer

### Con el CD

Si el apply o Newman fallaron durante una corrida del CD y el ambiente ya tenía otro SHA, el CD ya volvió solo: el resumen de la corrida lo dice ("Rollback a ... hecho, y Newman pasa"). No hay nada más que hacer, salvo buscar la causa. Si el SHA al que volvió tampoco pasa, la corrida queda en rojo: seguí a mano. En una corrida normal, Test y Prod se crean de cero, así que no hay rollback: el job falla y el ambiente se destruye. Un Test o un Prod que quedó de una corrida con `mantener_test` o `mantener_prod`, como el de la defensa, sí tiene otro SHA, y ahí el CD vuelve a ese.

Para volver a mano con el CD (Actions > CD > Run workflow), con el SHA anterior. Necesita los secrets de una sesión vigente, que carga Nacho (README, "Entrega continua (CD)"):

- **Dev:** `hasta = dev` y `pausar_dev` **desmarcado**. Con la entrada por defecto, Dev queda pausado al terminar y no se puede verificar.
- **Test y Prod:** a mano, con Terraform (abajo). Con el CD, la corrida pasa por Dev y recrea Test de cero, y si no va con `mantener_prod` (y `mantener_test`), destruye Prod al final. Tarda bastante más que este runbook.

### A mano, con Terraform

Sirve en cualquier ambiente, también si el CD no está disponible. Desde `infra/`, con lo de "Antes de empezar":

```bash
terraform plan "-var-file=envs/<ambiente>.tfvars" "-var=image_tag=<SHA anterior>" "-out=rollback.tfplan"
```

**Leé el plan antes de aplicar** (ver [cómo interpretar un terraform plan](interpretar-terraform-plan.md)). Para un rollback tiene que decir:

- `tero-<ambiente>` en los recursos: si no, el `init` es de otro ambiente.
- Las seis task definitions **reemplazadas** (`-/+`): cada una pasa a una revisión nueva con la imagen del SHA anterior.
- Los seis servicios **actualizados en el lugar** (`~`), con la task definition nueva. En Dev pausado, además, con `desired_count` de 0 a lo del `.tfvars`.
- `Plan: 6 to add, 6 to change, 6 to destroy.` y, abajo, `Changes to Outputs:` con `~ image_tag`.
- **Nada más.** Si aparece la base, Redis, un secreto o el ALB, no es un rollback: frená y averiguá por qué.
- Si aparecen las suscripciones por mail (`aws_sns_topic_subscription.email[...]`) en `-` o en `+`, es por `alarmas.auto.tfvars`, o porque el secret `ALARM_EMAILS` del CD no tiene los mismos mails, no por el rollback: frená y conseguí el archivo antes de aplicar.

```bash
terraform apply rollback.tfplan
```

El apply espera a que los seis servicios terminen de desplegar (`wait_for_steady_state`). Si las tareas del SHA anterior tampoco arrancan, ECS corta y el apply falla. Antes de concluir que el problema no es la imagen, confirmá que la base esté `available` (paso 5 de "Antes de empezar").

En Prod, el despliegue levanta tareas nuevas antes de bajar las viejas: con Dev prendido, ese pico puede pasarse de la cuota de 6 vCPU de Fargate (ADR 0005). Si pasa, pausar Dev antes.

## Verificar

1. Los servicios corren la imagen del SHA anterior (la consulta de "Primeros minutos") y tienen las tareas que pide el `.tfvars`:

   ```bash
   aws ecs describe-services --cluster "tero-<ambiente>" \
     --services ui catalog carts checkout orders admin \
     --query 'services[].[serviceName, runningCount, desiredCount, deployments[0].rolloutState]' --output table
   ```

2. Newman pasa contra la tienda, desde la raíz del repo (README de `tests/newman`, "Contra un ambiente de AWS").
3. La alarma que sonó vuelve a OK en unos minutos.
4. **Si es Dev**, pausarlo al terminar, desde la raíz del repo y con las credenciales exportadas en la terminal, porque los contenedores no ven `~/.aws` (README de `infra/`, "Qué queda prendido"):

   ```bash
   eval "$(aws configure export-credentials --format env | tr -d '\r')"
   bash scripts/cd/pausar.sh
   ```

## Qué no hacer

- **No restaurar una versión vieja del estado** de Terraform desde el versionado del bucket. El estado describiría recursos que ya no son así, y el próximo apply podría dejar recursos huérfanos o borrar los nuevos.
- **No usar `:main` ni `latest` como `image_tag`.** Terraform no los acepta, y no dicen qué código corre.
- **No usar `-target`** para cambiar un solo servicio: los seis tienen que correr el mismo SHA.
- **No cambiar la imagen a mano** en la consola de ECS: el próximo apply la pisa, y el estado deja de decir la verdad.

## Después

- Abrir un issue con el SHA que falló, el síntoma y los logs, para corregirlo con un PR. El próximo despliegue de `main` lleva la corrección.
- Si se desplegó a mano, avisar al equipo: la próxima corrida del CD va a mostrar este SHA como "SHA del último apply".

## Cómo probarlo

**Con el CD, probado en Dev el 2026-11-30** ([la corrida](https://github.com/ignaciocomp/tero-devops/actions/runs/46468389939)): el gate falló a propósito con `a9e93bb`, el CD volvió solo a `6fce202` y Newman pasó, 12 de 12 (ADR 0007, "Primeras corridas"). **A mano, probado en Dev el 2026-12-02**, con `40be34c` desplegado y `d5e3f82`, el merge del #66, como versión anterior. El plan dio `Plan: 6 to add, 6 to change, 6 to destroy.`: las seis task definitions en `-/+`, los seis servicios en `~` y `~ image_tag` de `40be34c` a `d5e3f82`, y nada más. El apply tardó 2 minutos y medio, los seis servicios quedaron con la imagen de `d5e3f82` y Newman pasó 12 de 12. La vuelta a `40be34c`, con el mismo plan, tardó 3 minutos, y Newman volvió a pasar 12 de 12.

En Dev, prendido y con dos SHAs publicados:

- **Con el CD:** una corrida con `probar_rollback` y un SHA distinto del que tiene Dev. El gate falla a propósito y el CD vuelve solo al que estaba (ADR 0007). Si justo antes corrió otra que pausó Dev, el CD espera a que la base termine de pararse y la arranca: conviene correr la anterior con `pausar_dev` desmarcado.
- **A mano:** desplegar el SHA nuevo, después seguir "A mano, con Terraform" con el anterior, y verificar.
