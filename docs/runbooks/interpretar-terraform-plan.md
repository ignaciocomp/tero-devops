# Runbook: cómo interpretar un `terraform plan`

## Para qué

El plan dice qué va a hacer Terraform antes de hacerlo. Se lee **siempre antes de un apply**: es la última oportunidad de ver que se va a borrar la base, que el `init` es de otro ambiente o que un cambio chico arrastra otros grandes.

**Tiempo:** generar el plan lleva uno o dos minutos. Leerlo, otros tres.

## Cómo se genera

Desde `infra/`, con las credenciales del lab (README de `infra/`):

```bash
terraform init -reconfigure -backend-config=backends/<ambiente>.s3.tfbackend -backend-config="bucket=$TF_STATE_BUCKET"
terraform plan -var-file=envs/<ambiente>.tfvars -var="image_tag=<SHA>" -out=<ambiente>.tfplan
```

- `-out` guarda el plan: después, `terraform apply <ambiente>.tfplan` aplica exactamente eso, sin volver a calcular.
- El plan guardado necesita el zip de la Lambda de alertas que armó el plan (`infra/.build/`): se aplica en la misma máquina.
- Para volver a verlo: `terraform show <ambiente>.tfplan`.

## Cómo se lee

### El resumen, al final

```text
Plan: 2 to add, 6 to change, 2 to destroy.
```

Es lo primero que se mira. `No changes.` quiere decir que lo desplegado coincide con el código y las variables.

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
- `(write-only attribute)`: las claves de la base, de Redis y de admin. Terraform no las guarda ni las muestra (ADR 0004); solo las manda cuando cambia su `*_version`.

## Qué revisar, en este orden

1. **¿Es el ambiente correcto?** Los nombres tienen que decir `tero-<ambiente>`. Si dicen otro, el `init` quedó del ambiente anterior: `init -reconfigure` con el backend correcto.
2. **¿Hay algo en `-` o `-/+` que no esperabas?** En especial:
   - `module.data.aws_db_instance` o `aws_elasticache_replication_group`: reemplazarlos borra los datos y deja la clave del secreto desparejada (README de `infra/`, "Si la base o Redis quedan con otra clave que el secreto"). Frená.
   - Los secretos (`aws_secretsmanager_secret`): con la ventana de recuperación en 0, se borran sin vuelta.
   - El ALB o la VPC: cambian las URLs y se corta la tienda.
3. **¿Coincide el resumen con el cambio que hiciste?** Un cambio de imagen no debería crear ni borrar nada más que las task definitions.
4. **¿Hay errores o avisos?** `ExpiredToken` quiere decir que venció la sesión del lab: renovar las credenciales y volver a generar el plan.

## Los planes típicos de este proyecto

| Cambio | Qué tiene que mostrar el plan |
|---|---|
| Desplegar otro SHA (o volver a uno anterior) | Las seis `aws_ecs_task_definition` en `-/+` (revisión nueva con la imagen del SHA) y los seis `aws_ecs_service` en `~`. Nada más |
| Rotar una clave (`*_password_version` o `admin_secret_version`) | La versión del secreto en `~`, la base o el replication group en `~` (el atributo write-only), y los servicios que la usan en `~`, con `triggers` nuevo: así ECS los redespliega y leen la clave nueva |
| Cambiar `desired_count`, `cpu` o `memory` de un servicio | Ese servicio en `~`. Con `cpu` o `memory`, también su task definition en `-/+` |
| Cambiar los mails de `alarmas.auto.tfvars` | Las suscripciones por mail en `+` o `-`, con los mails a la vista: son la clave de cada una |
| Cambiar el código de la Lambda de alertas (desde el #56) | La función en `~`, con `source_code_hash` nuevo |
| Primer apply de un ambiente | Todo en `+`, y nada en `-` ni en `-/+` |
| Apagar la protección de Prod (`deletion_protection=false`) | La base y el ALB en `~`, con `deletion_protection` de `true` a `false`. Nada más |

Si el plan de un despliegue muestra más que eso, alguien cambió algo a mano en AWS (drift) o el código de `main` trae otro cambio de infraestructura: averiguá cuál antes de aplicar.

## Si el plan muestra algo raro

- **Drift (cambios hechos a mano):** el plan vuelve todo a lo que dice el código. Si el cambio a mano era necesario, pasalo al código por PR. Si no, el apply lo corrige.
- **Dev pausado:** con los servicios en 0, el plan los muestra en `~` con `desired_count` de vuelta al `.tfvars`. Es lo esperado.
- **Un recurso que el plan quiere crear y ya existe:** quedó fuera del estado, por ejemplo por un apply cortado. Ver README de `infra/`, "Si la sesión vence en medio de un apply".

## Cómo probarlo

En Dev:

1. Plan con el SHA desplegado (`terraform output -raw image_tag`): tiene que dar `No changes.`.
2. Plan con otro SHA publicado: tiene que dar lo de la primera fila de "Los planes típicos".
3. Plan con `-var="db_instance_class=db.t4g.small"`, sin aplicarlo: la base en `~`. Sirve para practicar leer un cambio sobre la base sin tocarla.
