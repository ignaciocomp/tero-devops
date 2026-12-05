# ADR 0006: Lambda de alertas

- **Estado:** aceptada
- **Fecha:** 2026-11-28
- **Relacionada con:** el issue #29 ("Crear la Lambda de alertas"), las alarmas y el dashboard del PR #46, los logs JSON del #24, el [ADR 0003](0003-ci-y-quality-gates.md) (CI y excepciones de Semgrep) y el [ADR 0005](0005-learner-lab-e-infraestructura.md) (Learner Lab, `LabRole` y los tópicos sin KMS).
- **Actualización (2026-11-30, con las primeras corridas del CD):** el runtime de AWS traía un botocore que no conoce `startFromHead`, y el aviso salió sin los logs. La Lambda pasa a repetir la búsqueda sin ese parámetro, que antes era una alternativa descartada, y las alarmas, a esperar la suscripción de la Lambda (`depends_on`). Ver "En contra, o a tener en cuenta" y "Evidencia".

## Contexto

La letra pide un servicio serverless que "debe integrarse con el resto de la arquitectura y tener un propósito claramente definido", y valora "especialmente que el propósito esté relacionado con seguridad u observabilidad". Uno de sus ejemplos son las alertas automáticas. En la rúbrica vale 4 puntos: "Servicio serverless implementado con propósito claro y bien integrado".

Desde el #46, cada ambiente tiene dos alarmas, la de 5xx de la tienda y una de memoria por servicio, que avisan por mail a través del tópico de SNS `tero-<ambiente>-alarmas`. Ese mail lo arma CloudWatch, y ya trae bastante: la alarma, el cambio de estado, el motivo con los últimos datos, el umbral, la métrica con sus dimensiones (o sea, el servicio), la descripción con el link al runbook y un link a la alarma. Lo que no trae es lo que se busca en los primeros minutos de los dos runbooks:

- **¿Empezó con un despliegue?** Qué SHA corre cada servicio y desde cuándo.
- **¿Qué servicio falla?** Cómo está cada uno en ECS: tareas corriendo y deseadas, y si hay un despliegue en curso o fallido. En la de 5xx, cuál de los seis está caído.
- **¿ECS mató alguna tarea?** Por ejemplo, por falta de memoria.
- **¿Qué dicen los logs?** Los últimos errores del servicio, o de los seis en la de 5xx.

Además, la revisión del #46 encontró dos huecos de las alarmas:

- **Un ciclo de OOM.** Si la tarea llega al 100 % antes de pasar 3 minutos seguidos sobre el 85 %, la alarma de memoria no se dispara. Y cuando se dispara, vuelve a OK justo cuando ECS mata la tarea: sin tarea no hay dato, y sin dato la alarma está en OK (`notBreaching`).
- **Sin tráfico.** En Dev y Test, la alarma de 5xx no evalúa: necesita 20 requests por minuto.

## Decisión

**La Lambda `tero-<ambiente>-alertas` le suma a cada cambio de estado de una alarma lo que el mail de CloudWatch no trae: qué SHA corre y desde cuándo, cómo está cada servicio en ECS, qué tareas se detuvieron y los últimos errores de sus logs, con los links para seguir.** El propósito es de observabilidad: el aviso deja hechos los primeros pasos de los dos runbooks.

### El flujo

```text
alarmas de CloudWatch ──> SNS tero-<amb>-alarmas ──> Lambda tero-<amb>-alertas ──> SNS tero-<amb>-avisos ──> mails
                                   │                       │  lee ECS y los logs, sin que eso frene el aviso   ▲
                                   │                       └─ falla dos veces: on_failure (el evento crudo) ───┤
                                   └─ no le llega a la Lambda: alarma tero-<amb>-alarmas-sin-entregar ─────────┤
                      errores de la Lambda: alarma tero-<amb>-alertas-errores ─────────────────────────────────┘
```

1. Una alarma pasa a ALARM o vuelve a OK, y CloudWatch publica su mensaje JSON en `tero-<ambiente>-alarmas`, igual que antes: las alarmas no cambian.
2. Ese tópico tiene un solo suscriptor, la Lambda, con un permiso que solo deja invocarla desde ahí (`aws_lambda_permission` con `source_arn`).
3. La Lambda lee el mensaje y busca el contexto: el estado de ECS, las tareas detenidas y los últimos errores de los logs. Cada búsqueda puede fallar sin frenar el aviso.
4. Publica el aviso en `tero-<ambiente>-avisos`, donde están los mails, y deja en sus logs las líneas `alarma recibida` y `aviso enviado`.

**Dos tópicos, sin loop.** La Lambda escucha en uno y publica en otro, así que no puede recibir su propio aviso. Además, si un evento llega desde el tópico en el que publica (alguien la suscribió a avisos a mano), no publica y registra un error. Tampoco levanta una excepción: con `on_failure` apuntando a avisos, una excepción armaría el loop por el otro lado. `terraform test` comprueba que la Lambda escucha en alarmas y publica en avisos, y que los dos ARN son distintos.

**Un mail por cambio de estado.** Los mails pasan de alarmas a avisos (`aws_sns_topic_subscription.email`). Reciben el aviso con contexto o, si la Lambda falla, el crudo del respaldo, nunca los dos. Cambiar el tópico reemplaza cada suscripción, pero en AWS no llegó a pasar: en Dev, las alarmas se aplicaron por primera vez junto con la Lambda (46466863506), y Test y Prod se crean de cero. Cada mail confirma su suscripción a avisos: en Dev, cada vez que se crea de cero (como el 2026-12-02), y en Test y Prod, cada vez que el CD los crea.

### Qué trae el aviso, y de dónde sale

| Dato | De dónde sale |
|---|---|
| Alarma, estados y hora | `AlarmName`, `OldStateValue` → `NewStateValue` y `StateChangeTime` del mensaje, en UTC y en hora de Uruguay. Si la hora no se puede leer, la del evento de SNS |
| Ambiente | La variable `ENVIRONMENT`, que pone Terraform |
| Servicio | La dimensión `ServiceName` de la alarma. En la de 5xx no hay: "todos (ALB público: la tienda y admin)" |
| Métrica y valor | La métrica del `Trigger` (o el `Label` de la expresión, en la de 5xx) y el dato más nuevo del motivo. Con `set-alarm-state` no hay datos: "sin dato" |
| SHA y despliegue | `ecs:DescribeServices` del servicio (o de los seis, en una sola llamada) y `ecs:DescribeTaskDefinition` del despliegue PRIMARY: el tag de la imagen es el SHA del commit ([ADR 0003](0003-ci-y-quality-gates.md)). Si los servicios corren SHAs distintos (por ejemplo, después de que el circuit breaker volvió atrás uno solo), cada línea dice el suyo |
| Tareas detenidas | Solo en las de memoria: `ecs:ListTasks` y `ecs:DescribeTasks` de las tareas que ECS detuvo en la ventana, con el motivo (`OutOfMemoryError`, exit 137) |
| Últimos errores | `logs:FilterLogEvents` con `{ $.level = "error" }` y `startFromHead=false` (los más nuevos primero), de 15 minutos antes del cambio a 1 minuto después. Si el SDK no conoce `startFromHead`, repite la búsqueda sin él, de los más viejos a los más nuevos, y se queda con los últimos que lee, de como mucho 3 páginas de 100: si la búsqueda no termina ahí, pueden no ser los más nuevos, y el aviso lo dice en "Faltó contexto". Los 5 más nuevos del servicio, o de los seis en la de 5xx. De una traza de Python, como las que registra carts, va la excepción: en 200 caracteres, el principio de la traza no dice nada |
| Links | El runbook que ya trae la descripción de la alarma, el dashboard, Logs Insights con la consulta, los grupos y el rango cargados, y la alarma en la consola |

En ALARM va todo. Al volver a OK van el valor y los links, y en las de memoria, también ECS y las tareas detenidas: ese OK puede ser la tarea que ECS acaba de matar. Así se tapa parte del primer hueco de la revisión del #46 sin sumar EventBridge.

Ejemplo, recortado, con ECS y los logs simulados en las pruebas (el SHA y los errores son de ejemplo):

```text
Asunto: [ALARM] tero-dev catalog: memoria al 91,3 % (umbral 85 %)

La alarma tero-dev-catalog-memoria pasó de OK a ALARM el 28/11 a las 21:43 UTC (18:43 en Uruguay).

Ambiente: dev
Servicio: catalog
Métrica:  AWS/ECS MemoryUtilization (máximo, cada 60 s)
Valor:    91,3 %, con umbral de 85 %
Motivo:   Threshold Crossed: 3 datapoints [91.3 (28/11/26 21:42:00), 89.7 (28/11/26 21:41:00), ...

ECS
- SHA desplegado: 1a2b3c4 (tero-dev-catalog:7)
- catalog: 1 de 1 tareas corriendo. Último despliegue: 28/11 21:05 UTC (hace 38 min)
- Ninguna tarea detenida entre las 21:28 y las 21:44 UTC.

Últimos errores en los logs (de 21:28 a 21:44 UTC)
- 21:41:07 catalog GET /catalog/products -> 500: pq: sorry, too many clients already
- 21:39:55 catalog GET /catalog/size -> 500: context deadline exceeded

Runbook:       https://github.com/ignaciocomp/tero-devops/blob/main/docs/runbooks/alarma-memoria.md
Dashboard:     https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#dashboards/dashboard/tero-dev
Logs Insights: https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#logsV2:logs-insights$3FqueryDetail...
Alarma:        https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#alarmsV2:alarm/tero-dev-catalog-memoria

--
Aviso armado por la Lambda tero-dev-alertas. Sus logs: /aws/lambda/tero-dev-alertas
```

### El mail de CloudWatch y el aviso de la Lambda

La columna de CloudWatch sale del esquema documentado del mensaje. La plantilla exacta del mail se confirma con el primer mail real del lab (ver "Evidencia").

| | Mail de CloudWatch (antes) | Aviso de la Lambda |
|---|---|---|
| Alarma, cambio de estado y hora | Sí, en UTC | Sí, en UTC y en hora de Uruguay |
| Motivo, con los últimos datos | Sí, tal cual | Sí, y el dato más nuevo en el asunto, con coma decimal y los decimales que hagan falta para no verse igual al umbral |
| Umbral, métrica y servicio | Sí, como dimensiones | Sí, en una línea cada uno |
| Runbook | Sí, en la descripción | Sí, como link aparte |
| SHA que corre y último despliegue | No | Sí, por servicio |
| Tareas corriendo y deseadas, y el último evento de ECS si faltan | No | Sí |
| Tareas que ECS detuvo, con el motivo | No | Sí, en las de memoria |
| Últimos errores de los logs | No | Sí, los 5 más nuevos, sin ids de clientes |
| Dashboard y Logs Insights con la consulta y el rango | No | Sí |
| Qué no se pudo leer | — | Sí, en "Faltó contexto" |

### Si la Lambda falla, la alarma no se pierde

El aviso con contexto es lo que se suma. Que la alarma llegue no puede depender de la Lambda, así que hay cinco capas:

1. **El contexto no frena el aviso.** Cada búsqueda captura sus errores (`BotoCoreError` y `ClientError`), suma una línea en "Faltó contexto" y deja un `warn` en los logs. Si AWS no contesta, cada llamada corta a los 9 s como mucho, y una lectura de contexto arranca solo si quedan 19 s: lo que puede tardar ella, lo que puede tardar publicar y 1 s de margen. Si no, la saltea, así publicar tiene su tiempo. Una prueba lo comprueba con llamadas lentas, arranque la función con el tiempo que arranque. Si AWS contesta, pero muy lento, la función puede llegar a su timeout de 30 s, y ahí actúan el reintento y `on_failure` (la capa 2). Fuera de eso, la función falla solo si no puede publicar o por un bug.
2. **Reintento y `on_failure`.** Si la función falla, Lambda reintenta una vez, al minuto, y después manda el registro de la invocación, con la alarma original adentro (`requestPayload`), al tópico avisos. Un evento que espera más de 15 minutos también va ahí: un aviso con contexto que llega tan tarde ya no sirve.
3. **La alarma `tero-<ambiente>-alertas-errores`**, sobre `AWS/Lambda Errors` de la función, avisa directo a avisos. La publica CloudWatch con sus propios permisos, así que llega aunque a la función le falte `sns:Publish` (y con él, también `on_failure`, que usa el mismo rol).
4. **La alarma `tero-<ambiente>-alarmas-sin-entregar`**, sobre el tópico de las alarmas, avisa directo a avisos cuando un cambio de estado no le llegó a la Lambda. Cubre dos casos. Si SNS no la puede invocar (por ejemplo, porque se borró el permiso), es un error del cliente: SNS no reintenta, descarta el mensaje y sube `NumberOfNotificationsFailed`. Si el tópico se quedó sin la suscripción (alguien la dio de baja), no falla ninguna entrega, porque no hay a quién entregar. Por eso la alarma compara, en períodos de 5 minutos, lo publicado con lo entregado y lo fallido: `FILL(fallidas, 0) + IF(FILL(publicadas, 0) > FILL(entregadas, 0) + FILL(fallidas, 0), 1, 0)`.
5. **El interruptor.** Con `alertas_apagada = true`, la concurrencia reservada pasa a 0 y Lambda manda cada evento nuevo directo a `on_failure`, sin reintentos: los avisos llegan crudos. En una emergencia alcanza con `aws lambda put-function-concurrency`, pero el próximo `apply` la vuelve a prender si la variable sigue en `false`: el provider trata la concurrencia como un valor de la configuración (`-1` por defecto) y deshace el cambio. Por eso, para que quede apagada, va por PR.

### Dónde va cada cosa

- **El código:** un solo módulo, [`serverless/alertas/src/alertas.py`](../../serverless/alertas/src/alertas.py), con la biblioteca estándar y el boto3 que trae el runtime. Sin dependencias no hay paso de build ni vulnerabilidades que seguir en el zip.
- **Terraform, en la raíz:** [`infra/alertas.tf`](../../infra/alertas.tf), el rol en `iam.tf` y el tópico avisos en `observability.tf`. Los módulos del repo son piezas que se repiten (`ecs-service`, seis veces) o piezas grandes con una interfaz chica (`network`, `data`). La Lambda es una por ambiente y está pegada a la observabilidad: usa los dos tópicos, las alarmas, el dashboard y los grupos de logs de los seis servicios. Como módulo, habría que pasarle seis entradas y sacarle cuatro salidas para lo mismo.
- **El zip:** lo arma `data "archive_file"` en el plan, en `infra/.build/` (git lo ignora), con modo de archivo fijo (`0644`). `.gitattributes` deja el código en LF. Así el zip da el mismo hash en Windows y en Linux, y un `apply` desde otra máquina no redespliega la función si el código no cambió.
- **Los logs:** JSON, con los mismos campos que los servicios (`time`, `level`, `service` = `alertas`, `msg`) más `request_id` y `logger`, en `/aws/lambda/tero-<ambiente>-alertas`. Terraform crea el grupo, con la retención del ambiente: si lo creara Lambda, quedaría sin vencimiento y fuera del estado.

### El rol

Sigue el patrón de `create_roles` del [ADR 0005](0005-learner-lab-e-infraestructura.md):

- **En el Learner Lab**, la Lambda usa `LabRole`: no se pueden crear roles, y su confianza incluye `lambda.amazonaws.com`.
- **En cuenta propia**, Terraform crea `tero-<ambiente>-alertas`, con una política de ocho acciones: `logs:CreateLogStream` y `logs:PutLogEvents` en su grupo; `logs:FilterLogEvents` en los grupos de los seis servicios; `ecs:DescribeServices` en los seis servicios; `ecs:ListTasks` limitado al cluster con la condición `ecs:cluster`, porque no admite permisos por recurso; `ecs:DescribeTasks` en las tareas del cluster; `ecs:DescribeTaskDefinition` en `*`, que tampoco admite recurso; y `sns:Publish` en avisos, que cubre también `on_failure`. No lleva `logs:CreateLogGroup`: el grupo lo crea Terraform.

### Tamaño, red y concurrencia

- **Python 3.13, x86_64.** Tiene soporte hasta el 30/06/2029, igual que 3.14, y es la versión de la imagen de las pruebas.
- **Fuera de la VPC.** Solo llama a las APIs de AWS, y en Dev y Test no hay NAT: adentro de la VPC no llegaría.
- **30 s y 256 MB.** Lo normal es 1 o 2 s. Con 128 MB la CPU es la mínima, y el arranque en frío (importar boto3) tarda el doble. Con unos pocos avisos por día, el costo es despreciable.
- **Sin concurrencia reservada.** AWS exige dejar un mínimo sin reservar, y en el lab reservar puede hacer fallar el apply. El loop es imposible por construcción y el volumen es mínimo.
- **Timeouts cortos en cada llamada a AWS:** 1 s para conectar, 3 s para leer y dos intentos, con hasta 1 s de espera entre los dos. Si AWS no contesta, la llamada corta a los 9 s como mucho; lo común, contra un servidor que acepta la conexión y no contesta, son unos 7 s (3 s, la espera y 3 s). No es un tope duro: `read_timeout` vale por cada lectura y no por la respuesta entera, `connect_timeout` vale por cada IP que devuelve el DNS, y la resolución del DNS no tiene timeout. Si AWS contesta muy lento, la función puede llegar a sus 30 s, y ahí actúan el reintento y `on_failure`. El segundo intento sirve, por ejemplo, para un `ThrottlingException` cuando suenan varias alarmas juntas. Con los 30 s de la función, las lecturas de contexto pueden arrancar durante los primeros 11 s, y lo normal es que todas terminen en 1 o 2.

### Datos de los clientes

Los paths de carts y checkout llevan el id del cliente (`/carts/<id>/items`, y `/api/carts/<id>` en ui), y los logs los registran tal cual. El aviso va por mail, así que la Lambda los tapa: el segmento que sigue a `carts/` o a `checkout/` pasa a `:cliente`, los segmentos con forma de id (UUID, hexadecimal largo o un número de 6 dígitos o más) pasan a `:id`, y la query string se saca. Los ids de ui son como `user-k3j9x2ab` (`src/ui/public/index.html`), así que buscarlos solo por su forma no alcanzaba.

El aviso no lleva secretos, porque los logs no los llevan (la prueba de humo lo comprueba). La Lambda no registra el `UnsubscribeUrl` ni la firma del evento de SNS.

### Pruebas

- **El handler:** 44 pruebas de pytest con botocore Stubber, que valida cada parámetro y cada respuesta contra el modelo de la API. Corren en `python:3.13.18-slim-trixie` fijada por digest, con boto3 y botocore 1.43.127, las versiones de `public.ecr.aws/lambda/python:3.13`. Las dependencias van con versión y hash en `serverless/alertas/tests/requirements.txt`, que se llama así para que Trivy `fs` lo escanee. Desde el 2026-12-01, pytest-cov mide la cobertura de líneas y ramas, y la corrida falla si baja del 93 % (`.coveragerc`).
- **Terraform:** `infra/tests/alertas.tftest.hcl`, con providers simulados: los dos caminos de IAM, el cableado (los tópicos, la suscripción, el permiso, `on_failure` y las alarmas de respaldo), la función con su grupo de logs, el interruptor y el dashboard.
- **El CI:** un job nuevo, `Lambda de alertas (pytest)`, en paralelo con los demás. No lo esperan `imagenes` ni `publicar`, porque la Lambda no es una imagen.

### Fase 2: las tareas que ECS detiene (fuera de este PR)

Una regla de EventBridge sobre las tareas del cluster que se detienen solas (`ECS Task State Change`, `lastStatus` STOPPED, con `stopCode` `TaskFailedToStart` o `EssentialContainerExited`, o un health check fallido) invocaría la misma Lambda, que publicaría en avisos con el asunto `[ECS]`. Tapa los dos huecos de la revisión del #46: un ciclo de OOM avisa en cada tarea que ECS mata, y una tarea que no arranca avisa aunque no haya tráfico.

Queda afuera para no atrasar lo que pide el issue: la entrada por SNS y el "Hecho cuando". No entró antes de la entrega: queda como mejora (README de `infra/`, "Pendiente"), y los dos huecos están escritos en los runbooks de [memoria](../runbooks/alarma-memoria.md) y de [5xx](../runbooks/alarma-5xx.md).

### Lo que se simuló en el Learner Lab y lo que falta

El 28/11 se corrió el simulador de IAM sobre `voclabs` (el rol con el que aplica Terraform) y sobre `LabRole`:

| Qué | Resultado |
|---|---|
| `lambda:CreateFunction`, `GetFunction`, `UpdateFunctionCode`, `DeleteFunction`, `AddPermission`, `RemovePermission`, `TagResource` e `InvokeFunction` (con `voclabs`) | Permitidas |
| `iam:PassRole` de `LabRole` a `lambda.amazonaws.com` | Permitida |
| SNS (crear tópicos, suscripciones, atributos y tags), CloudWatch (alarmas y dashboard) y Logs (crear grupos, retención y tags) | Permitidas |
| La confianza de `LabRole` | Incluye `lambda.amazonaws.com` y `events.amazonaws.com` |
| `LabRole`: `logs:CreateLogStream`, `logs:PutLogEvents` y `sns:Publish` | Permitidas |

Faltaba esto, que se simulaba antes del primer apply (los comandos están en el README de [`serverless/alertas`](../../serverless/alertas/README.md#antes-del-primer-apply)):

- **Con `voclabs`, lo que el provider usa al leer y actualizar la función:** `ListVersionsByFunction` y `GetFunctionCodeSigningConfig` (en cada lectura), `GetPolicy`, `ListTags`, `UntagResource`, `UpdateFunctionConfiguration`, `Put`/`Get`/`Update`/`DeleteFunctionEventInvokeConfig` y `Put`/`DeleteFunctionConcurrency`. Si se niega `ListVersionsByFunction` o `GetFunctionCodeSigningConfig`, la función se crea pero no se puede leer, queda *tainted* y Terraform no la puede manejar: hay que frenar y replantear. Si se niega algo de la configuración asíncrona, va el plan B.
- **Con `LabRole`, lo que lee la función:** `logs:FilterLogEvents` en los seis grupos y `ecs:DescribeServices`, `ListTasks`, `DescribeTasks` y `DescribeTaskDefinition`. Si se niega `FilterLogEvents`, se pasa a Logs Insights (`StartQuery` y `GetQueryResults`), si están permitidas: sin logs, el aviso no cumple el "Qué" del issue.

El primer apply en Dev, el 2026-11-30 (46466863506), creó y leyó la función y su configuración asíncrona sin que el lab negara nada. No usó `Put`/`DeleteFunctionConcurrency`, que entran solo con el interruptor, ni lo que lee la función con `LabRole`. Las dos cosas se probaron en Dev el 2026-12-02 (ver "Evidencia"): el interruptor, por la CLI, con `voclabs`, y la lectura de logs, ECS y tareas detenidas, en los avisos de 5xx y de memoria, que salieron sin contexto faltante.

**Plan B**, que no hizo falta (el lab no negó la configuración asíncrona, y la Lambda anduvo en Dev el 2026-11-30): los mails quedan suscriptos a los dos tópicos. El mail de CloudWatch, en alarmas, es el respaldo que no depende de la Lambda, y avisos trae el contexto. Son dos mails por cambio de estado, pero desaparecen `on_failure`, la alarma sin-entregar, el interruptor y la mudanza de las suscripciones. La alarma de errores se queda.

Como dice el ADR 0005, el simulador evalúa las políticas, y una cuota o un límite del lab puede aparecer recién al crear el recurso. La prueba que vale es la demo en Dev.

## Alternativas consideradas

- **Un solo tópico, con filtros de suscripción** (los mails solo con un atributo `origen=lambda`, la Lambda solo sin él).
  - A favor: no hay que mudar las suscripciones.
  - En contra: un filtro mal escrito arma el loop, y `on_failure` no puede poner atributos, así que el respaldo no les llegaría a los mails.
- **Dejar los mails en alarmas y crear otro tópico para la entrada de la Lambda.**
  - A favor: no hay que reconfirmar los mails.
  - En contra: `tero-<ambiente>-alarmas` dejaría de ser el tópico al que avisan las alarmas, y los runbooks y el output `alarm_topic_arn` quedarían al revés.
- **Los mails en los dos tópicos** (el plan B).
  - A favor: el respaldo no depende de nada de la Lambda.
  - En contra: dos mails por cambio de estado, siempre.
- **Mandar el mail con SES.**
  - En contra: en el lab está en sandbox y pide identidades verificadas.
- **Que la alarma invoque la Lambda directo, o una regla de EventBridge sobre los cambios de estado.**
  - A favor: traen el motivo estructurado (`reasonData`).
  - En contra: el issue pide SNS, y con un tópico de entrada se puede sumar otro consumidor (por ejemplo, un chat) sin tocar las alarmas.
- **Logs Insights en lugar de `FilterLogEvents`.**
  - A favor: ordena y limita solo, y es la misma consulta del dashboard.
  - En contra: es asíncrono (hay que esperar de 1 a 5 s), `GetQueryResults` pide `Resource *` y comparte el cupo de consultas concurrentes. Queda como plan B si `LabRole` no tiene `FilterLogEvents`.
- **El SHA en una variable de entorno** (`var.image_tag`).
  - A favor: cero llamadas.
  - En contra: cambia la Lambda en cada despliegue y queda mal si el circuit breaker volvió atrás. `DescribeServices` dice lo que corre de verdad.
- **Un módulo `infra/modules/lambda-alertas`.**
  - En contra: ver "Dónde va cada cosa". Tendría sentido con varias funciones de la misma forma.
- **Empaquetar boto3 en el zip**, como recomienda AWS para fijar la versión.
  - A favor: la función correría con el botocore de las pruebas. El del runtime de AWS puede ser anterior: el 2026-11-30 no conocía `startFromHead` (ver "Evidencia").
  - En contra: unos 15 MB y un paso de build, y el caso que se vio en Dev ya lo cubre el reintento sin `startFromHead`.
- **Una DLQ de SQS** para la función o para la suscripción.
  - En contra: guarda el evento en una cola que nadie mira, y la cola necesita su propia alarma. `on_failure` a avisos lo manda por mail.
- **Reservar concurrencia** (de 2 a 5), como tope de costo ante un loop.
  - En contra: el loop ya es imposible, y en el lab reservar puede hacer fallar el apply.
- **No reintentar sin `startFromHead`**, y que el error quede como cualquier falla de contexto. Fue la decisión hasta el 2026-11-30.
  - En contra: el runtime de AWS puede traer un botocore anterior al de las pruebas, y entonces el aviso sale sin los logs. Pasó en Dev el 2026-11-30 (ver "Evidencia").

## Consecuencias

### A favor

- Cada cambio de estado llega con lo que piden los primeros pasos de los runbooks, y con los links para seguir.
- Una falla de la Lambda no se come una alarma: el aviso llega crudo, y las alarmas de respaldo avisan sin pasar por ella.
- La Lambda usa lo que ya existe: las alarmas y el tópico del #46, los logs JSON del #24, el SHA que publica el CI, los runbooks y el dashboard.
- Todo está en Terraform y en el CI: el zip, el rol, el cableado y las pruebas.

### En contra, o a tener en cuenta

- **Hay que confirmar los mails** en cada ambiente: en Dev, cada vez que se crea de cero (como el 2026-12-02), y en Test y Prod, cada vez que el CD los crea. Hasta que alguien confirma, no llega ningún aviso. La demo empieza por mirar eso.
- **En el lab, la función corre con `LabRole`**, que tiene permisos casi de consola. La entrada es solo el tópico de las alarmas (el permiso tiene `source_arn`), el código no ejecuta nada de lo que recibe y la salida es un solo tópico. En cuenta propia, el rol tiene solo las ocho acciones.
- **El SDK es el del runtime, y se actualiza solo.** La línea `arranque` registra las versiones de Python, boto3 y botocore en cada arranque en frío. Las pruebas fijan las de la imagen `public.ecr.aws/lambda/python:3.13` al 2026-11-28, y el runtime de AWS puede traer otras: en Dev traía un botocore anterior (ver "Evidencia").
- **El zip se arma en el plan.** Si el apply de un plan guardado corre en otra máquina, el archivo no está y el apply falla. Por eso el CD (#26) planea y aplica en el mismo job ([ADR 0007](0007-cd.md)).
- **Puede llegar dos veces el mismo aviso.** SNS y Lambda entregan al menos una vez. Deduplicar pide estado (por ejemplo, DynamoDB) para un caso raro. Publicar es lo último que hace la función, así que un reintento rara vez duplica.
- **El respaldo se lee peor que el mail de antes.** Lo que manda `on_failure` es un JSON: la alarma está en `requestPayload.Records[0].Sns.Message`. El runbook dice cómo leerlo. Ese JSON trae además el `UnsubscribeUrl` de la suscripción de la Lambda: si alguien lo abre, o lo abre un escáner de links del correo, la Lambda queda dada de baja. Lo detecta la alarma sin-entregar con el próximo cambio de estado, y `terraform apply` vuelve a crear la suscripción. El runbook pide no abrir los links del JSON crudo.
- **La alarma sin-entregar puede dar un falso positivo** si una publicación y su entrega caen en períodos de 5 minutos distintos, o si una métrica llega más tarde que la otra. En Dev, el 2026-12-02, al final de la prueba de memoria, el tópico de avisos publicó dos mensajes, con un minuto entre los dos, que no salieron de la Lambda, de `on_failure` ni de `alertas-errores`: serían el ALARM y el OK de esta alarma, por una métrica que llegó más tarde. No se confirmó con su historial. Si molesta, se vuelve a mirar solo `NumberOfNotificationsFailed`, y el caso de la suscripción borrada queda escrito como hueco.
- **El primer apply de las alarmas en un ambiente podía disparar la alarma sin-entregar.** Pasó en Dev el 2026-11-30, con la primera corrida del CD (46466863506): la alarma de 5xx se creó antes que la suscripción de la Lambda, y su primer cambio de estado se publicó sin nadie que lo recibiera. La alarma sin-entregar volvió sola a OK. Como Test y Prod se crean en cada corrida del CD, podía pasar en todas: en la primera completa (46469940431), la de 5xx de Test y la de Prod también se crearon antes que la suscripción. Después de esas corridas, las alarmas pasaron a esperar la suscripción (`depends_on`). En Dev se vio el 2026-12-02, al crearlo con `desplegar.sh`, el mismo script del CD: los siete primeros cambios de estado llegaron a la Lambda, y en el tópico de las alarmas publicados y entregados coincidieron ([informe de observabilidad](../informes/observabilidad.md)). Falta verlo en Test y Prod, con la próxima corrida del CD.
- **El tópico avisos es el único punto sin respaldo:** ahí van los avisos, `on_failure` y las dos alarmas de respaldo. Lo maneja Terraform, y cualquier cambio aparece en el plan. Las alarmas se siguen viendo en el dashboard.
- **Los fixtures de las pruebas** (`tests/eventos/`) salen del esquema documentado del mensaje de CloudWatch, porque cuando se escribieron el #46 todavía no se había aplicado en Dev. No se reemplazaron, y los mensajes reales de Dev se perdieron con el ambiente, el 2026-12-02. Queda pendiente reemplazarlos por los mensajes reales que registra `alarma recibida`, con la cuenta anonimizada, la próxima vez que exista un ambiente.
- **Los logs de la Lambda duran lo que la retención del ambiente** (7 días en Dev). La ejecución de la demo no llega a la defensa: la evidencia queda en capturas, y el runbook tiene un guion de dos minutos para repetirla.
- **Cuesta casi nada:** dos alarmas más por ambiente (la de sin-entregar mira tres métricas) y centavos de Lambda, SNS y Logs.

### Riesgo aceptado: el tópico avisos sin KMS

`trivy config` (que el CI no corre) marca los tópicos sin cifrado con KMS, como en el ADR 0005. En avisos pesa más que en alarmas, porque lleva extractos de los logs.

| Qué | Por qué se acepta | Mejora prevista | Revisión |
|---|---|---|---|
| `tero-<ambiente>-avisos` sin KMS | CloudWatch publica ahí las dos alarmas de respaldo, y no puede publicar en un tópico cifrado con la clave que maneja AWS (`aws/sns`). Los avisos llevan extractos de log sin ids de clientes ni secretos, y van solo a los mails del equipo | Una CMK propia, con una política de clave que deje publicar a CloudWatch | 2026-12-31 |

`aws-lambda-environment-unencrypted` de Semgrep, en cambio, es un falso positivo: Lambda cifra las variables de entorno en reposo con su clave de AWS (`aws/lambda`), la regla pide una CMK, y las variables no llevan secretos (son ARN, nombres y URLs). Va con `nosemgrep`, según el ADR 0003.

## Evidencia

Medido el 2026-11-28, sin AWS:

| Qué | Resultado |
|---|---|
| pytest en `python:3.13.18-slim-trixie` (el comando del job del CI, con `--user` y el código de solo lectura) | 41 de 41 |
| pytest en `public.ecr.aws/lambda/python:3.13` (digest `5e8b82c6`), con el boto3 de la imagen | 41 de 41. La imagen trae Python 3.13.18 y boto3 y botocore 1.43.127, con `startFromHead` en `FilterLogEvents` y la zona `America/Montevideo` |
| pytest contra diez cambios a propósito en el handler: la reserva de tiempo (la vieja de 15 s, y sin mirar el tiempo antes de `DescribeTasks`), los decimales del valor, el redondeo al par, los caracteres de control del asunto, el link sin jsurl, los logs sin el salto de línea, con `tenant_id` o con las líneas de botocore, y la traza entera de carts | Los diez fallan, cada uno en su prueba |
| El handler en el emulador del runtime (RIE, de la misma imagen), con un AWS falso en una red de Docker sin salida a internet | Publica el aviso en avisos, con los logs denegados también. Un `Publish` denegado termina en error, y un evento de avisos no publica. Cada línea de log es un JSON aparte, sin `tenant_id` ni las líneas de botocore |
| `terraform fmt -check -recursive` y `validate` | Sin cambios y válida |
| `terraform test` con `envs/dev.tfvars`, `test.tfvars` y `prod.tfvars` | 20 de 20 en cada uno: 13 de antes y 7 nuevas |
| Las pruebas de Terraform contra cambios a propósito: los mails en alarmas, el permiso desde avisos, la alarma sin-entregar sobre avisos y `on_failure` a alarmas | Las cuatro fallan |
| Hash del zip en Windows y en `hashicorp/terraform:1.16.6` | El mismo |
| actionlint 1.7.12 sobre el workflow | Sin errores |

Gitleaks, Semgrep y Trivy, con las mismas imágenes del CI, están en el [informe de análisis estático](../informes/analisis-estatico.md) y en el [informe de seguridad](../informes/seguridad.md#lambda-de-alertas-29).

**Hecho:** el primer apply, con las primeras corridas del CD (2026-11-30, ADR 0007): en Dev, con la primera, y en Test y Prod, con la primera completa, que los creó y los destruyó. El lab no negó nada.

**Lo que se encontró:** en Dev se forzó la alarma de 5xx con `set-alarm-state`, y la Lambda mandó su aviso a los 2 segundos, pero sin los extractos de los logs: el runtime de Lambda traía un botocore anterior al de las pruebas, y `FilterLogEvents` rechazó `startFromHead`. Desde entonces, si el SDK no conoce ese parámetro, la función repite la búsqueda sin él y se queda con los últimos errores que lee, de como mucho 3 páginas de 100. Se vio en Dev el 2026-12-02: el aviso de 5xx dejó en el log "el SDK no conoce startFromHead: los logs se leen de los más viejos a los más nuevos", y salió con `contexto_faltante` vacío.

**Probado en Dev el 2026-12-02**, con Dev recién creado con `40be34c` (el detalle, con los gráficos, está en el [informe de observabilidad](../informes/observabilidad.md)):

| Qué | Resultado |
|---|---|
| La alarma de 5xx de punta a punta, con orders en 0 | ALARM a los 6 minutos y OK 5 minutos después de volver orders. Los dos avisos salieron con el valor real, 100 % y 0 %, y sin contexto faltante: el de ALARM, en 3 segundos, y el de OK, en menos de uno |
| Las seis de memoria, con el umbral en 1 % | ALARM y OK en menos de dos minutos, y doce avisos con el valor de cada servicio |
| El respaldo: un `invoke` con un evento vacío | Dos intentos, con un minuto entre los dos, el registro crudo de `on_failure` en avisos y `alertas-errores` en ALARM, que volvió a OK 11 minutos después |
| El interruptor, por la CLI | Con la concurrencia en 0, Lambda descartó los eventos sin invocar la función y los mandó a `on_failure`. El plan mostró `reserved_concurrent_executions = 0 -> -1` |
| `alarmas-sin-entregar`, con la suscripción borrada | ALARM a los 2 minutos. El apply creó solo la suscripción, y la alarma volvió a OK 5 minutos después |
| Al crear el ambiente | Siete avisos de OK, uno por alarma del tópico, cuando salen de `INSUFFICIENT_DATA` |

**Pendiente:** los mails confirmados, que en Dev quedaron sin confirmar (los avisos se vieron en los logs de la función y en las métricas de los tópicos, no en un buzón), las capturas de un aviso y el interruptor por PR, con `alertas_apagada = true`, y los fixtures de `tests/eventos/` con mensajes reales. Dev se destruyó el 2026-12-02, así que los mails y la captura de un aviso se hacen después de la entrega y antes de la defensa, con Dev creado de nuevo en una sesión del lab. Los pasos están en el runbook de las [alarmas de respaldo](../runbooks/alarma-lambda-alertas.md) y en el README de [`serverless/alertas`](../../serverless/alertas/README.md).
