# Runbook: alarma `tero-<ambiente>-alb-5xx`

## Qué mide y cuándo se dispara

Es el porcentaje de requests al ALB público que terminan en 5xx. Cuenta la tienda (puerto 80) y admin (8081), porque las métricas del ALB van por balanceador. Suma los 5xx que devuelve un servicio (`HTTPCode_Target_5XX_Count`) y los que devuelve el propio ALB (`HTTPCode_ELB_5XX_Count`), por ejemplo un 503 cuando no hay tareas sanas.

Si ui no tiene ninguna tarea registrada (0 tareas, o tareas que nunca llegan a RUNNING), el ALB responde 503 sin elegir un target, y esos requests no entran en `RequestCount`. Por eso el total suma también `HTTPCode_ELB_503_Count`: con la tienda entera caída, la alarma marca 100 %.

- Se dispara si pasa el 5 % (`alarm_5xx_percent`) en **3 de los últimos 5 minutos**.
- Solo cuenta los minutos con al menos 20 requests (`alarm_min_requests`). Con menos tráfico, un solo error sería el 100 %.
- Sin tráfico no se dispara. Es uno de los dos huecos que encontró la revisión del #46: en Dev y Test, una tienda caída sin visitas no avisa. Lo taparía la fase 2 de la Lambda de alertas ([ADR 0006](../adr/0006-lambda-de-alertas.md)).
- Avisa al dispararse y al volver a OK. El aviso lo arma la Lambda de alertas y llega a los mails del tópico `tero-<ambiente>-avisos`. Trae el valor, el estado de los seis servicios en ECS con el SHA que corre cada uno, los últimos errores de sus logs (sin ids de clientes) y los links a este runbook, al dashboard y a Logs Insights. Si la Lambda falla, llega el mensaje crudo: ver el [runbook de la Lambda](alarma-lambda-alertas.md).

Está definida en `infra/observability.tf`.

## Impacto

Los clientes ven errores en la tienda: no cargan los productos, el carrito o el checkout fallan. Si el 5xx es del ALB, puede estar caída toda la tienda.

## Primeros 5 minutos

1. **Leé el aviso.** Ya trae hechos los primeros pasos:
   - **ECS:** una línea por servicio. Si uno tiene menos tareas corriendo que las deseadas, trae también el último evento de ECS: ese suele ser el que falla. Con la tienda entera caída, es ui.
   - **¿Empezó con un despliegue?** Compará la hora del último despliegue de cada servicio con la del cambio de estado. El SHA desplegado es el mismo en los seis, salvo que el circuit breaker haya vuelto atrás alguno: ahí cada línea dice el suyo.
   - **Últimos errores:** los 5 más nuevos de los seis servicios, de 15 minutos antes a 1 después del cambio. Los de ui con `/api/<servicio>` señalan al backend.
   - Si algo no se pudo leer, lo dice en "Faltó contexto". El link de Logs Insights abre una consulta como la del paso 3, con `msg`, y con los seis grupos y el rango ya cargados.
2. **Abrí el dashboard** del ambiente (`terraform output dashboard_url`) y fijate en la fila de la tienda:
   - **¿Los 5xx son de los servicios o del ALB?** Si son del ALB, ui no tiene tareas sanas o registradas (503), o tardan demasiado (504): seguí en el paso 4. Si son de los servicios, seguí en el paso 3.
   - **¿Empezó justo después de un despliegue?** Si el aviso no lo dijo, `terraform output image_tag` da el SHA desplegado. Comparalo con el último merge a `main`.
3. **Buscá qué servicio falla.** El panel "Requests con 5xx por servicio" lo muestra. Para ver el detalle, en CloudWatch → Logs Insights, elegí los grupos `/tero/<ambiente>/*` y corré:

   ```text
   fields @timestamp, service, method, path, status, error
   | filter level = "error"
   | sort @timestamp desc
   | limit 50
   ```

   Los 5xx de ui suelen venir de un backend, y el servicio que falla es el del path: `/api/orders` es orders. Con el ALB interno (Learner Lab), un backend sin tareas sanas no deja un `proxy error`. El ALB interno responde 503, y ui lo reenvía como un request con `status` 503. Se ve también en la fila "Llamados entre servicios" del dashboard, como 5xx del ALB. Un `proxy error` (`ECONNREFUSED`, `ETIMEDOUT`) aparece cuando ui no llega ni al ALB interno. Ese log existe desde el #43: con una imagen anterior, ese caso no deja rastro en los logs de ui.
4. **Mirá el estado del servicio en ECS:**

   ```bash
   aws ecs describe-services --cluster tero-<ambiente> --services <servicio> \
     --query 'services[0].{deseadas:desiredCount,corriendo:runningCount,eventos:events[0:5].message}'
   ```

   Los eventos dicen si las tareas no arrancan (imagen que no baja, secreto que no se puede leer), si no pasan el health check o si el circuit breaker volvió atrás un despliegue. El aviso trae solo el último.

## Causas frecuentes y qué hacer

| Lo que ves | Causa probable | Qué hacer |
|---|---|---|
| Empezó con un despliegue y los logs muestran errores nuevos | Un cambio en la aplicación | Volver al SHA anterior, con el runbook [Volver a una versión anterior](volver-a-una-version-anterior.md): plan, revisarlo y aplicar. Después, abrir un issue con los logs |
| Requests de ui con 503 hacia un servicio (o `proxy error`), y ese servicio con 0 tareas corriendo | Las tareas no arrancan o se caen | Leer los eventos del paso 4 y los logs del servicio. Si es memoria, ver el [runbook de memoria](alarma-memoria.md) |
| Errores de la base en catalog, carts, orders o admin (`connection refused`, `password authentication failed`) | La base se reinicia o está caída, o la clave cambió sin redesplegar | Mirar la base en el dashboard y en la consola de RDS. Si se rotó la clave, aplicar de nuevo para que se redespliegue (README, "Rotar una clave"). Los servicios se reconectan solos cuando la base vuelve |
| Errores de Redis en checkout | Redis caído o la clave cambió | Lo mismo, con ElastiCache y `redis_password_version` |
| 503 del ALB, y ui con 0 tareas corriendo o ninguna sana | ui no arranca, se cae en bucle (imagen que no baja, secreto que no se lee, OOM) o no pasa `/health` | Eventos de ui en ECS. Si no hay un despliegue reciente, forzar uno: `aws ecs update-service --cluster tero-<ambiente> --service ui --force-new-deployment` |

## Cómo probarla

**Solo el aviso, sin romper nada.** Pone la alarma en ALARM por un ratito, y en el próximo minuto, con métricas normales, vuelve sola a OK:

```bash
aws cloudwatch set-alarm-state --alarm-name tero-<ambiente>-alb-5xx \
  --state-value ALARM --state-reason "Prueba del runbook"
```

En menos de un minuto tiene que llegar "[ALARM] tero-<ambiente> tienda: 5xx (sin valor, ver el motivo)". Sin valor porque `set-alarm-state` no trae datos: el motivo es el texto de `--state-reason`. Trae igual el estado de los seis servicios con su SHA, los últimos errores (probablemente "Ninguna línea con level error en esa ventana") y los links. Después llega "[OK] tero-<ambiente> tienda: ...". La ejecución queda en los logs de la Lambda: `MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/tero-<ambiente>-alertas --since 10m --format short` (en Git Bash, sin `MSYS_NO_PATHCONV=1` el nombre del grupo llega como una ruta de Windows).

**De punta a punta, en Dev o Test, nunca en Prod.** Hay dos casos. El primero deja orders sin tareas y le pega a la tienda:

```bash
aws ecs update-service --cluster tero-dev --service orders --desired-count 0
URL="$(terraform output -raw ui_url)"
# Unos 25 requests por minuto durante 7 minutos (cada curl suma a los 2 s de espera): el ALB interno responde 503, y ui lo reenvía
for i in $(seq 1 180); do curl -s -o /dev/null "$URL/api/orders"; sleep 2; done
aws ecs update-service --cluster tero-dev --service orders --desired-count 1
```

A los 5 o 6 minutos la alarma pasa a ALARM y llega el aviso, con el valor real (cerca del 100 %), la línea "orders: 0 de 0 tareas corriendo" (orders quedó con 0 deseadas) y las líneas de ui con `/api/orders -> 503`. Es el mejor caso para mostrar qué suma la Lambda. Unos minutos después de volver orders, pasa a OK y llega el segundo aviso.

El segundo es la tienda entera caída: ui sin tareas. El ALB responde 503 sin target, que es justo lo que `RequestCount` no ve:

```bash
aws ecs update-service --cluster tero-dev --service ui --desired-count 0
URL="$(terraform output -raw ui_url)"
for i in $(seq 1 180); do curl -s -o /dev/null "$URL/"; sleep 2; done
aws ecs update-service --cluster tero-dev --service ui --desired-count 1
```

Tiene que pasar igual a ALARM. Después de volver ui, tarda un poco más en volver a OK: la tarea nueva tiene que arrancar y pasar los health checks.

**Probado en Dev el 2026-12-02**, con `40be34c`, el primer caso. De los 180 requests, los primeros 9 dieron 200, mientras se apagaba la tarea de orders, y los otros 171, 503. La alarma pasó a ALARM 6 minutos después de bajar orders, y la Lambda mandó "[ALARM] tero-dev tienda: 100 % de requests con 5xx (umbral 5 %)" en 3 segundos, con `contexto_faltante` vacío: leyó ECS y los logs sin que el lab le negara nada. Con orders de vuelta, la alarma volvió a OK en 5 minutos, y llegó "[OK] tero-dev tienda: 0 % de requests con 5xx (umbral 5 %)". Los mails estaban sin confirmar: el aviso se vio en los logs de la Lambda, con su asunto y su `message_id`, y no en un buzón. El segundo caso, con ui en 0, no se probó.

## Al cerrar

- Confirmá que la alarma volvió a OK y que el panel de 5xx bajó a cero.
- Si hubo un rollback, abrí un issue con la causa, los logs y el SHA que falló, para arreglarlo antes de volver a desplegarlo.
