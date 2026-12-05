# Informe de observabilidad

- **Fecha:** 2026-12-02
- **Ambiente:** Dev, creado de cero ese día con `main` en `40be34c` y `scripts/cd/desplegar.sh` desde una terminal (README, "Desplegar Dev desde cero"). Test y Prod no estaban levantados: el CD los crea y los destruye en cada corrida completa ([ADR 0007](../adr/0007-cd.md)). Al terminar la ventana, Dev se destruyó, como planea el [ADR 0005](../adr/0005-learner-lab-e-infraestructura.md#costo): los logs, el dashboard y las alarmas de esta ventana ya no existen en AWS, y lo que queda son los datos y las imágenes de este informe.
- **Ventana:** de las 16:52 a las 18:20, en hora de Uruguay (UTC-3), como los gráficos. El tráfico es el de las pruebas, no el de clientes: Newman después de cada despliegue, 180 requests con orders en 0, la rotación de la clave de la base, y un rollback y su vuelta.
- **Relacionado con:** los issues #24 (logs en CloudWatch), #27 (dashboard) y #28 (alarmas con su runbook), los ADR [0009](../adr/0009-observabilidad.md) y [0006](../adr/0006-lambda-de-alertas.md), y los runbooks de las alarmas de [5xx](../runbooks/alarma-5xx.md), de [memoria](../runbooks/alarma-memoria.md) y de la [Lambda de alertas](../runbooks/alarma-lambda-alertas.md).

## Interpretación

La observabilidad de Tero anduvo en Dev con datos reales, desde la falla hasta el aviso publicado en SNS. Una consulta de Logs Insights busca en los seis grupos a la vez y filtra por servicio, nivel, mensaje, path o status: todas las líneas de los servicios son JSON con esos campos. El dashboard mostró cada prueba donde tenía que mostrarla: los 503 de orders en la fila de la tienda, cada despliegue en la CPU de los servicios y cada alarma en la fila de la Lambda. Las dos alarmas de la aplicación se dispararon con datos reales y volvieron a OK, y la Lambda mandó cada aviso con el valor real y el contexto completo. Las dos de respaldo también saltaron cuando tenían que saltar, aunque `alarmas-sin-entregar` pudo dar además un falso positivo al final de la prueba de memoria, sin confirmar (ver "Alarmas"). Lo que no se vio es el último tramo: los mails de Dev quedaron sin confirmar, así que los avisos se leyeron en los logs de la Lambda y en las métricas de los tópicos, no en un buzón. Además, los gráficos muestran el tráfico de las pruebas en Dev, no el de clientes. Para la defensa faltan dos cosas: confirmar los mails y mostrar un aviso que llegue, y capturar el dashboard de Prod con tráfico.

## Qué se hizo

| Hora | Prueba | Resultado |
|---|---|---|
| 16:52 a 17:12 | Dev de cero, con las tres fases del primer apply | Newman, 12 de 12 |
| 17:18 a 17:30 | 5xx: orders en 0 y 180 requests a `/api/orders` | ALARM y OK, con sus dos avisos |
| 17:18 a 17:30 | El respaldo de la Lambda: un `invoke` con un evento vacío | `alertas-errores` en ALARM y en OK, y el mensaje crudo de `on_failure` |
| 17:31 a 17:33 | `desplegar.sh` otra vez, con el mismo SHA | `No changes.` y Newman, 12 de 12 |
| 17:39 a 17:44 | Memoria: el umbral en 1 %, y de vuelta en 85 % | Las seis alarmas en ALARM y en OK, con doce avisos |
| 17:46 a 17:50 | El interruptor de la Lambda, por la CLI | Los eventos van directo a `on_failure`, sin invocar la función |
| 17:52 a 17:58 | La rotación de la clave de la base | Newman, 12 de 12, y ningún error de clave |
| 17:59 a 18:08 | Rollback a `d5e3f82` y vuelta a `40be34c` | Newman, 12 de 12, las dos veces |
| 18:10 a 18:19 | `alarmas-sin-entregar`, con la suscripción de la Lambda borrada | ALARM, un apply que creó solo la suscripción, y OK |

Las alarmas tienen el detalle abajo, en "Alarmas", y en "Cómo probarla" de su runbook, salvo el interruptor, que está en "Apagar la función" del [runbook de la Lambda](../runbooks/alarma-lambda-alertas.md#apagar-la-función). La rotación y el rollback están en "Cómo probarlo" de [rotar una credencial](../runbooks/rotar-una-credencial.md#cómo-probarlo) y de [volver a una versión anterior](../runbooks/volver-a-una-version-anterior.md#cómo-probarlo). La creación de Dev está en el README, en ["Desplegar Dev desde cero"](../../README.md#desplegar-dev-desde-cero), y la segunda corrida de `desplegar.sh` probó esa receta.

## Logs (#24)

Hay un grupo por servicio, `/tero/dev/<servicio>`, con 7 días de retención. Las consultas corrieron sobre los seis grupos a la vez, de las 16:52 a las 18:09: 398 líneas.

**Por servicio y nivel:**

```text
fields service, level
| filter ispresent(service)
| stats count(*) as lineas by service, level
```

| Servicio | `info` | `warn` | `error` |
|---|---|---|---|
| admin | 4 | 0 | 0 |
| carts | 46 | 0 | 0 |
| catalog | 33 | 0 | 0 |
| checkout | 55 | 0 | 0 |
| orders | 24 | 0 | 0 |
| ui | 44 | 5 | 171 |

- **Quedan 16 líneas sin `service`, y no son de ningún servicio:** son de la tarea de `psql` del primer apply (`CREATE DATABASE`, `CREATE TABLE` y la lista de bases), que escribe en el grupo de catalog, en su propio stream (`db-init/...`). Las de los seis servicios son todas JSON, con `service` y `level`.
- **Los 171 errores son los requests de la prueba de 5xx.** La consulta del [runbook de 5xx](../runbooks/alarma-5xx.md#primeros-5-minutos) (`filter level = "error"`) los muestra uno por uno, con `service=ui`, `method=GET`, `path=/api/orders` y `status=503`. Agrupados como en el panel "Requests con 5xx por servicio" (`stats count(*) by bin(1m), service`), son 4 a las 17:18, entre 25 y 26 por minuto de las 17:19 a las 17:24, y 16 a las 17:25.
- **Los 5xx de ui, por path y status:** `filter service = "ui" and status >= 500 | stats count(*) as requests by path, status` da una sola fila: `/api/orders`, con 503, 171 requests.
- **Los 5 `warn` son de ui.** Tres son el aviso de Node por `util._extend`, que sale una vez por tarea, con su primer request: la de la creación, la del rollback y la de la vuelta. Los otros dos son requests de afuera a `/developmentserver/metadatauploader`, con 404: un escaneo automático de internet contra el ALB público, que no vino de las pruebas.
- **Los requests más lentos** (`filter ispresent(duration_ms) | sort duration_ms desc`) son los `POST` de Newman a carts y a checkout, de 95 a 128 ms.
- **Cada despliegue se ve en los arranques** (`filter msg in ['listening', 'Application startup complete.', 'Nest application successfully started']`): la rotación de la clave reinició los cuatro servicios que usan la base (catalog, carts, orders y admin), y el rollback y su vuelta, los seis. orders arrancó una vez más a las 17:26, cuando volvió a 1 al final de la prueba de 5xx.

## Dashboard (#27)

Es `tero-<ambiente>`, uno por ambiente (`terraform output dashboard_url`), y está definido en [`infra/observability.tf`](../../infra/observability.tf). Está ordenado como se diagnostica: arriba las alarmas, después lo que ve el cliente, cada servicio, los datos, los errores de los logs y la Lambda de alertas.

### Qué mirar en cada gráfico

| Gráfico | Qué muestra | Qué mirar |
|---|---|---|
| Alarmas | El estado de las nueve alarmas: 5xx, las seis de memoria y las dos de respaldo de la Lambda | Cuál está en ALARM. Es lo primero, y cada una tiene su runbook |
| Requests por minuto | `RequestCount` del ALB público: la tienda y admin | Si el tráfico es el de siempre. La alarma de 5xx no cuenta un minuto con menos de 20 requests, contando también los 503 que el ALB responde sin target, que este gráfico no muestra: con ui caída, acá puede verse 0 y la alarma contar el minuto igual |
| Errores 5xx por minuto | Los 5xx de los servicios y los del propio ALB | De dónde vienen: de un servicio, o del ALB, que responde 503 si no hay tareas sanas y 504 si tardan. Es lo que mira la alarma de 5xx |
| Latencia de la tienda | p50 y p95 de `TargetResponseTime` | Si sube el p95 y no el p50, se traban algunos requests. Si suben los dos, está todo lento |
| CPU por servicio | El promedio de cada servicio | Un servicio que se dispara mientras sube la latencia |
| Memoria por servicio | El máximo de las tareas de cada servicio, con la línea de la alarma | Una curva que sube y no baja, que es probablemente una pérdida de memoria, o que se acerca a la línea. Es lo que mira la alarma de memoria |
| PostgreSQL: CPU y conexiones | La CPU de RDS y las conexiones abiertas | Conexiones que caen a 0 con los servicios arriba: no se conectan, por la clave o la red. CPU alta: consultas pesadas |
| PostgreSQL: espacio libre | `FreeStorageSpace`, cada 5 minutos | Que no baje de golpe: con el disco lleno, la base deja de escribir |
| Redis: CPU y conexiones | La CPU del motor y las conexiones | Conexiones que no pasan de las que Redis tiene sin checkout (5 en Dev, nunca 0) mientras checkout recibe requests: no llega a Redis, por la clave o TLS. Que bajen un rato cuando se reinicia checkout es normal |
| Requests con 5xx por servicio (logs) | Los requests con `status` 500 o más de los logs, por servicio | Qué servicio devuelve los 5xx, que el ALB no distingue. Si es ui, el path de "Últimos errores" (`/api/<servicio>`) dice a qué backend llamaba |
| Últimos errores (logs) | Las últimas 50 líneas con `level` = `error` de los seis servicios | El mensaje, el path y el error: el punto de partida para Logs Insights |
| Lambda de alertas | Invocaciones, errores y duración máxima | Errores: ver el [runbook de la Lambda](../runbooks/alarma-lambda-alertas.md). Invocaciones sin cambios de estado de alarmas no deberían existir |
| Tópico de alarmas | Publicados, entregados a la Lambda y fallidos, cada 5 minutos | Que publicados y entregados coincidan: si no, salta `alarmas-sin-entregar` |
| Llamados entre servicios (ALB interno) | Requests y 5xx entre ui y los backends, solo en el Learner Lab | Los 5xx de un backend que ui reenvía, como los 503 de orders sin tareas |

### Con los datos de las pruebas

Los once gráficos de métricas, de las 16:52 a las 18:20, sacados con `get-metric-widget-image`. Los dos de logs y el de las alarmas no se pueden exportar así: sus datos están arriba, en "Logs", y abajo, en "Alarmas".

**La tienda.** Los picos chicos son Newman: la creación (17:12), `desplegar.sh` sin cambios (17:33), la rotación (17:56), el rollback (18:03) y la vuelta (18:08). Los dos requests sueltos de las 18:04 y las 18:06 son el escaneo de internet que aparece en "Logs". La meseta de 25 por minuto, de 17:19 a 17:25, es la prueba de 5xx, y sus 503 aparecen como 5xx de los servicios, no del ALB: los devuelve ui, que reenvía la respuesta del ALB interno. La latencia va de 3 a 130 ms, y los picos del p95 son las corridas de Newman, cuyos `POST` son los requests más lentos.

![Requests por minuto](observabilidad/01-requests.png)

![Errores 5xx por minuto](observabilidad/02-5xx.png)

![Latencia de la tienda](observabilidad/03-latencia.png)

**Los servicios.** La CPU salta en cada arranque: la creación (17:04 y 17:10), la rotación (17:55), el rollback (18:01) y la vuelta (18:05). Fuera de eso, ninguno pasa del 1 %. La memoria queda lejos de la línea de la alarma, en 85 %: checkout y carts, cerca del 9 %, y catalog y orders, cerca del 1 %. Por eso un umbral de 1 % alcanzó para dispararlas todas.

![CPU por servicio](observabilidad/04-cpu.png)

![Memoria por servicio](observabilidad/05-memoria.png)

**Los datos.** Las conexiones a PostgreSQL bajan de 3 a 2 mientras orders está en 0, y suben a 6 en la rotación, el rollback y la vuelta, mientras conviven las tareas viejas y las nuevas (en la creación, a 5). El espacio libre bajó de 20,6 a 19,5 GB en una hora y 20 minutos, casi sin datos nuevos: es lo que hay que vigilar si un ambiente queda prendido días. Las conexiones a Redis bajan en el rollback y en la vuelta, cuando se reinicia checkout, que es el único que lo usa.

![PostgreSQL: CPU y conexiones](observabilidad/06-postgres-cpu.png)

![PostgreSQL: espacio libre](observabilidad/07-postgres-espacio.png)

![Redis: CPU y conexiones](observabilidad/08-redis.png)

**La Lambda y el tópico de las alarmas.** Siete invocaciones a las 17:05 y 17:06, al crear Dev: cada alarma del tópico pasa de `INSUFFICIENT_DATA` a OK y manda su aviso. Los errores de las 17:18 y 17:19 son el `invoke` vacío y su reintento. Una invocación a las 17:24 y otra a las 17:30, la alarma de 5xx, con la duración más alta, 3,2 segundos. Doce de 17:40 a 17:44, las de memoria. Ninguna en el interruptor ni en `alarmas-sin-entregar`. En el tópico, publicados y entregados coinciden en todos los períodos de 5 minutos, salvo el de las 18:10: 2 publicados y ninguno entregado, con la suscripción borrada. Eso es lo que mira `alarmas-sin-entregar`.

![Lambda de alertas](observabilidad/09-lambda.png)

![Tópico de alarmas](observabilidad/10-topico-alarmas.png)

**Los llamados entre servicios.** Los requests de ui a los backends siguen a Newman. Los 9 de las 17:18 son los primeros de la prueba de 5xx, que todavía llegaron a orders. Después, de 17:18 a 17:25, los 5xx del ALB interno: orders sin tareas sanas.

![Llamados entre servicios](observabilidad/11-alb-interno.png)

## Alarmas (#28)

Las dos de la aplicación y las dos de respaldo de la Lambda se probaron forzándolas con datos reales. Los avisos se leyeron en los logs de la Lambda (`aviso enviado`, con el asunto y el `message_id` de SNS), porque los mails de Dev estaban sin confirmar.

| Alarma | Cómo se forzó | ALARM | OK | Aviso |
|---|---|---|---|---|
| `tero-dev-alb-5xx` | orders en 0 y 180 requests a `/api/orders` | 6 minutos después de bajar orders | 5 minutos después de volver orders | "[ALARM] tero-dev tienda: 100 % de requests con 5xx (umbral 5 %)", en 3 segundos y sin contexto faltante. Después, "[OK] tero-dev tienda: 0 % de requests con 5xx (umbral 5 %)" |
| `tero-dev-<servicio>-memoria`, las seis | `alarm_memory_percent=1` | Entre 30 segundos y 2 minutos después del apply | Entre 18 segundos y 2 minutos después del apply con 85 % | Doce, con el valor real: de 1,2 % (catalog) a 9,4 % (el OK de checkout), por ejemplo "[ALARM] tero-dev carts: memoria al 9,2 % (umbral 1 %)" |
| `tero-dev-alertas-errores` | Un `invoke` con un evento vacío: la función falla y Lambda la reintenta al minuto | Un minuto después del `invoke` | 11 minutos después del ALARM | El mail de CloudWatch y el mensaje crudo de `on_failure`, los dos al tópico de avisos |
| `tero-dev-alarmas-sin-entregar` | La suscripción de la Lambda borrada y la alarma de memoria de catalog forzada | 2 minutos después de borrar la suscripción | 5 minutos después del apply que la volvió a crear | El mail de CloudWatch, al tópico de avisos |

- **La Lambda leyó todo el contexto.** Ningún aviso tuvo `contexto_faltante` ni un `warn`: el lab dejó a `LabRole` leer los logs, los servicios, las tareas detenidas y las task definitions. Los siete de ALARM, el de 5xx y los seis de memoria, dejaron en el log "el SDK no conoce startFromHead", el camino de respaldo para el botocore del runtime ([ADR 0006](../adr/0006-lambda-de-alertas.md#evidencia)).
- **Tardó entre 0,2 y 3,2 segundos por aviso**, y usó como mucho 96 MB de sus 256 MB.
- **Al crear un ambiente, la Lambda manda siete avisos de OK**, uno por cada alarma del tópico, cuando salen de `INSUFFICIENT_DATA` en su primera evaluación. Los de memoria dicen "sin valor": ECS todavía no tenía datos, y sin datos la alarma pasa a OK (`notBreaching`). Es esperable. En Dev no le llegaron a nadie, porque los mails estaban sin confirmar. En Test y Prod las suscripciones son nuevas cada vez que el CD los crea: los siete llegan solo a los mails que ya confirmaron la suya. Falta ver, con la próxima corrida del CD, que ahí también lleguen los siete a la Lambda ([ADR 0006](../adr/0006-lambda-de-alertas.md#en-contra-o-a-tener-en-cuenta)).
- **Con la función apagada**, Lambda recibió los dos eventos de la alarma de memoria forzada, el ALARM y el OK, y los descartó sin invocarla (`AsyncEventsReceived` y `AsyncEventsDropped` en 1 por minuto, a las 17:46 y a las 17:47, y ningún dato de `Invocations`). El tópico de avisos publicó un mensaje por cada uno, el crudo de `on_failure`, y `alertas-errores` siguió en OK.
- **Al final de la prueba de memoria, `alarmas-sin-entregar` pudo dar un falso positivo.** El tópico de avisos publicó dos mensajes, a las 17:44 y a las 17:45, que no salieron de la Lambda, de `on_failure` ni de `alertas-errores`: serían el ALARM y el OK de esa alarma, por una métrica que llegó más tarde que la otra. No se confirmó con su historial ([ADR 0006](../adr/0006-lambda-de-alertas.md#en-contra-o-a-tener-en-cuenta)).

## Lo que falta

Lo que necesita un ambiente se hace después de la entrega y antes de la defensa (del 8 al 18/12), con una sesión del lab y Dev creado de nuevo:

- **Los mails confirmados, y una captura de un aviso.** En Dev quedaron sin confirmar. Antes de la defensa hay que confirmar los del Dev nuevo y los de Prod, que se crean de nuevo en cada corrida completa ([ADR 0009](../adr/0009-observabilidad.md)).
- **Una captura del dashboard de Prod con tráfico**, desde la consola, para la defensa: el gráfico de las alarmas y los dos de logs no salen con `get-metric-widget-image`, así que esa captura es lo único que los muestra. Prod se destruye al final de cada corrida completa del CD, salvo con `mantener_prod`: la captura sale de una corrida con esa marca, un rato antes de la defensa ([README de `infra/`](../../infra/README.md#qué-queda-prendido)).
- **El segundo caso del runbook de 5xx**, con ui en 0: no se probó.
- **El interruptor por PR**, con `alertas_apagada = true`: se probó el camino de emergencia, por la CLI.
- **Las métricas de `/metrics`** de catalog, carts y orders siguen sin recolectarse, y las tareas que ECS detiene siguen sin aviso propio: ADR 0009 y fase 2 del ADR 0006.

## Cómo repetirlo

Con una sesión del lab y Dev creado de nuevo (README de `infra/`, ["Qué queda prendido"](../../infra/README.md#qué-queda-prendido)), en Git Bash, desde `infra/` y después del `init` de Dev:

- **Las alarmas:** "Cómo probarla" de los runbooks de [5xx](../runbooks/alarma-5xx.md#cómo-probarla), de [memoria](../runbooks/alarma-memoria.md#cómo-probarla) y de la [Lambda](../runbooks/alarma-lambda-alertas.md#cómo-probarla). Los avisos, en los logs de la función:

  ```bash
  MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/tero-dev-alertas --since 30m --format short | grep 'aviso enviado'
  ```

- **El interruptor y el camino crudo:** "Apagar la función" del [runbook de la Lambda](../runbooks/alarma-lambda-alertas.md#apagar-la-función), con la alarma de memoria de catalog forzada como en "Cómo probarla" del de [memoria](../runbooks/alarma-memoria.md#cómo-probarla). Las métricas, a los 3 minutos:

  ```bash
  DESDE="$(date -u -d '-10 minutes' +%FT%TZ)"; HASTA="$(date -u +%FT%TZ)"
  for m in AsyncEventsReceived AsyncEventsDropped Invocations; do
    echo "$m"
    aws cloudwatch get-metric-statistics --namespace AWS/Lambda --metric-name "$m" \
      --dimensions Name=FunctionName,Value=tero-dev-alertas --start-time "$DESDE" --end-time "$HASTA" \
      --period 60 --statistics Sum --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,Sum]' --output text
  done
  echo "avisos publicados"
  aws cloudwatch get-metric-statistics --namespace AWS/SNS --metric-name NumberOfMessagesPublished \
    --dimensions Name=TopicName,Value=tero-dev-avisos --start-time "$DESDE" --end-time "$HASTA" \
    --period 60 --statistics Sum --query 'sort_by(Datapoints,&Timestamp)[].[Timestamp,Sum]' --output text
  ```

- **Las consultas de Logs Insights:** en la consola, con los seis grupos `/tero/dev/*` elegidos, o con el CLI. Las horas van en segundos desde 1970:

  ```bash
  ID="$(MSYS_NO_PATHCONV=1 aws logs start-query \
    --log-group-names /tero/dev/ui /tero/dev/catalog /tero/dev/carts /tero/dev/checkout /tero/dev/orders /tero/dev/admin \
    --start-time "$(date -d '-2 hours' +%s)" --end-time "$(date +%s)" \
    --query-string 'fields service, level | filter ispresent(service) | stats count(*) as lineas by service, level' \
    --query queryId --output text | tr -d '\r')"
  until aws logs get-query-results --query-id "$ID" --query status --output text | grep -qE 'Complete|Failed|Cancelled|Timeout'; do sleep 2; done
  aws logs get-query-results --query-id "$ID"
  ```

- **Las imágenes del dashboard:** el cuerpo sale de `aws cloudwatch get-dashboard --dashboard-name tero-dev`. De cada gráfico de tipo `metric` se toman sus `properties`, no el gráfico entero, y se les agregan el rango (`start`, y `end` si no termina ahora), el tamaño en píxeles (900 por 420) y `"timezone": "-0300"`, para que el eje quede en hora de Uruguay, como acá. Ese es el JSON que acepta `aws cloudwatch get-metric-widget-image`, que devuelve el PNG en base64. Todo va a la carpeta temporal, porque el cuerpo trae la cuenta en los ARN de las alarmas y git no lo ignoraría en `infra/`. Con `jq`, las últimas dos horas:

  ```bash
  aws cloudwatch get-dashboard --dashboard-name tero-dev --query DashboardBody --output text | tr -d '\r' > "$TEMP/cuerpo.json"
  n=0
  jq -c '.widgets[] | select(.type == "metric") | .properties + {start: "-PT2H", timezone: "-0300", width: 900, height: 420}' "$TEMP/cuerpo.json" |
    while read -r w; do
      n=$((n + 1))
      aws cloudwatch get-metric-widget-image --metric-widget "$w" --output-format png \
        --query MetricWidgetImage --output text < /dev/null | tr -d '\r' | base64 -d > "$TEMP/grafico-$n.png"
    done
  ```
