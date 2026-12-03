# Runbook: alarmas de respaldo de la Lambda de alertas

Son `tero-<ambiente>-alertas-errores` y `tero-<ambiente>-alarmas-sin-entregar`. Cuidan a la Lambda que arma los avisos de las otras alarmas (`infra/alertas.tf`, [ADR 0006](../adr/0006-lambda-de-alertas.md)), y por eso avisan directo al tópico `tero-<ambiente>-avisos`, sin pasar por ella: lo que llega es el mail de CloudWatch, no un aviso con contexto.

## Qué mide cada una y cuándo se dispara

| Alarma | Qué mide | Se dispara si |
|---|---|---|
| `tero-<ambiente>-alertas-errores` | `AWS/Lambda Errors` de `tero-<ambiente>-alertas`: las invocaciones que terminaron con error (no pudo publicar, un bug o un timeout) | Hay al menos un error en 1 de los últimos 5 minutos |
| `tero-<ambiente>-alarmas-sin-entregar` | El tópico `tero-<ambiente>-alarmas`, en períodos de 5 minutos: lo publicado, contra lo entregado a la Lambda y lo fallido | Un cambio de estado de una alarma no le llegó a la Lambda: SNS no la pudo invocar, o el tópico ya no tiene su suscripción |

- Sin datos no se disparan (`notBreaching`).
- Avisan al dispararse y al volver a OK.

## Impacto

- **`alertas-errores`:** los avisos siguen llegando, pero crudos: es el registro que manda Lambda por `on_failure`, un JSON con el asunto "AWS Notification Message". Si la función no puede publicar (por ejemplo, porque le falta `sns:Publish`), `on_failure` también falla, porque usa el mismo rol, y no llega nada más que esta alarma.
- **`alarmas-sin-entregar`:** un cambio de estado no le llegó a nadie: ni el aviso ni el crudo. Qué alarma cambió se ve en el dashboard.

En los dos casos, las alarmas de la tienda y de memoria siguen funcionando: lo que falla es el aviso.

## Primeros 5 minutos

1. **Abrí el dashboard** (`terraform output dashboard_url`). El widget de alarmas dice qué alarma de la tienda o de memoria cambió. La fila de la Lambda muestra sus invocaciones, errores y duración, y lo que publicó y entregó el tópico de las alarmas.
2. **Mirá los errores de la función:**

   ```bash
   # Sin MSYS_NO_PATHCONV=1, Git Bash le pasa /aws/lambda/... al CLI como una ruta de Windows.
   MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/tero-<ambiente>-alertas --since 30m --format short
   ```

   O en Logs Insights, sobre el grupo `/aws/lambda/tero-<ambiente>-alertas`. Las excepciones las escribe el runtime de Lambda, en texto y con `[ERROR]`, y los timeouts dicen `Task timed out`; los `warn` y los `error` del handler son JSON:

   ```text
   fields @timestamp, @message
   | filter @message like /"level":"(error|warn)"|\[ERROR\]|Task timed out/
   | sort @timestamp desc
   | limit 20
   ```

3. **Si llegó un mail crudo ("AWS Notification Message"),** el cambio de estado está adentro. Es un JSON:
   - `requestPayload.Records[0].Sns.Message` es el mensaje de la alarma, también en JSON: `AlarmName`, `NewStateValue` y `NewStateReason`.
   - `responsePayload` trae el error de la función (`errorType` y `errorMessage`).
   - `requestContext.condition` dice por qué llegó, por ejemplo `RetriesExhausted` si falló las dos veces.

   **No abras los links del JSON crudo.** Trae el `UnsubscribeUrl` de la suscripción de la Lambda: si alguien lo abre, la Lambda deja de recibir las alarmas.
4. **Mirá que el tópico de las alarmas tenga su suscriptor y su permiso:**

   ```bash
   aws sns list-subscriptions-by-topic --topic-arn "$(terraform output -raw alarm_topic_arn | tr -d '\r')" \
     --query 'Subscriptions[].[Protocol,Endpoint]' --output text
   aws lambda get-policy --function-name tero-<ambiente>-alertas --query Policy --output text
   ```

   Tiene que aparecer `lambda` con el ARN de `tero-<ambiente>-alertas`, y la política tiene que tener el permiso `AlarmasPorSNS`, para `sns.amazonaws.com`, desde ese tópico.

## Causas frecuentes y qué hacer

| Lo que ves | Causa probable | Qué hacer |
|---|---|---|
| `alertas-errores`, y en los logs `AuthorizationError` o `AccessDenied` al publicar | Al rol le falta `sns:Publish` en avisos. En cuenta propia, la política de `iam.tf`; en el lab, `LabRole` | Revisar la política o simular `LabRole` (README de `serverless/alertas`). Mientras, mirar el dashboard |
| `alertas-errores`, y `Task timed out after 30.00 seconds` | AWS respondió más lento que los timeouts de cada llamada. Es raro: la función arranca una lectura de contexto solo si le queda el tiempo de publicar (ADR 0006) | El reintento suele alcanzar. Si se repite, buscar en los logs qué lectura tarda (los `warn` de contexto) |
| `alertas-errores`, con `ValueError: El evento no trae Records de SNS` o `ValueError: El registro no trae el mensaje de SNS (Sns.Message)` | Alguien invocó la función con otro evento, por ejemplo la prueba de este runbook | Nada, si fue a propósito |
| `alertas-errores`, con otro error (`KeyError`, `TypeError`) después de un cambio en el handler | Un bug | Apagar la función (abajo), volver al commit anterior de `serverless/alertas/src/alertas.py` y aplicar. Abrir un issue con el evento |
| `alarmas-sin-entregar`, y el tópico sin la suscripción de la Lambda | Alguien la dio de baja, por ejemplo con el link del JSON crudo | `terraform apply` la vuelve a crear |
| `alarmas-sin-entregar`, con la suscripción pero sin el permiso | Se borró el permiso de la función | `terraform apply` lo vuelve a crear |
| `alarmas-sin-entregar`, con todo en su lugar y sin errores | Un falso positivo: una publicación y su entrega cayeron en períodos de 5 minutos distintos, o una de las dos métricas llegó más tarde (ADR 0006) | Mirar el panel del tópico de alarmas: si publicados y entregados coinciden en los períodos vecinos, no se perdió nada |
| Avisos mal armados o repetidos | Un bug del handler | Apagar la función mientras se arregla |

### Apagar la función

- **En una emergencia**, con la CLI:

  ```bash
  aws lambda put-function-concurrency --function-name tero-<ambiente>-alertas --reserved-concurrent-executions 0
  ```

  Con la concurrencia reservada en 0, Lambda manda cada evento nuevo directo a `on_failure`, sin reintentos: los avisos llegan crudos, y `alertas-errores` no suena, porque no hay invocaciones.
- **El próximo `apply` la vuelve a prender.** La concurrencia la maneja Terraform: el plan muestra `reserved_concurrent_executions = 0 -> -1`. Para que quede apagada, un PR con `alertas_apagada = true` en `envs/<ambiente>.tfvars`.
- **Para volver:** `aws lambda delete-function-concurrency --function-name tero-<ambiente>-alertas`, o el `apply` con `alertas_apagada = false`.

Probado en Dev el 2026-12-02, por la CLI: con la función apagada, se forzó la alarma de memoria de catalog. Lambda recibió los dos eventos, el ALARM y el OK, y los descartó sin invocar la función (`AsyncEventsReceived` y `AsyncEventsDropped` en 1 en cada uno de los dos minutos, y ninguna `Invocations`), y avisos publicó un mensaje por cada uno: los crudos de `on_failure`. `alertas-errores` siguió en OK. El plan con la función apagada dio `Plan: 0 to add, 1 to change, 0 to destroy.`, con `reserved_concurrent_executions = 0 -> -1`, y después de `delete-function-concurrency`, `No changes.`. El lab dejó usar `PutFunctionConcurrency` y `DeleteFunctionConcurrency`. El camino por PR, con `alertas_apagada = true`, no se probó.

## Cómo probarla

En Dev o Test, nunca en Prod. Los comandos van en Git Bash, desde `infra/`.

**`alertas-errores` y el camino crudo.** Un evento que no es de SNS hace fallar la función. La respuesta va a la carpeta temporal, para que no quede un archivo suelto en `infra/`:

```bash
aws lambda invoke --function-name tero-dev-alertas --invocation-type Event \
  --cli-binary-format raw-in-base64-out --payload '{}' "$TEMP/salida.json"
```

Responde `"StatusCode": 202`. Lambda reintenta al minuto, y después llega a los mails el "AWS Notification Message", con `"condition": "RetriesExhausted"` y el evento vacío en `requestPayload`. Además, `tero-dev-alertas-errores` pasa a ALARM y, unos 10 minutos después, a OK. Tarda más que los 5 minutos de la tabla porque, sin invocaciones, `Errors` no tiene datos, y CloudWatch sigue contando los errores reales que quedan en su rango de evaluación.

Probado en Dev el 2026-12-02: los dos intentos fallaron con "El evento no trae Records de SNS", con un minuto de diferencia. La alarma pasó a ALARM un minuto después del `invoke` y volvió a OK 11 minutos después. En ese minuto, el tópico de avisos publicó dos mensajes: el de `on_failure` y el mail de CloudWatch. Los mails estaban sin confirmar, así que lo que se vio es la métrica del tópico, no los mails.

**Solo el aviso de una alarma de respaldo,** sin romper nada:

```bash
aws cloudwatch set-alarm-state --alarm-name tero-dev-alertas-errores \
  --state-value ALARM --state-reason "Prueba del runbook"
```

Llega el mail de CloudWatch, directo de avisos. En la evaluación siguiente vuelve sola a OK.

**`alarmas-sin-entregar`, con la suscripción borrada:**

```bash
SUB="$(aws sns list-subscriptions-by-topic --topic-arn "$(terraform output -raw alarm_topic_arn | tr -d '\r')" \
  --query "Subscriptions[?Protocol=='lambda'].SubscriptionArn" --output text | tr -d '\r')"
aws sns unsubscribe --subscription-arn "$SUB"
aws cloudwatch set-alarm-state --alarm-name tero-dev-catalog-memoria \
  --state-value ALARM --state-reason "Prueba de alarmas-sin-entregar"
# Entre 1 y 10 minutos después llega tero-dev-alarmas-sin-entregar en ALARM. Después:
terraform apply -var-file=envs/dev.tfvars -var="image_tag=$(terraform output -raw image_tag | tr -d '\r')"
```

El plan del `apply` tiene que crear solo la suscripción. Mientras no hay suscripción, el aviso de la alarma de memoria no llega: eso es lo que avisa `alarmas-sin-entregar`.

Probado en Dev el 2026-12-02: `alarmas-sin-entregar` pasó a ALARM 2 minutos después de borrar la suscripción, con 2 mensajes publicados y ninguno entregado en el tópico de las alarmas, el ALARM y el OK de la alarma forzada. El plan dio `Plan: 1 to add, 0 to change, 0 to destroy.`, con `aws_sns_topic_subscription.alertas`, y la alarma volvió a OK 5 minutos después del apply.

**El aviso con contexto, de punta a punta:** está en "Cómo probarla" de los runbooks de [5xx](alarma-5xx.md) y de [memoria](alarma-memoria.md).

## Guion para la defensa (2 minutos)

Los logs de Dev duran 7 días, así que la ejecución de la demo no llega a la defensa: se repite así, con una sesión del lab y Dev prendido.

1. Abrir el dashboard: el widget de alarmas y la fila de la Lambda.
2. Forzar la alarma de memoria de catalog:

   ```bash
   aws cloudwatch set-alarm-state --alarm-name tero-dev-catalog-memoria \
     --state-value ALARM --state-reason "Demo de la Lambda de alertas"
   ```

   En menos de un minuto llega "[ALARM] tero-dev catalog: memoria (sin valor, ver el motivo)": mostrar el SHA, el estado en ECS, las tareas detenidas, los errores y los links. Un minuto después llega el OK, con el valor real.
3. Mostrar la ejecución: `MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/tero-dev-alertas --since 10m --format short` (en Git Bash, sin `MSYS_NO_PATHCONV=1` el nombre del grupo llega como una ruta de Windows). Tienen que estar `alarma recibida`, `aviso enviado` y la línea `REPORT`, con la duración y la memoria.
4. Explicar qué pasa si la Lambda falla: el reintento, `on_failure` a avisos, `alertas-errores` y `alarmas-sin-entregar` (este runbook).

## Al cerrar

- Las dos alarmas de respaldo en OK, la suscripción de la Lambda en el tópico de las alarmas y el permiso en su lugar.
- Si hubo que apagar la función, que `alertas_apagada` quede como corresponde en el `.tfvars`, por PR.
- Si fue un bug, un issue con el evento (el de `requestPayload`, sin el `UnsubscribeUrl` ni la cuenta) para sumarlo a los fixtures de `serverless/alertas/tests/eventos/`.
