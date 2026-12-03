# ADR 0009: Observabilidad con logs JSON, métricas gratuitas, dos alarmas de la aplicación y runbooks

- **Estado:** aceptada
- **Fecha:** 2026-11-29
- **Relacionada con:** el issue #32 (ADRs que faltan), el #24 (logs en CloudWatch, PRs #42 y #43), el #27 (dashboard) y el #28 (alarmas), los dos en el PR #46. La Lambda que arma el aviso de cada alarma tiene su propio ADR, el [0006](0006-lambda-de-alertas.md).

## Contexto

- La letra pide logs centralizados, un dashboard y al menos dos alertas, cada una con su condición y su procedimiento de respuesta. En la defensa, el auditor puede traer una alerta disparada, o un pipeline que falló, para diagnosticarla en 8 minutos.
- Son seis servicios en tres lenguajes (TypeScript sobre Node.js en ui, checkout y admin; Go en catalog y orders; Python en carts), y cada uno escribía sus logs en texto, con su propio formato.
- El crédito del lab es chico (ADR 0005): cada métrica o servicio que se cobre aparte compite con mantener los ambientes prendidos.
- Con una sola tarea por servicio (Dev y Test), un servicio caído es la tienda devolviendo errores, no una tarea menos.

## Decisión

### Logs

- **Los seis servicios escriben una línea JSON por evento**, con los mismos campos: `time`, `level` (`info`, `warn` o `error`), `service` y `msg`, y en los requests `method`, `path`, `status` y `duration_ms` (README, "Logs"). No se registran la query string, la IP, el user agent ni los cuerpos, ni ningún secreto. Los paths sí, con el id del cliente en carts y checkout.
- **ECS los manda a CloudWatch Logs**, un grupo por servicio: `/tero/<ambiente>/<servicio>`. Se guardan 7 días en Dev y Test, y 30 en Prod.
- **Se consultan con Logs Insights**, que entiende el JSON sin configuración: filtrar por `level`, `service` o `path` es una línea.

### Métricas y dashboard

- **Solo las métricas que AWS publica sin costo**: `AWS/ApplicationELB`, `AWS/ECS`, `AWS/RDS` y `AWS/ElastiCache`, y desde el #56, `AWS/Lambda` y `AWS/SNS`. Container Insights queda apagado, porque se cobra por métrica y lo que necesitamos ya viene gratis.
- **Un dashboard por ambiente**, ordenado como se diagnostica: arriba el estado de las alarmas, y después, por filas, lo que ve el cliente (el ALB público), cada servicio, la base y Redis, y los errores de los logs. Después, desde el #56, la Lambda de alertas y el tópico de las alarmas. En el lab, al final, los llamados entre servicios por el ALB interno.

### Alarmas

Dos alarmas de la aplicación, cada una con su runbook en `docs/runbooks/` y el link en la descripción, que llega en el aviso. Desde el #56 hay dos más, de respaldo de la Lambda de alertas: están en el ADR 0006.

| Alarma | Se dispara si | Por qué así |
|---|---|---|
| `tero-<ambiente>-alb-5xx` | Más del 5 % de los requests al ALB público terminan en 5xx, en 3 de los últimos 5 minutos, con al menos 20 requests por minuto | Es lo que ve el cliente. Arriba de la división van los 5xx de los servicios y los del ALB. Abajo, el total de requests, al que se suman los 503 que el ALB devuelve sin target: así también se dispara con la tienda entera caída. El mínimo de requests evita que un error suelto sea el 100 % |
| `tero-<ambiente>-<servicio>-memoria` | La memoria de un servicio pasa el 85 % en 3 minutos seguidos | Es el aviso previo a que ECS mate la tarea por `OutOfMemoryError` |

- **Sin datos, no se disparan** (`notBreaching`). Un servicio sin tareas no tiene datos de memoria. Lo ve la alarma de 5xx si ese servicio está en el camino de los requests y hay al menos 20 por minuto.
- **Los umbrales son variables** (`alarm_5xx_percent`, `alarm_min_requests` y `alarm_memory_percent`), validadas, y se cambian por PR.

### Avisos

- **Las alarmas avisan por SNS**, al dispararse y al volver a OK.
- **Los mails no se versionan**, porque el repo es público: desde una máquina van en `infra/alarmas.auto.tfvars`, que git ignora, y en el CD, en el secret `ALARM_EMAILS` (ADR 0007).
- **Desde el #56**, entre las alarmas y los mails está la Lambda de alertas, que suma al aviso el SHA desplegado, el estado de ECS y los últimos errores de los logs (ADR 0006).

## Alternativas consideradas

- **Container Insights.** Trae métricas por tarea y por contenedor, pero se cobra por métrica. Para dos alarmas y un dashboard, alcanza con las de `AWS/ECS`.
- **Prometheus y Grafana, o un servicio externo** (Datadog, Grafana Cloud). Más potentes, pero suman infraestructura o una cuenta más, y el lab no deja crear todo lo que necesitan. CloudWatch ya está en la cuenta y no pide nada.
- **Una alarma por servicio para los 5xx.** Daría más detalle, pero seis alarmas que suenan juntas cuando se cae la base no ayudan a diagnosticar. La de 5xx dice que el cliente tiene un problema, y el dashboard y los logs dicen dónde.
- **Alarmas sobre la CPU.** Con 256 de CPU por tarea y poco tráfico, la CPU no anticipa ninguna falla que hayamos visto. La memoria sí: es lo que hace que ECS mate una tarea.
- **Seguir con los logs en texto.** Cada servicio tenía su formato, y buscar los errores de los seis a la vez pedía una expresión distinta por servicio.

## Consecuencias

### A favor

- Un error se busca igual en los seis servicios, con una consulta de Logs Insights.
- Las alarmas y el dashboard no suman costo aparte, más allá de lo que cobra CloudWatch por alarma.
- Cada alarma trae su runbook. El aviso dice qué mirar primero, y el dashboard está ordenado en ese mismo orden.

### En contra, o a tener en cuenta

- **Un ciclo de OOM rápido puede no disparar la alarma de memoria:** si ECS mata la tarea antes de los 3 minutos, el pico no llega a sostenerse. Lo ve la alarma de 5xx si ese servicio está en el camino de los requests y hay al menos 20 por minuto. Las tareas detenidas llegan solo en los avisos de memoria: el hueco lo tapa la fase 2 del ADR 0006, que está pendiente.
- **Los mails hay que confirmarlos cada vez que se recrea Test o Prod**, porque el tópico es otro. Hasta que alguien confirma, las alarmas de ese ambiente no avisan. Antes de la defensa hay que confirmar la de Prod.
- **Los mails aparecen en el plan**, porque son la clave de cada suscripción. En el CD, cuyo log es público, se enmascaran uno por uno (ADR 0007).
- **Con poco tráfico, la alarma de 5xx no se dispara**, por el mínimo de 20 requests por minuto. En Dev, para probarla, hay que generar tráfico (runbook de 5xx).
- **Los `/metrics` de los servicios siguen sin recolectarse.** catalog y orders (con `go-gin-prometheus`) y carts (con `prometheus-fastapi-instrumentator`) exponen métricas de Prometheus: es lo que señala la última observación del auditor. Nada las lee: el dashboard y las alarmas usan las métricas que publica AWS. Recolectarlas pide un colector: el agente de CloudWatch como un servicio más del cluster, que encuentra las tareas con la API de ECS, o un sidecar en cada tarea, con ese agente o con ADOT. Cualquiera de los dos suma CPU y memoria, y las métricas propias se cobran aparte. Queda como mejora, y es lo primero si hace falta ver algo por endpoint que el ALB no muestra.
- **El dashboard y las alarmas se aplicaron con las primeras corridas del CD**, el 2026-11-30 (ADR 0007, "Primeras corridas"): en Dev, que se había levantado antes del #46, con la primera, y en Test y Prod, que se crearon de cero, con la primera completa. El 2026-12-02, en Dev, se probaron las dos con datos reales (#28): la de memoria, con el umbral bajado a 1 %, y la de 5xx de punta a punta, con orders en 0. Las dos pasaron a ALARM, volvieron a OK y la Lambda mandó sus avisos, con el valor real ("Cómo probarla" de los runbooks de [5xx](../runbooks/alarma-5xx.md#cómo-probarla) y de [memoria](../runbooks/alarma-memoria.md#cómo-probarla)). Los mails estaban sin confirmar, así que los avisos se vieron en los logs de la Lambda. Lo pendiente de la Lambda de alertas está en el ADR 0006.
