# Observabilidad de cada ambiente: dos alarmas con su runbook en docs/runbooks/, dos tópicos de
# SNS (alarmas, al que avisan las alarmas, y avisos, donde están los mails) y un dashboard de
# CloudWatch. Entre los dos tópicos está la Lambda de alertas (alertas.tf), que convierte cada
# cambio de estado en un aviso con contexto.
#
# Todas las métricas son las que AWS publica gratis (AWS/ApplicationELB, AWS/ECS, AWS/RDS,
# AWS/ElastiCache, AWS/Lambda y AWS/SNS): no hace falta Container Insights. Los errores de la
# aplicación salen de los logs JSON de cada servicio (#24), con Logs Insights.

locals {
  service_names = keys(local.app_services)
}

# ── Aviso ─────────────────────────────────────────────────────────────────
#
# alarmas -> Lambda de alertas -> avisos -> mails. Son dos tópicos para que no haya un loop: la
# Lambda escucha en uno y publica en el otro. Si la Lambda falla, el evento llega crudo a avisos
# (on_failure), y dos alarmas de respaldo avisan directo a avisos (alertas.tf).
#
# Ninguno de los dos se cifra con KMS (ver el ADR 0005 y el ADR 0006): CloudWatch publica en los
# dos (las alarmas en alarmas, y las de respaldo en avisos), y no puede publicar en un tópico
# cifrado con la clave que maneja AWS (aws/sns). Haría falta una CMK propia, con su costo y una
# política de clave que le permita usarla a CloudWatch.

# Las alarmas avisan acá, al dispararse y al volver a OK. Su único suscriptor es la Lambda de
# alertas. Lleva solo los mensajes de CloudWatch: qué alarma cambió de estado, sin datos de la
# aplicación ni de los usuarios.
resource "aws_sns_topic" "alarms" {
  name = "${local.name}-alarmas"
}

# Lo que lee la gente: el aviso con contexto que arma la Lambda y, si la Lambda falla, el evento
# crudo y las alarmas de respaldo. Lleva extractos de los logs de los servicios (el método, el
# path sin ids de clientes, el status y el error), y va solo a los mails del equipo.
resource "aws_sns_topic" "avisos" {
  name = "${local.name}-avisos"
}

# Cada mail recibe un pedido de confirmación de AWS, y recién después llegan los avisos. Los
# mails no se versionan: van en infra/alarmas.auto.tfvars, que git ignora y Terraform carga solo
# en cada plan y apply (ver el README). Un apply sin ese archivo borra las suscripciones.
# Están en avisos, y no en alarmas: así llega un solo mail por cambio de estado, el aviso con
# contexto (o el crudo, si la Lambda falla). Pasaron de alarmas a avisos con el #29, y eso
# reemplazó cada suscripción: cada mail confirma de nuevo, una vez por ambiente.
resource "aws_sns_topic_subscription" "email" {
  for_each = toset(var.alarm_emails)

  topic_arn = aws_sns_topic.avisos.arn
  protocol  = "email"
  endpoint  = each.value
}

# ── Alarma 1: errores 5xx de la tienda ────────────────────────────────────
#
# Lo que ve el cliente: el porcentaje de requests al ALB público (la tienda en el 80 y admin en el
# 8081: las métricas van por LoadBalancer) que terminan en 5xx, sumando los que devuelve un
# servicio (Target) y los que devuelve el propio ALB (por ejemplo, un 503 porque no hay tareas
# sanas). Se dispara si pasa el umbral en 3 de los últimos 5 minutos, y solo con al menos
# alarm_min_requests requests en el minuto: con poco tráfico, un solo error sería el 100 %.
#
# RequestCount cuenta solo los requests en los que el ALB pudo elegir un target. Con un target
# group vacío (ui en 0 tareas, o tareas que nunca llegan a RUNNING), el ALB responde 503 por su
# cuenta y RequestCount queda sin dato: por eso el total suma también HTTPCode_ELB_503_Count.
# Así, la tienda entera caída da 100 %. Runbook: docs/runbooks/alarma-5xx.md

locals {
  runbooks_url = "https://github.com/ignaciocomp/tero-devops/blob/main/docs/runbooks"
  # Requests por minuto, contando los 503 que el ALB responde sin target.
  total_requests = "(FILL(requests, 0) + FILL(alb503, 0))"
}

resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name        = "${local.name}-alb-5xx"
  alarm_description = "Más del ${var.alarm_5xx_percent} % de los requests al ALB público terminan en 5xx. Runbook: ${local.runbooks_url}/alarma-5xx.md"

  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarm_5xx_percent
  evaluation_periods  = 5
  datapoints_to_alarm = 3
  # Sin datos (sin tráfico) no es una falla.
  treat_missing_data = "notBreaching"

  metric_query {
    id          = "porcentaje"
    label       = "Requests con 5xx (%)"
    return_data = true
    expression  = "IF(${local.total_requests} >= ${var.alarm_min_requests}, 100 * (FILL(target5xx, 0) + FILL(alb5xx, 0)) / ${local.total_requests}, 0)"
  }

  metric_query {
    id = "alb503"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_503_Count"
      dimensions  = { LoadBalancer = aws_lb.this.arn_suffix }
      period      = 60
      stat        = "Sum"
    }
  }

  metric_query {
    id = "requests"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      dimensions  = { LoadBalancer = aws_lb.this.arn_suffix }
      period      = 60
      stat        = "Sum"
    }
  }

  metric_query {
    id = "target5xx"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = { LoadBalancer = aws_lb.this.arn_suffix }
      period      = 60
      stat        = "Sum"
    }
  }

  metric_query {
    id = "alb5xx"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      dimensions  = { LoadBalancer = aws_lb.this.arn_suffix }
      period      = 60
      stat        = "Sum"
    }
  }

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  # Después de la suscripción de la Lambda: si no, el primer cambio de estado (de
  # INSUFFICIENT_DATA a OK) se publica en el tópico sin nadie que lo reciba, y salta
  # alarmas-sin-entregar. Pasó en Dev, con el primer apply de las alarmas y la Lambda
  # (corrida 46466863506 del CD).
  depends_on = [aws_sns_topic_subscription.alertas]
}

# ── Alarma 2: memoria de cada servicio ────────────────────────────────────
#
# Una por servicio: el máximo de memoria de sus tareas, sobre lo reservado en la task definition.
# Si llega al 100 %, ECS mata la tarea (OutOfMemory) y la reemplaza: la alarma avisa antes. Se
# dispara si pasa el umbral en 3 períodos seguidos de 1 minuto. Runbook:
# docs/runbooks/alarma-memoria.md

resource "aws_cloudwatch_metric_alarm" "memory" {
  for_each = toset(local.service_names)

  alarm_name        = "${local.name}-${each.key}-memoria"
  alarm_description = "${each.key} usa más del ${var.alarm_memory_percent} % de la memoria reservada. Runbook: ${local.runbooks_url}/alarma-memoria.md"

  namespace   = "AWS/ECS"
  metric_name = "MemoryUtilization"
  dimensions = {
    ClusterName = aws_ecs_cluster.this.name
    ServiceName = module.service[each.key].service_name
  }
  statistic = "Maximum"
  period    = 60

  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarm_memory_percent
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  # Sin datos, el servicio no tiene tareas corriendo: eso lo ve la alarma de 5xx (el 503 del ALB
  # si es ui, o el que ui reenvía si es un backend), no esta.
  treat_missing_data = "notBreaching"

  alarm_actions = [aws_sns_topic.alarms.arn]
  ok_actions    = [aws_sns_topic.alarms.arn]

  # Por lo mismo que la de 5xx: el primer cambio de estado tiene que llegarle a la Lambda.
  depends_on = [aws_sns_topic_subscription.alertas]
}

# ── Dashboard ─────────────────────────────────────────────────────────────
#
# Qué mirar y en qué orden está en el README de infra ("Observabilidad").

locals {
  # Lo usan el output dashboard_url y la Lambda de alertas, que lo pone en cada aviso.
  dashboard_url = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${local.name}"
  region_props  = { region = var.region }

  dashboard_widgets = concat(
    [
      {
        type = "text", x = 0, y = 0, width = 24, height = 2
        properties = {
          markdown = "## Tero (${var.environment})\nArriba, el estado de las alarmas, con las dos de respaldo de la Lambda de alertas. Después, por filas: lo que ve el cliente (ALB público), cada servicio, la base y Redis, los errores de los logs y la Lambda de alertas. En el Learner Lab, al final, los llamados entre servicios (ALB interno). [Runbooks](${local.runbooks_url})"
        }
      },
      {
        type = "alarm", x = 0, y = 2, width = 24, height = 3
        properties = {
          title = "Alarmas"
          alarms = concat(
            [aws_cloudwatch_metric_alarm.alb_5xx.arn],
            [for a in aws_cloudwatch_metric_alarm.memory : a.arn],
            [aws_cloudwatch_metric_alarm.alertas_errores.arn, aws_cloudwatch_metric_alarm.alarmas_sin_entregar.arn],
          )
        }
      },
      # Fila 1: la tienda, en el ALB público.
      {
        type = "metric", x = 0, y = 5, width = 8, height = 6
        properties = merge(local.region_props, {
          title   = "Requests por minuto"
          view    = "timeSeries"
          stat    = "Sum"
          period  = 60
          metrics = [["AWS/ApplicationELB", "RequestCount", "LoadBalancer", aws_lb.this.arn_suffix, { label = "Requests" }]]
        })
      },
      {
        type = "metric", x = 8, y = 5, width = 8, height = 6
        properties = merge(local.region_props, {
          title  = "Errores 5xx por minuto"
          view   = "timeSeries"
          stat   = "Sum"
          period = 60
          metrics = [
            ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", aws_lb.this.arn_suffix, { label = "De los servicios" }],
            ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", aws_lb.this.arn_suffix, { label = "Del ALB (sin tareas sanas, timeouts)" }],
          ]
        })
      },
      {
        type = "metric", x = 16, y = 5, width = 8, height = 6
        properties = merge(local.region_props, {
          title  = "Latencia de la tienda (segundos)"
          view   = "timeSeries"
          period = 60
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", aws_lb.this.arn_suffix, { stat = "p50", label = "p50" }],
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", aws_lb.this.arn_suffix, { stat = "p95", label = "p95" }],
          ]
        })
      },
      # Fila 2: cada servicio en ECS.
      {
        type = "metric", x = 0, y = 11, width = 12, height = 6
        properties = merge(local.region_props, {
          title   = "CPU por servicio (%)"
          view    = "timeSeries"
          stat    = "Average"
          period  = 60
          metrics = [for s in local.service_names : ["AWS/ECS", "CPUUtilization", "ClusterName", aws_ecs_cluster.this.name, "ServiceName", module.service[s].service_name, { label = s }]]
        })
      },
      {
        type = "metric", x = 12, y = 11, width = 12, height = 6
        properties = merge(local.region_props, {
          title   = "Memoria por servicio (%, máximo de sus tareas)"
          view    = "timeSeries"
          stat    = "Maximum"
          period  = 60
          metrics = [for s in local.service_names : ["AWS/ECS", "MemoryUtilization", "ClusterName", aws_ecs_cluster.this.name, "ServiceName", module.service[s].service_name, { label = s }]]
          annotations = {
            horizontal = [{ label = "Alarma", value = var.alarm_memory_percent }]
          }
        })
      },
      # Fila 3: los datos.
      {
        type = "metric", x = 0, y = 17, width = 8, height = 6
        properties = merge(local.region_props, {
          title  = "PostgreSQL: CPU (%) y conexiones"
          view   = "timeSeries"
          period = 60
          metrics = [
            ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", module.data.db_identifier, { stat = "Average", label = "CPU" }],
            ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", module.data.db_identifier, { stat = "Maximum", label = "Conexiones", yAxis = "right" }],
          ]
        })
      },
      {
        type = "metric", x = 8, y = 17, width = 8, height = 6
        properties = merge(local.region_props, {
          title  = "PostgreSQL: espacio libre (bytes)"
          view   = "timeSeries"
          stat   = "Minimum"
          period = 300
          metrics = [
            ["AWS/RDS", "FreeStorageSpace", "DBInstanceIdentifier", module.data.db_identifier, { label = "Espacio libre" }],
          ]
        })
      },
      {
        type = "metric", x = 16, y = 17, width = 8, height = 6
        properties = merge(local.region_props, {
          title  = "Redis: CPU (%) y conexiones"
          view   = "timeSeries"
          period = 60
          metrics = [
            ["AWS/ElastiCache", "EngineCPUUtilization", "CacheClusterId", module.data.redis_cluster_id, { stat = "Average", label = "CPU" }],
            ["AWS/ElastiCache", "CurrConnections", "CacheClusterId", module.data.redis_cluster_id, { stat = "Maximum", label = "Conexiones", yAxis = "right" }],
          ]
        })
      },
      # Fila 4: errores de la aplicación, de los logs JSON (#24).
      {
        type = "log", x = 0, y = 23, width = 12, height = 6
        properties = merge(local.region_props, {
          title = "Requests con 5xx por servicio (logs)"
          view  = "timeSeries"
          query = "${join(" | ", [for s in local.service_names : "SOURCE '${module.service[s].log_group_name}'"])} | filter msg = 'request' and status >= 500 | stats count(*) as errores by bin(1m), service"
        })
      },
      {
        type = "log", x = 12, y = 23, width = 12, height = 6
        properties = merge(local.region_props, {
          title = "Últimos errores (logs)"
          view  = "table"
          query = "${join(" | ", [for s in local.service_names : "SOURCE '${module.service[s].log_group_name}'"])} | filter level = 'error' | fields @timestamp, service, msg, path, status, error | sort @timestamp desc | limit 50"
        })
      },
      # Fila 5: la Lambda de alertas (alertas.tf). A la izquierda, si corre y si falla. A la
      # derecha, si el tópico de las alarmas le entrega lo que recibe: lo que mira la alarma
      # alarmas-sin-entregar.
      {
        type = "metric", x = 0, y = 29, width = 12, height = 6
        properties = merge(local.region_props, {
          title  = "Lambda de alertas: invocaciones, errores y duración"
          view   = "timeSeries"
          period = 60
          metrics = [
            ["AWS/Lambda", "Invocations", "FunctionName", aws_lambda_function.alertas.function_name, { stat = "Sum", label = "Invocaciones" }],
            ["AWS/Lambda", "Errors", "FunctionName", aws_lambda_function.alertas.function_name, { stat = "Sum", label = "Errores" }],
            ["AWS/Lambda", "Duration", "FunctionName", aws_lambda_function.alertas.function_name, { stat = "Maximum", label = "Duración máxima (ms)", yAxis = "right" }],
          ]
        })
      },
      {
        type = "metric", x = 12, y = 29, width = 12, height = 6
        properties = merge(local.region_props, {
          title  = "Tópico de alarmas: publicados, entregados a la Lambda y fallidos"
          view   = "timeSeries"
          stat   = "Sum"
          period = 300
          metrics = [
            ["AWS/SNS", "NumberOfMessagesPublished", "TopicName", aws_sns_topic.alarms.name, { label = "Publicados" }],
            ["AWS/SNS", "NumberOfNotificationsDelivered", "TopicName", aws_sns_topic.alarms.name, { label = "Entregados" }],
            ["AWS/SNS", "NumberOfNotificationsFailed", "TopicName", aws_sns_topic.alarms.name, { label = "Fallidos" }],
          ]
        })
      },
    ],
    # Con el ALB interno (Learner Lab), una fila más: los llamados entre servicios.
    [
      for lb in aws_lb.internal : {
        type = "metric", x = 0, y = 35, width = 24, height = 6
        properties = merge(local.region_props, {
          title  = "Llamados entre servicios (ALB interno): requests y 5xx por minuto"
          view   = "timeSeries"
          stat   = "Sum"
          period = 60
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", lb.arn_suffix, { label = "Requests" }],
            ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", lb.arn_suffix, { label = "5xx de los servicios", yAxis = "right" }],
            ["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count", "LoadBalancer", lb.arn_suffix, { label = "5xx del ALB", yAxis = "right" }],
          ]
        })
      }
    ],
  )
}

resource "aws_cloudwatch_dashboard" "this" {
  dashboard_name = local.name
  dashboard_body = jsonencode({ widgets = local.dashboard_widgets })
}
