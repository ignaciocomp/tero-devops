# Lambda de alertas

`tero-<ambiente>-alertas` le suma a cada cambio de estado de una alarma lo que el mail de CloudWatch no trae: qué SHA corre y desde cuándo, cómo está cada servicio en ECS, qué tareas se detuvieron y los últimos errores de sus logs, con los links para seguir. Es el componente serverless de Tero, y su propósito es de observabilidad: el aviso deja hechos los primeros pasos de los runbooks de [5xx](../../docs/runbooks/alarma-5xx.md) y de [memoria](../../docs/runbooks/alarma-memoria.md).

Las decisiones, las alternativas, lo que se probó en Dev el 2026-12-02 y lo que queda pendiente están en el [ADR 0006](../../docs/adr/0006-lambda-de-alertas.md#evidencia). El Terraform está en [`infra/alertas.tf`](../../infra/alertas.tf).

## Cómo funciona

```text
alarmas de CloudWatch ──> SNS tero-<amb>-alarmas ──> Lambda tero-<amb>-alertas ──> SNS tero-<amb>-avisos ──> mails
                                                           │
                                                           ├─ ECS: servicios, SHA, tareas detenidas
                                                           └─ CloudWatch Logs: /tero/<amb>/<servicio>
```

1. Una alarma pasa a ALARM o vuelve a OK, y CloudWatch publica su mensaje JSON en el tópico `tero-<ambiente>-alarmas`. La Lambda es su único suscriptor.
2. La función lee el mensaje: qué alarma, qué estado, el motivo con los datos y la dimensión `ServiceName` (la de 5xx no la tiene: mira los seis servicios).
3. En ALARM busca el contexto:
   - `ecs:DescribeServices` y `ecs:DescribeTaskDefinition`: tareas corriendo y deseadas, el último despliegue y el SHA, que es el tag de la imagen;
   - en las de memoria, `ecs:ListTasks` y `ecs:DescribeTasks`: las tareas que ECS detuvo en la ventana, con el motivo;
   - `logs:FilterLogEvents`: los 5 errores más nuevos, de 15 minutos antes del cambio a 1 minuto después.

   Al volver a OK no busca nada, salvo en las de memoria, que traen ECS y las tareas detenidas: un OK sin valor puede ser la tarea que ECS acaba de matar.
4. Publica el aviso en `tero-<ambiente>-avisos`, donde están los mails, y deja en sus logs las líneas `alarma recibida` y `aviso enviado`.

Un mensaje que no es de una alarma se reenvía tal cual, con el asunto "[?] tero-<ambiente>: aviso sin formato conocido". Si un evento llega desde el tópico de avisos (alguien suscribió la función ahí), no se publica, para no armar un loop.

## Qué trae el aviso

Salida del handler, recortada, con ECS y los logs simulados en las pruebas (el SHA y los errores son de ejemplo):

```text
Asunto: [ALARM] tero-dev tienda: 100 % de requests con 5xx (umbral 5 %)

La alarma tero-dev-alb-5xx pasó de OK a ALARM el 28/11 a las 21:43 UTC (18:43 en Uruguay).

Ambiente: dev
Servicio: todos (ALB público: la tienda y admin)
Métrica:  Requests con 5xx (%)
Valor:    100 %, con umbral de 5 %
Motivo:   Threshold Crossed: 3 out of the last 5 datapoints [100.0 (28/11/26 21:42:00), 100.0 (28/11/26 ...

ECS
- SHA desplegado: 1a2b3c4, el mismo en los 6 servicios
- admin: 1 de 1 tareas corriendo. Último despliegue: 28/11 21:05 UTC (hace 38 min)
- carts: 1 de 1 tareas corriendo. Último despliegue: 28/11 21:05 UTC (hace 38 min)
- catalog: 1 de 1 tareas corriendo. Último despliegue: 28/11 21:05 UTC (hace 38 min)
- checkout: 1 de 1 tareas corriendo. Último despliegue: 28/11 21:05 UTC (hace 38 min)
- orders: 0 de 1 tareas corriendo. Último despliegue: 28/11 21:05 UTC (hace 38 min). Último evento: (service orders) ...
- ui: 1 de 1 tareas corriendo. Último despliegue: 28/11 21:05 UTC (hace 38 min)

Últimos errores en los logs (de 21:28 a 21:44 UTC)
- 21:42:58 ui GET /api/orders -> 503
- 21:42:31 ui POST /api/checkout/:cliente/submit -> 503

Runbook:       https://github.com/ignaciocomp/tero-devops/blob/main/docs/runbooks/alarma-5xx.md
Dashboard:     https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#dashboards/dashboard/tero-dev
Logs Insights: https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#logsV2:logs-insights$3FqueryDetail...
Alarma:        https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#alarmsV2:alarm/tero-dev-alb-5xx

--
Aviso armado por la Lambda tero-dev-alertas. Sus logs: /aws/lambda/tero-dev-alertas
```

Los otros casos:

- **Memoria:** "[ALARM] tero-dev catalog: memoria al 91,3 % (umbral 85 %)". La sección ECS trae el SHA con la revisión de la task definition (`1a2b3c4 (tero-dev-catalog:7)`) y las tareas detenidas, por ejemplo "Tarea detenida a las 21:42:05: OutOfMemoryError: Container killed due to memory usage (exit 137)".
- **Forzada con `set-alarm-state`:** "[ALARM] tero-dev catalog: memoria (sin valor, ver el motivo)". El valor dice "sin dato" y el motivo es el texto del `--state-reason`.
- **OK:** "[OK] tero-dev catalog: memoria al 42 % (umbral 85 %)".
- **Justo sobre el umbral:** "[ALARM] tero-dev catalog: memoria al 85,04 % (umbral 85 %)". El valor va con un decimal, o con los que hagan falta para que no se vea igual al umbral.
- **Con algo que no se pudo leer:** al final, "Faltó contexto:" y una línea por falla, por ejemplo "- no pude leer /tero/dev/catalog: AccessDeniedException". Si el SDK no conoce `startFromHead` y la búsqueda se corta, la línea agrega que los errores que trae pueden no ser los últimos: "- la búsqueda en /tero/dev/catalog se cortó a las 3 páginas: los errores pueden no ser los últimos". Si los errores no se pudieron leer, dice "Ninguna línea con level error en lo que se pudo leer", y no "Ninguna línea con level error en esa ventana".
- **Si los servicios corren SHAs distintos:** la primera línea lo dice, y cada servicio trae el suyo.

**Sin ids de clientes.** Los paths de carts y checkout llevan el id del cliente. En el aviso, el segmento que sigue a `carts/` o a `checkout/` pasa a `:cliente`, los segmentos con forma de id (UUID, hexadecimal largo o un número de 6 dígitos o más) pasan a `:id`, y se saca la query string.

## Si la función falla

La alarma no se pierde:

- Si una búsqueda de contexto falla, el aviso sale igual y lo dice en "Faltó contexto".
- Si la función falla (no pudo publicar, un bug o un timeout), Lambda reintenta una vez, al minuto, y después manda el evento crudo a avisos (`on_failure`): llega un mail "AWS Notification Message" con la alarma adentro.
- Dos alarmas avisan directo a avisos, sin pasar por la función: `tero-<ambiente>-alertas-errores` (errores de la función) y `tero-<ambiente>-alarmas-sin-entregar` (cambios de estado que no le llegaron).

Qué hacer con cada una, cómo leer el mail crudo y cómo apagar la función en una emergencia está en el [runbook de las alarmas de respaldo](../../docs/runbooks/alarma-lambda-alertas.md).

## Las pruebas

44 pruebas de pytest con botocore Stubber: cada llamada a AWS tiene su respuesta encolada, y Stubber valida los parámetros y las respuestas contra el modelo de cada API. Una de ellas cambia los clientes por unos lentos, que le descuentan al reloj lo que tarda cada llamada, para probar que publicar siempre tiene su tiempo. No hacen falta credenciales ni red, salvo para instalar las dependencias.

pytest-cov mide la cobertura de líneas y ramas de `src/`, y la corrida falla si baja del mínimo de `.coveragerc`: 93 %, lo medido el 2026-12-01. El mínimo es un trinquete: si una corrida mide más, se puede subir con un PR, y no se baja. El reporte, con las líneas que no cubre ninguna prueba, sale al final de la corrida.

En Windows no hay Python, así que corren en un contenedor, con la misma imagen que el CI. Desde `serverless/alertas`, en Git Bash:

```bash
MSYS_NO_PATHCONV=1 docker run --rm -e PYTHONDONTWRITEBYTECODE=1 -e PIP_ONLY_BINARY=:all: \
  -v "$(pwd -W):/src:ro" -w /src \
  python:3.13.18-slim-trixie@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7 \
  sh -c 'pip install -q --user --require-hashes --root-user-action=ignore -r tests/requirements.txt && python -m pytest -q'
```

En PowerShell:

```powershell
docker run --rm -e PYTHONDONTWRITEBYTECODE=1 -e PIP_ONLY_BINARY=:all: -v "${PWD}:/src:ro" -w /src python:3.13.18-slim-trixie@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7 sh -c 'pip install -q --user --require-hashes --root-user-action=ignore -r tests/requirements.txt && python -m pytest -q'
```

- `tests/requirements.txt` fija boto3 y botocore en 1.43.127, las versiones de la imagen `public.ecr.aws/lambda/python:3.13` al 2026-11-28, y pytest y pytest-cov con sus dependencias, todo con hash. Las pruebas pasan también en esa imagen, con su boto3. Pero el runtime que corre en AWS puede traer un botocore anterior: en Dev, el 2026-11-30, `FilterLogEvents` rechazó `startFromHead`, que botocore conoce desde junio de 2026. Por eso la función repite la búsqueda sin ese parámetro si el SDK no lo conoce, y cuatro pruebas cubren ese caso.
- `tests/eventos/` tiene los mensajes de CloudWatch que usan las pruebas, con la cuenta `123456789012`. Salen del esquema documentado, porque se escribieron antes de que las alarmas se aplicaran en Dev, el 2026-11-30: quedan así, porque los mensajes reales de Dev se perdieron con el ambiente, que se destruyó el 2026-12-02. El reemplazo queda pendiente para la próxima vez que exista un ambiente, con la línea `alarma recibida` (ver "Cómo leer sus logs"), sin la cuenta ni ARNs de suscripción.
- En el CI corren en el job `Lambda de alertas (pytest)`, con el mismo comando, el usuario del runner y el código de solo lectura.

## Cómo se despliega

Con el `apply` de `infra/`, como el resto del ambiente: no hay paso de build. Terraform arma el zip en el plan (`data "archive_file"`), con este único archivo, en `infra/.build/alertas.zip`. Lo que hay que saber:

- **El código va en LF** (`.gitattributes`), y el zip, con modo de archivo fijo: da el mismo hash en Windows y en Linux. Un `apply` desde otra máquina no redespliega la función si el código no cambió.
- **El plan y el apply van en la misma máquina:** el apply de un plan guardado necesita el zip que armó el plan. Por eso el CD (#26) planea y aplica en el mismo job ([ADR 0007](../../docs/adr/0007-cd.md)).
- **Cada mail tiene que confirmar su suscripción** al tópico de avisos: en Dev, cada vez que se crea de cero (como el 2026-12-02), y en Test y Prod, cada vez que el CD los crea. Hasta que alguien confirma, no llega ningún aviso.

## Antes del primer apply

En el Learner Lab, la función corre con `LabRole`, y Terraform aplica con `voclabs`. El simulador de IAM probó lo básico (ver el ADR 0006), y esto es lo que faltaba simular. El primer apply en Dev, el 2026-11-30 (46466863506), anduvo sin que el lab negara nada, pero no usó el interruptor (`Put`/`DeleteFunctionConcurrency`) ni lo que lee la función con `LabRole`. Las dos cosas se probaron en Dev el 2026-12-02 (ADR 0006, "Evidencia"): estos pasos quedan para un lab o una cuenta nuevos. Con una sesión del lab, en Git Bash:

```bash
export AWS_DEFAULT_REGION=us-east-1 MSYS_NO_PATHCONV=1
CUENTA="$(aws sts get-caller-identity --query Account --output text | tr -d '\r')"
Q='EvaluationResults[].[EvalActionName,EvalDecision]'

# 1. Lo que el provider usa con voclabs. Si ListVersionsByFunction o GetFunctionCodeSigningConfig
#    dan implicitDeny, frenar: la función se crearía, pero Terraform no la podría leer.
aws iam simulate-principal-policy --policy-source-arn "arn:aws:iam::$CUENTA:role/voclabs" \
  --resource-arns "arn:aws:lambda:us-east-1:$CUENTA:function:tero-dev-alertas" \
  --action-names lambda:ListVersionsByFunction lambda:GetFunctionCodeSigningConfig lambda:GetPolicy \
    lambda:ListTags lambda:UntagResource lambda:UpdateFunctionConfiguration \
    lambda:PutFunctionEventInvokeConfig lambda:GetFunctionEventInvokeConfig \
    lambda:UpdateFunctionEventInvokeConfig lambda:DeleteFunctionEventInvokeConfig \
    lambda:PutFunctionConcurrency lambda:DeleteFunctionConcurrency \
  --query "$Q" --output text | tr -d '\r'

# 2. Los recursos nuevos, por nombre, con voclabs (lo del 28/11 se simuló sin recurso): el grupo
#    de logs de la función, el tópico de avisos y una de las alarmas de respaldo.
aws iam simulate-principal-policy --policy-source-arn "arn:aws:iam::$CUENTA:role/voclabs" \
  --resource-arns "arn:aws:logs:us-east-1:$CUENTA:log-group:/aws/lambda/tero-dev-alertas" \
  --action-names logs:CreateLogGroup logs:PutRetentionPolicy logs:TagResource logs:ListTagsForResource \
  --query "$Q" --output text | tr -d '\r'
aws iam simulate-principal-policy --policy-source-arn "arn:aws:iam::$CUENTA:role/voclabs" \
  --resource-arns "arn:aws:sns:us-east-1:$CUENTA:tero-dev-avisos" \
  --action-names sns:CreateTopic sns:Subscribe sns:GetTopicAttributes sns:TagResource \
  --query "$Q" --output text | tr -d '\r'
aws iam simulate-principal-policy --policy-source-arn "arn:aws:iam::$CUENTA:role/voclabs" \
  --resource-arns "arn:aws:cloudwatch:us-east-1:$CUENTA:alarm:tero-dev-alertas-errores" \
  --action-names cloudwatch:PutMetricAlarm cloudwatch:TagResource --query "$Q" --output text | tr -d '\r'

# 3. Lo que lee la función con LabRole. Si FilterLogEvents da implicitDeny, probar el plan B:
#    logs:StartQuery y logs:GetQueryResults (Logs Insights).
LAB="arn:aws:iam::$CUENTA:role/LabRole"
aws iam simulate-principal-policy --policy-source-arn "$LAB" \
  --resource-arns "arn:aws:logs:us-east-1:$CUENTA:log-group:/tero/dev/catalog:*" \
  --action-names logs:FilterLogEvents logs:StartQuery --query "$Q" --output text | tr -d '\r'
aws iam simulate-principal-policy --policy-source-arn "$LAB" \
  --resource-arns "arn:aws:ecs:us-east-1:$CUENTA:service/tero-dev/catalog" \
  --action-names ecs:DescribeServices --query "$Q" --output text | tr -d '\r'
aws iam simulate-principal-policy --policy-source-arn "$LAB" \
  --action-names ecs:DescribeTaskDefinition ecs:ListTasks logs:GetQueryResults \
  --query "$Q" --output text | tr -d '\r'
aws iam simulate-principal-policy --policy-source-arn "$LAB" \
  --resource-arns "arn:aws:ecs:us-east-1:$CUENTA:task/tero-dev/0123456789abcdef" \
  --action-names ecs:DescribeTasks --query "$Q" --output text | tr -d '\r'
aws iam simulate-principal-policy --policy-source-arn "$LAB" \
  --resource-arns "arn:aws:sns:us-east-1:$CUENTA:tero-dev-avisos" \
  --action-names sns:Publish --query "$Q" --output text | tr -d '\r'
aws iam simulate-principal-policy --policy-source-arn "$LAB" \
  --resource-arns "arn:aws:logs:us-east-1:$CUENTA:log-group:/aws/lambda/tero-dev-alertas:*" \
  --action-names logs:CreateLogStream logs:PutLogEvents --query "$Q" --output text | tr -d '\r'

# 4. La concurrencia de la cuenta: confirma que no conviene reservar.
aws lambda get-account-settings --query AccountLimit
```

Todas tienen que dar `allowed`, salvo `logs:StartQuery` y `logs:GetQueryResults`, que importan solo si `FilterLogEvents` no lo da (el plan B). Lo que no dé `allowed` va al ADR 0006, con la decisión que se tomó.

## Cómo probarla en Dev

Con una sesión del lab, desde `infra/`:

1. **Antes del apply, los mails.** Van en `infra/alarmas.auto.tfvars`, que git ignora, así que hay uno por carpeta: lo tiene que tener la carpeta desde la que se aplica. Sin él, el apply no suscribe ningún mail a avisos y borra los que hubiera, y entonces la Lambda publica el aviso, pero no le llega a nadie:

   ```bash
   cp alarmas.auto.tfvars.example alarmas.auto.tfvars   # y poner los mails del equipo
   ```

   En el plan, ninguna `aws_sns_topic_subscription.email` puede decir `will be destroyed`. Las que el ambiente ya tiene no aparecen, y las que faltan dicen `will be created`.

2. Que los mails estén confirmados en el tópico de avisos. Si alguno dice `PendingConfirmation`, confirmarlo desde el mail de AWS:

   ```bash
   aws sns list-subscriptions-by-topic --topic-arn "$(terraform output -raw avisos_topic_arn | tr -d '\r')" \
     --query 'Subscriptions[].SubscriptionArn' --output text
   ```

3. Forzar la alarma de memoria de catalog. En menos de un minuto llega "[ALARM] tero-dev catalog: memoria (sin valor, ver el motivo)", y en la evaluación siguiente, el OK con el valor real:

   ```bash
   aws cloudwatch set-alarm-state --alarm-name tero-dev-catalog-memoria \
     --state-value ALARM --state-reason "Prueba de la Lambda de alertas (#29)"
   ```

4. Ver la ejecución en los logs de la función (abajo).

El caso con errores de verdad (orders en 0) está en el [runbook de 5xx](../../docs/runbooks/alarma-5xx.md#cómo-probarla), y el camino de respaldo, en el [de la Lambda](../../docs/runbooks/alarma-lambda-alertas.md#cómo-probarla).

## Cómo leer sus logs

Están en `/aws/lambda/tero-<ambiente>-alertas`, en JSON, con los mismos campos que los servicios (`time`, `level`, `service` = `alertas`, `msg`) más `request_id` y `logger`. Cada aviso deja:

- `arranque`, solo en un arranque en frío y antes de `START`, porque sale al cargar el módulo: las versiones de Python, boto3 y botocore del runtime.
- `alarma recibida`: la alarma, el estado y el mensaje de CloudWatch tal cual (`mensaje`). Es la materia prima de los fixtures.
- `aviso enviado`: el asunto, el `message_id` de SNS y `contexto_faltante`.
- Un `warn` por cada búsqueda de contexto que falló, con el detalle.
- Lambda suma `START`, `END` y `REPORT`, con la duración y la memoria usada.

```bash
# Sin MSYS_NO_PATHCONV=1, Git Bash le pasa /aws/lambda/... al CLI como una ruta de Windows.
MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/tero-dev-alertas --since 15m --format short
```

En Logs Insights, sobre ese grupo:

```text
fields @timestamp, msg, alarma, estado, asunto, message_id, contexto_faltante
| filter service = "alertas"
| sort @timestamp desc
| limit 20
```

## Límites

- **Sin deduplicación.** SNS y Lambda entregan al menos una vez: muy de vez en cuando, el mismo aviso puede llegar dos veces.
- **El contexto puede faltar.** Si AWS no contesta o falta un permiso, el aviso sale sin esa parte y lo dice. Si AWS no contesta, cada llamada corta a los 9 s como mucho, y una lectura de contexto arranca solo si quedan 19 s: así queda el tiempo de publicar. Si contesta, pero muy lento, la función puede llegar a su timeout de 30 s, y ahí actúan el reintento y `on_failure`: los timeouts de cada llamada valen por cada lectura, y no por la respuesta entera.
- **Solo busca las líneas JSON con `level` error** (`{ $.level = "error" }`). Las que no son JSON, como una traza antes de que arranque el logger o un panic de Go fuera del recovery, no se buscan: por eso el aviso dice "Ninguna línea con level error", y no que no hubo errores.
- **Un registro por invocación.** SNS manda siempre uno. Con varios, que solo pasa con un evento armado a mano, la reserva de tiempo cuida solo al registro que se está armando, y si uno falla, el reintento repite los avisos que ya salieron.
- **El SDK es el del runtime**, y AWS lo actualiza solo. La línea `arranque` dice cuál corre. Las pruebas fijan el de la imagen `public.ecr.aws/lambda/python:3.13` al 2026-11-28, y el de AWS puede ser anterior (ver "Las pruebas").
- **Los avisos de OK no traen logs**, y los de 5xx no traen tareas detenidas: serían seis búsquedas más.
- **No avisa lo que las alarmas no ven:** un ciclo de OOM rápido o una tienda caída sin tráfico. Para eso está la fase 2, con EventBridge (ADR 0006).

## Archivos

| Archivo | Qué es |
|---|---|
| `src/alertas.py` | El handler (`alertas.handler`). Va solo en el zip |
| `tests/test_alertas.py` | Las pruebas |
| `tests/conftest.py` | El entorno de las pruebas: región y credenciales falsas, los Stubbers y los eventos de SNS |
| `tests/eventos/` | Mensajes de CloudWatch de ejemplo |
| `tests/requirements.txt` | Las dependencias de las pruebas, fijas y con hash |
| `pytest.ini` | La configuración de pytest |
| `.coveragerc` | La cobertura: qué mide y el mínimo |
