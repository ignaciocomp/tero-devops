# ADR 0005: AWS Academy Learner Lab y la infraestructura en Terraform

- **Estado:** aceptada
- **Fecha:** 2026-11-28
- **Relacionada con:** el issue #15 (decidir la nube), el #17 (base de Terraform, PR #44), el [ADR 0003](0003-ci-y-quality-gates.md) (excepciones de Semgrep) y el [ADR 0004](0004-tls-y-credenciales-hacia-los-datos.md) (TLS y credenciales hacia los datos).
- **Actualización (2026-11-28, con el #29):** la fila de Lambda decía "Permitidas" con solo 8 acciones simuladas, y el provider usa más. Ahora dice cuáles se simularon, y lo que falta está en el [ADR 0006](0006-lambda-de-alertas.md#lo-que-se-simuló-en-el-learner-lab-y-lo-que-falta). Además, los avisos ya no dicen solo qué alarma cambió de estado: el tópico de avisos lleva extractos de los logs (ver "Riesgos aceptados").
- **Actualización (2026-11-29):** el crédito total es de USD 40, y con él ni Dev solo llega prendido a la defensa. Dev pasa a pausarse (los seis servicios en 0 y la base parada, unos USD 2 por día) y se prende para las sesiones de trabajo. Test y Prod se crean y se destruyen en cada corrida del CD ([ADR 0007](0007-cd.md)). Cambian la fila del crédito, "Costo" y "Consecuencias".
- **Actualización (2026-12-02):** el ALB interno acepta solo a ui y checkout, los que llaman a otros servicios (#49). El snapshot final de Prod no lleva un nombre único por base, como decía: el sufijo cambia cada vez que se crea el ambiente, no cuando se reemplaza solo la base. En ese caso, antes del destroy hay que borrar el snapshot de la base vieja (#50, README de `infra/`, "Si el snapshot final ya existe"). Cambian dos filas de "Qué cambia en el Terraform" y el riesgo aceptado de los listeners del ALB interno.
- **Actualización (2026-12-02, con el #48):** el ALB interno sí pidió un cambio en la aplicación. carts y checkout cerraban las conexiones inactivas a los 5 s, y el ALB las mantiene 60 s: si reusaba una que el servicio estaba cerrando, respondía 502. Ahora las mantienen 65 s, como ui y admin detrás del ALB público. Cambia la fila del ALB interno.
- **Actualización (2026-12-04):** Dev se destruyó el 2026-12-02, al terminar las pruebas del [informe de observabilidad](../informes/observabilidad.md), como plantea "Costo". Hoy no queda ningún ambiente: para los ensayos y la defensa, Dev se vuelve a crear con el CD o con `scripts/cd/desplegar.sh` (README, "Desplegar Dev desde cero"), con una sesión del lab. Cambian la fila del crédito, "Costo" y "Rotación de las claves".

## Contexto

Tero tiene que correr en AWS, en tres ambientes (Dev, Test y Prod), con ECS Fargate, una base PostgreSQL, Redis, un ALB, logs en CloudWatch y un componente serverless. Había dos opciones de cuenta:

- **AWS Academy Learner Lab:** sin costo para nosotros, con un crédito limitado, sesiones de 4 horas con credenciales temporales y un rol (`voclabs`) con permisos recortados.
- **Una cuenta propia:** todos los permisos, pero con costo real y una tarjeta asociada.

El 27/11 se probó en el lab lo que necesita el proyecto. Se usó `aws iam simulate-principal-policy` sobre `voclabs`, que lee las políticas y no crea nada, y además un `terraform plan` de Dev contra el lab. El 28/11 se repitió el simulador con todo lo que usa el código del PR #44 y del #46, con el contexto de Dev (detalle en el PR #44):

| Acción | Resultado en el lab |
|---|---|
| ECS (cluster, servicios, `ListServiceDeployments`), ALB, NAT, EIP, CloudWatch Logs, Secrets Manager, S3 | Permitidas |
| `rds:CreateDBInstance` con postgres `db.t3` y `db.t4g`, de micro a medium, con o sin Multi-AZ | Permitida. `db.m5.large`, denegada |
| `elasticache:CreateCacheCluster` con `cache.t4g.micro` | Permitida |
| `elasticache:CreateReplicationGroup` con `cache.t4g.micro`, Redis 7.1, TLS, AUTH y cifrado en reposo, y `ModifyReplicationGroup` para rotar la clave | Permitidas |
| Lo que el provider lee o agrega: tags al crear, `DescribeListenerAttributes`, `ListSecretVersionIds` y `DescribeServiceDeployments` | Permitidas |
| `iam:CreateServiceLinkedRole` para ECS, ELB, RDS y ElastiCache | Permitida. El de ECS no existía y se crea en el primer apply |
| CloudWatch (alarmas y dashboard) y SNS | Permitidas |
| Lambda: `CreateFunction`, `GetFunction`, `UpdateFunctionCode`, `DeleteFunction`, `AddPermission`, `RemovePermission`, `TagResource` e `InvokeFunction`. EventBridge: reglas y targets | Permitidas. Lo demás que usa el provider con la Lambda de alertas (versiones, firma de código, configuración asíncrona y concurrencia) se simulaba antes de su primer apply. Ese apply, el 2026-11-30, anduvo sin que el lab negara nada; la concurrencia, que usa solo el interruptor, no entró ([ADR 0006](0006-lambda-de-alertas.md)) |
| `iam:CreateRole` | **Denegada** |
| `iam:PassRole` sobre `LabRole` | Permitida |
| `servicediscovery:CreateHttpNamespace` (Cloud Map, que usa Service Connect) | **Denegada** |
| `servicequotas:GetServiceQuota` | **Denegada**: la cuota de Fargate no se puede leer |

El simulador evalúa las políticas de IAM. Una cuota o un límite del lab puede aparecer recién al crear el recurso. El 28/11 se hizo el primer apply de Dev, y anduvo (ver "Consecuencias").

## Decisión

**Usamos el Learner Lab, en `us-east-1`.** Todo lo que pide la letra entra en lo permitido, y el costo no sale de nuestro bolsillo. Las dos restricciones que pesan (no crear roles y no usar Cloud Map) tienen alternativas que funcionan, y el Terraform queda listo para una cuenta propia con dos variables.

### Qué cambia en el Terraform

| Restricción o riesgo del lab | Cómo se resuelve | Variable |
|---|---|---|
| No se pueden crear roles | `LabRole` es el rol de **ejecución**: con él ECS baja las imágenes, escribe los logs y lee los secretos. Esas credenciales no llegan a los contenedores | `lab_role_name = "LabRole"` |
| `LabRole` tiene permisos casi de consola | Las tareas van **sin rol de tarea**. Ningún servicio llama a las APIs de AWS, y un RCE en ui o en admin no hereda nada | (automático con `lab_role_name`) |
| Cloud Map está denegado, así que Service Connect no se puede usar | Los servicios se llaman a través de un **ALB interno**, con un listener por cada servicio que llama otro. Las URL van en las mismas variables de entorno, así que la aplicación no cambia, salvo el keep-alive de carts y checkout (#48). El ALB interno acepta solo a ui y checkout, los que llaman a otros servicios (#49) | `service_connect = false` |
| El crédito es limitado (USD 40) | Dev se pausa y se prende para las sesiones. Desde el 2026-12-02 está destruido, y se vuelve a crear para la defensa. Test y Prod se crean para las corridas del CD y la defensa, y se destruyen después. Container Insights queda apagado | `container_insights = "disabled"` |
| Prod se destruye y se vuelve a crear | La protección contra borrado de la base y del ALB sale de una sola variable, el snapshot final lleva un sufijo nuevo cada vez que se crea el ambiente y los secretos se borran en el momento. Si se reemplaza solo la base, el sufijo no cambia: antes del destroy hay que borrar el snapshot de la base vieja ("Si el snapshot final ya existe", en el README de `infra/`) | `deletion_protection`, `secret_recovery_window_days = 0` |

En una cuenta propia alcanza con `lab_role_name = null` (Terraform crea roles con permisos mínimos) y `service_connect = true`.

### Costo

La estimación usa precios de lista de `us-east-1`:

| Ambiente | Por día, prendido |
|---|---|
| Dev | unos USD 4,8 |
| Test | unos USD 4,8 |
| Prod (NAT, Multi-AZ, dos tareas por servicio) | unos USD 8,1 |

Incluye los dos ALB y deja afuera Container Insights, que queda apagado. Con los tres prendidos todo el día son unos USD 17,7 por día. Con un crédito de USD 40, ni Dev solo llega a la defensa: por eso Dev se pausa (unos USD 2 por día, porque los ALB y Redis no se pueden parar), y Test y Prod existen solo durante una corrida del CD (ADR 0007), salvo que se marque `mantener_test` o `mantener_prod` (Prod, para la defensa). Aun pausado, Dev gasta unos USD 38 del 29/11 al 18/12, el último día de defensas, y eso si se vuelve a parar la base cada vez que AWS la arranca sola, a los 7 días (ADR 0007). A eso se suma lo gastado desde el 28/11, las sesiones y las corridas del CD: con USD 40, no alcanza. Por eso, después de la primera corrida completa y de juntar la evidencia, Dev se destruyó, el 2026-12-02 ("Apagar un ambiente", en el README de `infra/`). Para la defensa se vuelve a crear con el CD o con `scripts/cd/desplegar.sh`, en dos despliegues para tener un SHA anterior. Al empezar cada sesión se mira el saldo del lab.

Además, la cuota de Fargate por defecto es de 6 vCPU por cuenta:

- Dev y Test usan 1,5 vCPU cada uno.
- Prod usa 2,75, y un despliegue de Prod llega por un rato al doble (`deployment_maximum_percent = 200`).

Con los tres prendidos, un despliegue de Prod puede no entrar en la cuota.

### En qué cuenta

Los tres ambientes y el bucket del estado van en el lab de Nacho (`ignaciocomp`). Un solo lab evita dos estados y dos juegos de credenciales en el CD.

### Rotación de las claves

Ninguna clave rota sola (ver "Alternativas"). Con la rotación de RDS se pierde también lo que limitaba la vida de una clave robada por el riesgo de `require` del [ADR 0004](0004-tls-y-credenciales-hacia-los-datos.md). Por eso se rotan a mano, con el procedimiento del README de `infra/` ("Rotar una clave"):

- **Las tres claves de Dev** (`db_password_version`, `admin_secret_version` y `redis_password_version`) se rotan a más tardar el 2026-12-31. Estaban atadas a la revisión del riesgo de `require`, que se hizo el 2026-11-29 ([ADR 0004](0004-tls-y-credenciales-hacia-los-datos.md)). Para los dos principales que conocemos (la sesión del lab y `LabRole`), ese riesgo no expone la clave de la base más de lo que ya la exponen sus permisos, aunque no se comprobó que nadie más pueda redirigir el DNS. Además, de las tres, es la única que viaja con `require`: la de admin no va a la base, y la de Redis va por `rediss://`, que verifica el certificado. Si antes Dev se destruye y se vuelve a crear, estrena claves. La de Redis ya rotó el 2026-11-30 (de 1 a 2), con la primera corrida del CD (46466863506). Con `ROTATE`, la 1 sigue entrando hasta la rotación siguiente (README de `infra/`, "Rotar una clave"): para que deje de servir antes del 2026-12-31, hace falta subirla a 3. La de la base rotó de 1 a 2 el 2026-12-02, en la prueba del runbook. Dev se destruyó ese mismo día (ver "Costo"): sus tres claves se fueron con él, la 1 de Redis incluida, y el Dev que se cree para la defensa estrena las tres, con las versiones que ya tiene `envs/dev.tfvars`.
- **Test y Prod** estrenan claves cada vez que se vuelven a crear, así que solo se rotan si un ambiente queda prendido más de un mes.
- **Cualquier ambiente**, en el momento, si una clave pudo quedar expuesta: en un log, en un issue, en el chat o en una captura.

### Riesgos aceptados

Son hallazgos reales de Semgrep que quedan con `nosemgrep`, según el caso "riesgo aceptado" del [ADR 0003](0003-ci-y-quality-gates.md#cómo-se-maneja-una-excepción). Se revisan en la fecha indicada:

| Hallazgo | Dónde | Por qué se acepta | Mejora prevista | Revisión |
|---|---|---|---|---|
| `insecure-load-balancer-tls-version` (listeners HTTP) | `infra/alb.tf`: el 80 y el 8081 del ALB público | No hay dominio propio para emitir un certificado en ACM. admin queda cerrado salvo para `admin_allowed_cidrs` | Dominio y certificado de ACM, con un redirect de 80 a 443 | 2026-12-31 |
| `insecure-load-balancer-tls-version` (listeners HTTP) | `infra/alb.tf`: los cuatro del ALB interno | El tráfico no sale de la VPC, y el ALB interno solo acepta conexiones de ui y checkout, los servicios que llaman a otros | TLS también adentro, con una CA privada, si se usa una cuenta propia | 2026-12-31 |
| `aws-elb-access-logs-not-enabled` | `infra/alb.tf`: los dos ALB | Los access logs piden un bucket S3 con su política. Mientras, cada request queda en los logs JSON de los servicios y el ALB publica sus métricas en CloudWatch | Bucket S3 de access logs con vencimiento | 2026-12-31 |

Los `nosemgrep` de `aws-cloudwatch-log-group-unencrypted` y `aws-secretsmanager-secret-unencrypted` no son riesgos aceptados, son **falsos positivos**: CloudWatch Logs y Secrets Manager ya cifran con claves de AWS, y la regla solo pide una clave propia de KMS.

`trivy config` (que el CI no corre) marca además cuatro cosas:

- La salida abierta de los servicios, que la necesitan para bajar imágenes de GHCR y llamar a las APIs de AWS. Achicarla pide endpoints de VPC y un registry dentro de AWS.
- La base sin autenticación IAM: los servicios usan usuario y contraseña, con TLS ([ADR 0004](0004-tls-y-credenciales-hacia-los-datos.md)).
- Los tópicos de SNS sin KMS: el de las alarmas y, desde el #29, el de avisos. CloudWatch no puede publicar en un tópico cifrado con la clave que maneja AWS (`aws/sns`), así que haría falta una CMK propia, con su costo y una política de clave. El de las alarmas lleva solo los mensajes de CloudWatch, que dicen qué alarma cambió de estado. El de avisos lleva además extractos de los logs, sin ids de clientes ni secretos: es un riesgo aceptado, con fecha de revisión, en el [ADR 0006](0006-lambda-de-alertas.md#riesgo-aceptado-el-tópico-avisos-sin-kms).
- La VPC sin Flow Logs. Queda pendiente. En el lab tienen que ir a un bucket S3: mandarlos a CloudWatch Logs pide un rol que confíe en el servicio de Flow Logs, y la confianza de `LabRole` no lo incluye.

## Alternativas

- **Cuenta propia.** Tiene IAM completo y Service Connect, y no corta las sesiones. La descartamos por el costo, y por depender de una tarjeta personal en una cuenta compartida entre dos personas. El Terraform la soporta igual, por si el lab no alcanza.
- **Service Connect o Cloud Map DNS.** Los dos usan Cloud Map, que el lab deniega.
- **Llamar a los servicios por la IP de cada tarea.** Cambia en cada despliegue, así que haría falta un mecanismo de descubrimiento propio.
- **Un ALB interno con reglas por path en un solo listener.** Depende de que todas las rutas de cada servicio tengan su prefijo (`/catalog`, `/orders`...). Un listener por servicio, cada uno en su puerto, no depende de cómo están armadas las rutas.
- **Dejar que RDS maneje la contraseña de la base** (`manage_master_user_password`). RDS la rota cada 7 días, y ECS inyecta los secretos solo al arrancar la tarea, así que un ambiente que dure más de una semana se rompe solo. En su lugar, la clave la genera Terraform, sin rotación automática. Se rota a mano subiendo `db_password_version`, y eso redespliega los servicios que la usan.

## Consecuencias

- Las credenciales del lab duran lo que la sesión (4 horas). Cada `plan` o `apply` necesita las credenciales de una sesión activa, y el CD (#26) también.
- El CD usa las credenciales de una sesión del lab, como secrets de los environments `dev`, `test` y `prod`, que se cargan al empezar cada sesión. No usa OIDC, porque el lab no deja crear el proveedor de identidad ni el rol ([ADR 0007](0007-cd.md#secrets)).
- Todo vive en el lab de Nacho. Franco no puede hacer `plan` ni `apply` sin las credenciales de una sesión de ese lab.
- Las claves se generan en cada corrida y solo se escriben al crear el recurso o al subir su versión. Si una corrida escribe solo un lado (la base o Redis se reemplazan, o un `apply` falla en el medio), el recurso y su secreto quedan con claves distintas. Se arregla subiendo la versión de esa clave (README de `infra/`, "Rotar una clave").
- Si se hace un Reset del lab o se termina el crédito, se pierde todo lo de la cuenta: los ambientes, los snapshots de Prod y el bucket del estado. El Terraform permite volver a crearlos desde cero, con claves nuevas, pero los datos de la base se pierden.
- El primer apply de un ambiente nuevo va en tres pasos, porque RDS crea solo la base `orders` (README de `infra/`, "Primer apply de un ambiente"). Así se levantó Dev el 28/11, y contra `ui_url` pasaron los 12 requests del flujo de compra (catálogo, carrito, checkout y orden), con TLS hacia la base y hacia Redis. El CD lo hace solo cuando el ambiente no existe (ADR 0007): así creó Test y Prod el 2026-11-30, en la corrida 46469940431.
- El crédito que quede no alcanza para tener Test y Prod prendidos de forma permanente.
