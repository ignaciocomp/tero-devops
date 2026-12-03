# Runbook: cómo interpretar un `terraform plan`

## Para qué

El plan dice qué va a hacer Terraform antes de hacerlo. Se lee **siempre antes de un apply**: es la última oportunidad de ver que se va a borrar la base, que el `init` es de otro ambiente o que un cambio chico arrastra otros grandes. Lo usan el runbook [Volver a una versión anterior](volver-a-una-version-anterior.md), "Rotar una clave" y "Apagar un ambiente" del [README de `infra/`](../../infra/README.md), y el CD, que deja el resumen de cada plan en la corrida ([ADR 0007](../adr/0007-cd.md)).

**Tiempo:** generar el plan lleva uno o dos minutos. Leerlo, otros tres.

## Cómo se genera

En Git Bash, desde `infra/` y con lo de "Antes de empezar" del runbook [Volver a una versión anterior](volver-a-una-version-anterior.md): `main` al día, las credenciales del lab de Nacho, `alarmas.auto.tfvars` y, si es Dev y está pausado, la base arrancada. Los argumentos con punto van entre comillas, así no se parten en PowerShell 5.1. En PowerShell, además, la variable del bucket se escribe `$env:TF_STATE_BUCKET`.

```bash
terraform init -reconfigure "-backend-config=backends/<ambiente>.s3.tfbackend" "-backend-config=bucket=$TF_STATE_BUCKET"
terraform plan "-var-file=envs/<ambiente>.tfvars" "-var=image_tag=<SHA>" "-out=<ambiente>.tfplan"
```

- `-out` guarda el plan: después, `terraform apply <ambiente>.tfplan` aplica exactamente eso, sin volver a calcular.
- El plan guardado necesita el zip de la Lambda de alertas que armó el plan (`infra/.build/`): se aplica en la misma máquina.
- Para volver a verlo: `terraform show <ambiente>.tfplan`.

## Cómo se lee

### Las líneas de antes del plan

Cada plan imprime `Opening...` y `Closing...` de los cuatro `ephemeral.random_password` (las claves, ADR 0004): son unas 16 líneas. No son cambios: los recursos efímeros se generan en cada corrida y no quedan en el estado.

### El resumen, al final

```text
Plan: 6 to add, 6 to change, 6 to destroy.

Changes to Outputs:
  ~ image_tag = "<SHA de antes>" -> "<SHA nuevo>"
```

Es lo primero que se mira. Ese es el de desplegar otro SHA: las seis task definitions cuentan en "add" y en "destroy", porque se reemplazan. `Changes to Outputs` con `~ image_tag` es la mejor confirmación de que el plan despliega el SHA que pediste. `No changes.` quiere decir que lo desplegado coincide con el código y las variables.

### El símbolo de cada recurso

| Símbolo | Qué va a hacer | Ojo con |
|---|---|---|
| `+` | Crear | Nada, salvo que no lo esperaras |
| `~` | Cambiar en el lugar, sin borrar | Qué atributo cambia: la línea con `->` muestra el valor de antes y el de después |
| `-/+` | **Reemplazar**: borrar y crear de nuevo | La línea con `# forces replacement` dice qué atributo lo obliga. En la base o en Redis, se pierden los datos |
| `-` | **Borrar** | Cualquier recurso de datos o de red |
| `<=` | Leer un data source | Nada: no cambia nada |

### Valores que no se ven

- `(known after apply)`: AWS lo decide al crear el recurso, como un ARN o un ID.
- `(sensitive value)`: Terraform lo oculta, por ejemplo una variable marcada `sensitive`.
- `(write-only attribute)`: las claves de la base, de Redis y de admin (ADR 0004). Aparece solo al crear el recurso. Terraform no las guarda ni las muestra; solo las manda cuando cambia su `*_version`, y en una rotación lo que se ve es ese número, de N a N+1.

## Qué revisar, en este orden

1. **¿Es el ambiente correcto?** Los nombres tienen que decir `tero-<ambiente>`, pero eso solo no alcanza: los nombres salen del `.tfvars`, no del estado. Si el `init` quedó de otro ambiente, lo delatan los valores de antes, que son de ese otro ambiente, y reemplazos que no esperabas. Ante la duda, `init -reconfigure` con el backend correcto y `terraform output -raw cluster_name`.
2. **¿Hay algo en `-` o `-/+` que no esperabas?** En especial:
   - `module.data.aws_db_instance` o `aws_elasticache_replication_group`: reemplazarlos borra los datos y deja la clave del secreto desparejada (README de `infra/`, "Si la base o Redis quedan con otra clave que el secreto"). En Prod, además, la base vieja deja su snapshot final con el nombre que va a usar la nueva, y el destroy siguiente falla si no se borra antes (README de `infra/`, "Si el snapshot final ya existe"). Frená.
   - Un secreto (`aws_secretsmanager_secret`): con la ventana de recuperación en 0, se borra sin vuelta. Frená. No confundir con `aws_secretsmanager_secret_version`, que se reemplaza en cada rotación (ver la tabla de abajo).
   - El ALB o la VPC: cambian las URLs y se corta la tienda.
   - Las suscripciones por mail (`aws_sns_topic_subscription.email[...]`): si aparecen en `-` o en `+` sin que hayas tocado los mails, falta o cambió `alarmas.auto.tfvars`, o el secret `ALARM_EMAILS` del CD no tiene los mismos mails. Frená y conseguí el archivo.
3. **¿Coincide el resumen con el cambio que hiciste?** Un cambio de imagen no debería crear ni borrar nada más que las task definitions.
4. **¿Hay errores o avisos?** `ExpiredToken` quiere decir que venció la sesión del lab: renovar las credenciales y volver a generar el plan.

## Los planes típicos de este proyecto

| Cambio | Qué tiene que mostrar el plan |
|---|---|
| Desplegar otro SHA (o volver a uno anterior) | Las seis `aws_ecs_task_definition` en `-/+` (revisión nueva con la imagen del SHA) y los seis `aws_ecs_service` en `~`. `Plan: 6 to add, 6 to change, 6 to destroy.` y `~ image_tag` en los outputs. Nada más |
| Rotar una clave (`db_password_version`, `redis_password_version` o `admin_secret_version`) | La `aws_secretsmanager_secret_version` en `-/+`, con `# forces replacement` en `secret_string_wo_version`. La base o el replication group en `~` (`password_wo_version` o `auth_token_wo_version` de N a N+1; la clave no se ve). Los servicios que la usan en `~`, con `triggers` nuevo: así ECS los redespliega y leen la clave nueva. Rotar la de la base da `Plan: 1 to add, 5 to change, 1 to destroy.`. Con cualquiera de las tres, arriba aparece además `<= data.aws_iam_policy_document.alertas` (ver "A mano, en Dev", abajo) |
| Cambiar `desired_count`, `cpu` o `memory` de un servicio | Ese servicio en `~`. Con `cpu` o `memory`, también su task definition en `-/+` |
| Cambiar los mails de `alarmas.auto.tfvars` | Las suscripciones por mail en `+` o `-`, con los mails a la vista: son la clave de cada una |
| Cambiar el código de la Lambda de alertas (desde el #56) | La función en `~`, con `source_code_hash` nuevo |
| Cambiar `alarm_memory_percent`, como en "Cómo probarla" de la [alarma de memoria](alarma-memoria.md#cómo-probarla) | Las seis alarmas de memoria en `~`, con `threshold` y `alarm_description` nuevos, y el dashboard en `~`, porque el gráfico de memoria marca el umbral. `Plan: 0 to add, 7 to change, 0 to destroy.` |
| Primer apply de un ambiente | Fase 1: todo en `+`, y nada en `-` ni en `-/+`. Fase 3: catalog y carts en `~`, con `desired_count` de 0 al del `.tfvars` (las fases están en el [README de `infra/`](../../infra/README.md#primer-apply-de-un-ambiente)) |
| Apagar la protección de Prod (`deletion_protection=false`) | La base en `~`, con `deletion_protection` de `true` a `false`, y el ALB en `~`, con `enable_deletion_protection`. Sin `-target`, como en el README de `infra/`, arriba aparece además `data.aws_iam_policy_document.alertas` con `<=` (ver "A mano, en Dev", abajo). Nada más |

Si el plan de un despliegue muestra más que eso, alguien cambió algo a mano en AWS (drift) o el código de `main` trae otro cambio de infraestructura: averiguá cuál antes de aplicar.

## Si el plan muestra algo raro

- **Drift (cambios hechos a mano):** el plan vuelve todo a lo que dice el código. Si el cambio a mano era necesario, pasalo al código por PR. Si no, el apply lo corrige.
- **Dev pausado:** con los servicios en 0, el plan los muestra en `~` con `desired_count` de vuelta al `.tfvars`. Es lo esperado, pero el apply falla si la base sigue parada: arrancala antes.
- **Un recurso que el plan quiere crear y ya existe:** quedó fuera del estado, por ejemplo por un apply cortado. Ver README de `infra/`, "Si la sesión vence en medio de un apply".

## Cómo probarlo

**Visto con el CD, el 2026-11-30:** desplegar otro SHA en Dev dio `Plan: 6 to add, 6 to change, 6 to destroy.` (46468389939 y 46469940431). En 46469940431, en el primer apply de Test y de Prod, el plan de la fase 1 fue todo en `+` (`96 to add` y `100 to add`), y el de la fase 3 dejó catalog y carts en `~`, con `desired_count` de 0 a 1 en Test y de 0 a 2 en Prod (`Plan: 0 to add, 2 to change, 0 to destroy.`). Apagar la protección de Prod dejó la base y el ALB en `~`, con el mismo resumen.

**A mano, en Dev, el 2026-12-02**, recién creado con `40be34c`: el paso 1 dio `No changes.`, y el 3, `Plan: 0 to add, 1 to change, 0 to destroy.`, con la base en `~` y `instance_class = "db.t4g.micro" -> "db.t4g.small"`. Arriba aparece además `data.aws_iam_policy_document.alertas will be read during apply`, con `<=`: la política de la Lambda de alertas lee `module.service`, que espera a los tres secretos (`depends_on`), y los de la base y Redis dependen de `module.data`. Como la base tiene un cambio, Terraform la lee recién en el apply. Por lo mismo aparece al rotar cualquiera de las tres claves, o al apagar la protección de Prod sin `-target`. No cambia nada ni cuenta en el resumen. El paso 2 es el plan del rollback a mano, en "Cómo probarlo" de [Volver a una versión anterior](volver-a-una-version-anterior.md).

En Dev, **prendido** (pausado, el plan trae además los `desired_count`):

1. Plan con el SHA del último apply (`terraform output -raw image_tag`): tiene que dar `No changes.`.
2. Plan con otro SHA publicado: tiene que dar lo de la primera fila de "Los planes típicos".
3. Plan con `"-var=db_instance_class=db.t4g.small"`, sin aplicarlo: la base en `~`. Sirve para practicar leer un cambio sobre la base sin tocarla.
