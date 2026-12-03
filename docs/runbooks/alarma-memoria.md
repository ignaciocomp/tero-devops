# Runbook: alarmas `tero-<ambiente>-<servicio>-memoria`

## Qué mide y cuándo se dispara

Hay una alarma por servicio: ui, catalog, carts, orders, checkout y admin. Cada una mide el máximo de `MemoryUtilization` (AWS/ECS) entre las tareas del servicio, como porcentaje de la memoria reservada en su task definition (`memory` en `services` del `.tfvars`).

- Se dispara si pasa el 85 % (`alarm_memory_percent`) en **3 minutos seguidos**.
- Sin datos no se dispara: un servicio sin tareas lo detecta la [alarma de 5xx](alarma-5xx.md).
- Si la tarea llega al 100 % en menos de 3 minutos sobre el umbral, ECS la mata antes de que la alarma se dispare. Es uno de los dos huecos que encontró la revisión del #46: un ciclo de OOM rápido no avisa. Lo taparía la fase 2 de la Lambda de alertas ([ADR 0006](../adr/0006-lambda-de-alertas.md)).
- Avisa al dispararse y al volver a OK. El aviso lo arma la Lambda de alertas y llega a los mails del tópico `tero-<ambiente>-avisos`. Trae el valor, el estado del servicio en ECS con su SHA y su último despliegue, las tareas que ECS detuvo en los últimos 15 minutos (con `OutOfMemoryError` si alguna llegó al límite), los últimos errores del servicio y los links a este runbook, al dashboard y a Logs Insights. Si la Lambda falla, llega el mensaje crudo: ver el [runbook de la Lambda](alarma-lambda-alertas.md).
- **Ojo con el OK sin valor.** Sin tarea no hay dato, y sin dato la alarma vuelve a OK: un "[OK] ... memoria (sin valor, ver el motivo)" puede ser la tarea que ECS acaba de matar. Por eso el aviso de OK trae también ECS y las tareas detenidas.

Está definida en `infra/observability.tf`.

## Impacto

Todavía ninguno: es un aviso previo. Si la memoria llega al 100 %, ECS mata la tarea (`OutOfMemoryError`) y arranca otra. Mientras tanto:

- **Con una sola tarea** (Dev y Test), el servicio queda caído uno o dos minutos, entre que Fargate arranca la tarea nueva y pasa los health checks, y la tienda devuelve 5xx.
- **Con dos** (Prod), atiende la otra.

Si vuelve a pasar en cada tarea nueva, el servicio entra en un ciclo de reinicios.

## Primeros 5 minutos

1. **Leé el aviso.** Ya trae hechos los primeros pasos:
   - **¿Empezó con un despliegue?** La línea del servicio dice la hora del último despliegue y el SHA que corre.
   - **¿ECS ya mató alguna tarea?** "Tarea detenida a las ...: OutOfMemoryError: Container killed due to memory usage (exit 137)" confirma que llegó al límite. Es el paso 3, ya hecho.
   - **Últimos errores:** los 5 más nuevos del servicio, de 15 minutos antes a 1 después del cambio.
   - Si algo no se pudo leer, lo dice en "Faltó contexto".
2. **Abrí el dashboard** (`terraform output dashboard_url`), panel "Memoria por servicio":
   - **¿Sube de a poco y no baja?** Es probable una pérdida de memoria (leak): con el tiempo va a llegar al 100 %.
   - **¿Saltó de golpe?** Puede ser un pico de tráfico (mirá "Requests por minuto") o un request puntual muy pesado.
   - **¿Empezó con un despliegue?** Compará `terraform output image_tag` con el último merge a `main`.
3. **¿ECS ya mató alguna tarea?** El aviso lo dice para los últimos 15 minutos. Para mirar más atrás (ECS muestra las tareas detenidas durante una hora):

   ```bash
   aws ecs list-tasks --cluster tero-<ambiente> --service-name <servicio> --desired-status STOPPED
   aws ecs describe-tasks --cluster tero-<ambiente> --tasks <arn> \
     --query 'tasks[0].{motivo:stoppedReason,contenedor:containers[0].reason}'
   ```

   `OutOfMemoryError: Container killed due to memory usage` confirma que llegó al límite.
4. **Mirá los logs del servicio** en Logs Insights (grupo `/tero/<ambiente>/<servicio>`), justo antes de la subida: requests muy lentos, errores repetidos o el mismo `path` muchas veces.

## Qué hacer

| Lo que ves | Qué hacer |
|---|---|
| Empezó con un despliegue | Volver al SHA anterior, con el runbook [Volver a una versión anterior](volver-a-una-version-anterior.md): plan, revisarlo y aplicar. Después, abrir un issue para buscar la causa |
| Sube de a poco, sin despliegue reciente (leak) | Ganar tiempo con tareas nuevas: `aws ecs update-service --cluster tero-<ambiente> --service <servicio> --force-new-deployment`. Abrir un issue para buscar la causa en el código |
| Pico de tráfico, o la reserva quedó chica | Subir `memory` (o `desired_count`) del servicio en `envs/<ambiente>.tfvars`, por PR, y aplicar. Las combinaciones válidas de Fargate son, por ejemplo, 256 de CPU con 512, 1024 o 2048 de memoria |

No conviene subir `alarm_memory_percent` para que deje de sonar: el límite de la tarea sigue siendo el mismo.

## Cómo probarla

**Solo el aviso, sin romper nada.** En el próximo minuto, con métricas normales, la alarma vuelve sola a OK:

```bash
aws cloudwatch set-alarm-state --alarm-name tero-<ambiente>-catalog-memoria \
  --state-value ALARM --state-reason "Prueba del runbook"
```

En menos de un minuto tiene que llegar "[ALARM] tero-<ambiente> catalog: memoria (sin valor, ver el motivo)". Sin valor porque `set-alarm-state` no trae datos: el motivo es el texto de `--state-reason`. Trae igual el SHA y el estado de catalog en ECS, las tareas detenidas ("Ninguna tarea detenida...", si no hubo), los errores de `/tero/<ambiente>/catalog` y los links. Después llega "[OK] tero-<ambiente> catalog: memoria al N % (umbral 85 %)", con el valor real. Es la demo del "Hecho cuando" del #29: la ejecución queda en los logs de la Lambda (`MSYS_NO_PATHCONV=1 aws logs tail /aws/lambda/tero-<ambiente>-alertas --since 10m --format short`, con `MSYS_NO_PATHCONV=1` para que Git Bash no convierta el nombre del grupo en una ruta de Windows), y la prueba del camino de respaldo está en el [runbook de la Lambda](alarma-lambda-alertas.md).

**Con la métrica real, en Dev o Test.** Se baja el umbral por debajo de lo que usan los servicios. Todas las alarmas de memoria pasan a ALARM en menos de dos minutos, porque CloudWatch evalúa con el umbral nuevo los minutos que ya tiene, y vuelven a OK igual de rápido al aplicar de nuevo con el valor normal. Los mails salen de `alarmas.auto.tfvars` (ver el README de `infra/`), así que el apply no toca las suscripciones:

```bash
terraform apply -var-file=envs/dev.tfvars -var="image_tag=<SHA desplegado>" -var="alarm_memory_percent=1"
# esperar el aviso de cada servicio
terraform apply -var-file=envs/dev.tfvars -var="image_tag=<SHA desplegado>"
```

Cada plan tiene que dar `Plan: 0 to add, 7 to change, 0 to destroy.` ([cómo interpretar un terraform plan](interpretar-terraform-plan.md)): las seis alarmas en `~`, con `threshold` y `alarm_description` nuevos, y el dashboard, porque el gráfico de memoria marca el umbral (`value = 85 -> 1`, y de vuelta). Cada aviso trae el valor real de su servicio, por encima del 1 %: los de ALARM, con el umbral de 1 %, y los de OK, que salen después del segundo apply, con el de 85 %.

**Probado en Dev el 2026-12-02**, con `40be34c`: las seis alarmas pasaron a ALARM entre 30 segundos y 2 minutos después del primer apply, y a OK entre 18 segundos y 2 minutos después del segundo. La Lambda mandó los doce avisos, con el valor real y sin contexto faltante, por ejemplo "[ALARM] tero-dev carts: memoria al 9,2 % (umbral 1 %)" y "[OK] tero-dev carts: memoria al 9,2 % (umbral 85 %)". Los mails estaban sin confirmar: los avisos se vieron en los logs de la Lambda, no en un buzón.

## Al cerrar

- Confirmá que la alarma volvió a OK y que la memoria se estabilizó por debajo del umbral.
- Si cambiaste la reserva de memoria, que quede en el `.tfvars` por PR y no solo aplicada a mano.
