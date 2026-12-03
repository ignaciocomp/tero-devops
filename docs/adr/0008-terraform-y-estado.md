# ADR 0008: Terraform, un estado por ambiente y los secretos fuera del estado

- **Estado:** aceptada
- **Fecha:** 2026-11-29
- **Relacionada con:** el issue #32 (ADRs que faltan), el #17 (base de Terraform, PR #44), el [ADR 0004](0004-tls-y-credenciales-hacia-los-datos.md) (claves hacia los datos), el [ADR 0005](0005-learner-lab-e-infraestructura.md) (Learner Lab) y la observación 5 de la auditoría: "no se puede repetir un despliegue de la misma manera".
- **Actualización (2026-12-02):** las pruebas miran también lo que planifican los módulos (#47). Ver "Pruebas sin AWS", y las pruebas por módulo en "Alternativas consideradas".

## Contexto

- El ADR 0005 decide dónde corre la infraestructura y qué cambia por el Learner Lab. Este registra cómo está armado el código de Terraform y su estado.
- Hay tres ambientes (Dev, Test y Prod) con la misma arquitectura y distinto tamaño: Prod tiene dos tareas por servicio (admin, una), base Multi-AZ, NAT y protección contra borrado.
- Test y Prod se crean y se destruyen seguido, para cuidar el crédito del lab, y Dev se pausa. El código tiene que poder levantar un ambiente de cero igual cada vez.
- Aplica quien tenga una sesión del lab de Nacho, donde están el estado y los ambientes (ADR 0005): hoy, desde su máquina (Windows, con Git Bash y PowerShell), y con el CD, desde GitHub Actions.
- La base, Redis y el panel de admin necesitan claves. El repositorio es público.

## Decisión

### Herramienta y versiones

- **Terraform**, con `required_version >= 1.11` porque los atributos write-only lo necesitan. Usamos la 1.16.6 en las máquinas, en el CI y en el CD.
- **Providers con versión acotada** (`~> 6.0` para AWS) y fijados en `.terraform.lock.hcl`, que se versiona con sus hashes. El CI y el CD corren `init -lockfile=readonly`: un provider distinto de lo que dice el lock hace fallar el `init`.

### Estructura

```text
infra/
├── *.tf              # el módulo raíz: un ambiente completo
├── envs/<ambiente>.tfvars
├── backends/<ambiente>.s3.tfbackend
├── modules/
│   ├── network/      # VPC, subredes, NAT opcional
│   ├── ecs-service/  # un servicio: logs, task definition y servicio
│   └── data/         # RDS y ElastiCache
└── tests/            # terraform test, con providers simulados
```

- **Un solo módulo raíz para los tres ambientes.** Lo que cambia entre ellos son variables (`envs/<ambiente>.tfvars`), así la arquitectura no puede divergir sin que se vea en un diff.
- **Tres módulos** para lo que se repite o tiene límites claros. Los seis servicios usan el mismo `ecs-service`, con un `for_each`.
- **`image_tag` no va en el `.tfvars`:** se pasa con `-var`, y solo acepta el SHA completo de un commit. Así el mismo código promueve la misma imagen por los tres ambientes ([ADR 0007](0007-cd.md)).

### Estado

- **Un estado por ambiente**, en S3 (`tero/<ambiente>/terraform.tfstate`), con cifrado, versionado del bucket y bloqueo de acceso público.
- **El lock lo hace S3** (`use_lockfile`), sin tabla de DynamoDB.
- **El bucket se crea a mano, una sola vez** (README de `infra/`): el estado tiene que existir antes que todo lo demás. Su nombre lleva la cuenta (`tero-tfstate-<cuenta>`), así que se pasa en el `init` y no se versiona.
- **El estado no lleva secretos.** Las claves se generan con `ephemeral "random_password"` y se escriben con atributos write-only (`password_wo`, `auth_token_wo`, `secret_string_wo`), que Terraform manda a AWS y no guarda. Para rotar una clave se sube su `*_version` (ADR 0004 y README de `infra/`).

### Pruebas sin AWS

`terraform test` arma el plan completo de cada ambiente con `mock_provider`. Comprueba las reglas de Prod, los dos caminos de IAM, las validaciones de las variables y las alarmas. Corre en el CI en cada PR (job `Terraform (fmt, validate y pruebas)`, [ADR 0003](0003-ci-y-quality-gates.md)).

Las pruebas son de la raíz, pero miran también lo que planifica cada módulo: `network`, `data` y `ecs-service` exponen outputs para eso (Multi-AZ, el NAT, la espera y el redespliegue de los servicios, las versiones de las claves, los security groups de cada servicio y a quién aceptan la base y Redis). Así, una regresión dentro de un módulo también hace fallar la prueba del ambiente que la sufre (#47).

## Alternativas consideradas

- **Workspaces de Terraform** (`terraform workspace`), con un solo backend. El ambiente queda guardado en `.terraform/`, no en el comando. Con nuestra forma pasa lo mismo con el backend, que también lo fija el `init` y queda en `.terraform/`, así que ninguna de las dos evita el error de aplicar contra el estado de otro ambiente. Con workspaces también se puede pasar un `.tfvars` por ambiente, y un diff mostraría las mismas diferencias. La diferencia real es dónde queda escrita la ruta del estado: acá, en el `.tfbackend` de cada ambiente, versionado; con workspaces, sale del nombre del workspace.
- **Una carpeta por ambiente** (`envs/dev/main.tf` y así), cada una llamando a los módulos. Es más explícito, pero el módulo raíz se triplica y un cambio de arquitectura hay que hacerlo tres veces. Con tres ambientes iguales salvo el tamaño, no lo justifica.
- **Terragrunt.** Resuelve la repetición de backends y variables, pero suma otra herramienta para dos personas y tres ambientes.
- **DynamoDB para el lock.** Era lo habitual antes de `use_lockfile`. Es un recurso más para crear a mano y pagar, sin ventaja para nosotros.
- **Estado local o en el repo.** Con applies desde una máquina y desde el CD, el estado tiene que estar en un lugar compartido y con lock. En el repo, además, quedaría a la vista de cualquiera.
- **Claves con `random_password` normal o `manage_master_user_password`.** El primero guarda la clave en el estado. El segundo deja que RDS la rote cada 7 días sin que las tareas se enteren (ADR 0005).
- **Pruebas por módulo** (un `tests/` en cada módulo), en lugar de outputs para las pruebas de la raíz (#47). Los módulos no se usan solos, y con las pruebas de la raíz cada regla se prueba con el `.tfvars` real de cada ambiente.

## Consecuencias

### A favor

- Un ambiente se levanta de cero con el mismo código y las mismas versiones. El CD lo hace en cada corrida con Test y Prod: el 2026-11-30 creó los dos de cero, en tres fases, y los destruyó al final (ADR 0007, "Primeras corridas").
- El diff de un PR muestra cualquier diferencia entre ambientes, porque está en un `.tfvars`.
- Leer el estado no da ninguna clave.
- Los errores de configuración se ven en el CI, sin credenciales ni costo.

### En contra, o a tener en cuenta

- **Hay que hacer `init -reconfigure` al cambiar de ambiente.** Si no, el plan apunta al estado del ambiente anterior. Que el plan diga `tero-<ambiente>` no lo detecta, porque los nombres salen del `.tfvars`: lo delatan los valores de antes, que son de otro ambiente, y reemplazos que no esperabas. Después del `init`, `terraform output -raw cluster_name` dice a qué estado apunta (runbook [interpretar un terraform plan](../runbooks/interpretar-terraform-plan.md)).
- **Las claves write-only se pueden desparejar.** Si un apply escribe solo la base o solo el secreto (un reemplazo, un apply cortado), quedan con claves distintas. Se arregla subiendo la versión de la clave (README de `infra/`).
- **El primer apply de un ambiente va en tres fases**, porque RDS crea solo la base `orders`. El CD las hace solo, como hizo con Test y Prod el 2026-11-30 (ADR 0007, "Primeras corridas"); a mano, están en el README de `infra/`.
- **Un apply cortado deja el lock tomado y el estado en `errored.tfstate`.** Con sesiones de 4 horas pasa. El arreglo está en el README de `infra/`.
- **El bucket del estado vive en el lab de una persona.** Si ese lab se resetea, el estado se pierde con los ambientes (ADR 0005).
