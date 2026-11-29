# Lambda de alertas (issue #29, ADR 0006): convierte cada cambio de estado de una alarma en un aviso
# con lo que el mail de CloudWatch no trae: qué SHA corre y desde cuándo, cómo está cada servicio
# en ECS, qué tareas se detuvieron y los últimos errores de los logs, con los links para seguir.
# Escucha en el tópico de las alarmas y publica en el de avisos, donde están los mails
# (observability.tf). El código está en serverless/alertas/ y su rol, en iam.tf.
#
# Si la Lambda falla, la alarma no se pierde: Lambda reintenta una vez y manda el evento crudo a
# avisos (on_failure), y dos alarmas avisan directo a avisos, sin pasar por ella. Una mira los
# errores de la función, y la otra, los cambios de estado que no le llegaron.
# Runbook: docs/runbooks/alarma-lambda-alertas.md

locals {
  alertas_name = "${local.name}-alertas"
}

# El zip se arma en el plan, con el único archivo de la función, en infra/.build/ (git lo ignora).
# Con el modo de archivo fijo y el código en LF (.gitattributes), da el mismo hash en Windows y en
# Linux: un apply desde otra máquina no redespliega la función si el código no cambió. El apply
# de un plan guardado necesita ese zip, así que el plan y el apply van en la misma máquina.
data "archive_file" "alertas" {
  type             = "zip"
  source_file      = "${path.module}/../serverless/alertas/src/alertas.py"
  output_path      = "${path.module}/.build/alertas.zip"
  output_file_mode = "0644"
}

# Lo crea Terraform, antes que la función: si lo creara Lambda en la primera invocación, quedaría
# sin vencimiento y fuera del estado. Es el nombre por defecto, así el botón de logs de la consola
# de Lambda lo abre, y no se mezcla con /tero/<ambiente>/*, que los runbooks consultan con comodín.
# Mismo criterio de cifrado que los grupos de los servicios: falso positivo (ADR 0005).
# nosemgrep: terraform.aws.security.aws-cloudwatch-log-group-unencrypted.aws-cloudwatch-log-group-unencrypted
resource "aws_cloudwatch_log_group" "alertas" {
  name              = "/aws/lambda/${local.alertas_name}"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "alertas" {
  function_name = local.alertas_name
  description   = "Aviso con contexto de cada alarma de ${local.name} (ADR 0006)"
  role          = local.alertas_role_arn

  runtime          = "python3.13"
  architectures    = ["x86_64"]
  handler          = "alertas.handler"
  filename         = data.archive_file.alertas.output_path
  source_code_hash = data.archive_file.alertas.output_base64sha256

  # Lo normal es 1 o 2 segundos. Si AWS no contesta, cada llamada corta a los 9 s como mucho, y el
  # handler arranca una lectura de contexto solo si le quedan 19 s: así le queda el tiempo de
  # publicar. Si AWS contesta muy lento, la función puede llegar a estos 30 s, y ahí actúan el
  # reintento y on_failure. 256 MB y no 128, porque con 128 la CPU es la mínima y el arranque en
  # frío (importar boto3) tarda el doble.
  timeout     = 30
  memory_size = 256

  # -1 es sin concurrencia reservada, lo de siempre. 0 apaga la función: Lambda manda cada evento
  # nuevo directo a on_failure, sin reintentos, y los avisos llegan crudos. Lo maneja Terraform
  # para que el próximo apply no la vuelva a prender sin que nadie lo decida (ver el runbook).
  reserved_concurrent_executions = var.alertas_apagada ? 0 : -1

  # Sin vpc_config: la función solo llama a las APIs de AWS, y en Dev y Test no hay NAT.

  # Lambda cifra las variables de entorno en reposo con su clave de AWS (aws/lambda), y la regla pide
  # una CMK. No llevan secretos: son ARN, nombres y URLs. Falso positivo (ADR 0006).
  # nosemgrep: terraform.aws.security.aws-lambda-environment-unencrypted.aws-lambda-environment-unencrypted
  environment {
    variables = {
      ENVIRONMENT      = var.environment
      ALERTS_TOPIC_ARN = aws_sns_topic.avisos.arn
      CLUSTER_NAME     = aws_ecs_cluster.this.name
      SERVICES         = jsonencode({ for k, s in module.service : k => s.log_group_name })
      DASHBOARD_URL    = local.dashboard_url
      RUNBOOKS_URL     = local.runbooks_url
    }
  }

  depends_on = [aws_cloudwatch_log_group.alertas, aws_iam_role_policy.alertas]
}

# Si la función falla (no pudo publicar, un bug o un timeout), Lambda reintenta una vez, al minuto,
# y después manda el registro de la invocación, con la alarma original adentro, a avisos. Un evento
# que espera más de 15 minutos (por ejemplo, con throttling) también va ahí: un aviso con contexto
# que llega tan tarde ya no sirve. on_failure publica con el rol de la función.
resource "aws_lambda_function_event_invoke_config" "alertas" {
  function_name                = aws_lambda_function.alertas.function_name
  maximum_retry_attempts       = 1
  maximum_event_age_in_seconds = 900

  destination_config {
    on_failure {
      destination = aws_sns_topic.avisos.arn
    }
  }
}

# SNS puede invocar la función, y solo desde el tópico de las alarmas.
resource "aws_lambda_permission" "alertas_sns" {
  statement_id  = "AlarmasPorSNS"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.alertas.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.alarms.arn
}

# El único suscriptor del tópico de las alarmas. En la misma cuenta, no pide confirmación.
resource "aws_sns_topic_subscription" "alertas" {
  topic_arn = aws_sns_topic.alarms.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.alertas.arn

  depends_on = [aws_lambda_permission.alertas_sns]
}

# ── Respaldo: las dos avisan directo a avisos, sin pasar por la Lambda ──

# La función falló. La publica CloudWatch con sus propios permisos, así que llega aunque a la
# función le falte sns:Publish (y con él, también on_failure). 1 de los últimos 5 minutos: con el
# reintento de Lambda, al minuto, no va y vuelve de OK.
resource "aws_cloudwatch_metric_alarm" "alertas_errores" {
  alarm_name        = "${local.alertas_name}-errores"
  alarm_description = "La Lambda de alertas falló al armar o mandar un aviso. Runbook: ${local.runbooks_url}/alarma-lambda-alertas.md"

  namespace   = "AWS/Lambda"
  metric_name = "Errors"
  dimensions  = { FunctionName = aws_lambda_function.alertas.function_name }
  statistic   = "Sum"
  period      = 60

  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  evaluation_periods  = 5
  datapoints_to_alarm = 1
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.avisos.arn]
  ok_actions    = [aws_sns_topic.avisos.arn]
}

# Un cambio de estado que no le llegó a la Lambda. Puede pasar de dos maneras:
#
# - SNS no la pudo invocar, por ejemplo porque se borró el permiso. Es un error del cliente: SNS no
#   reintenta, descarta el mensaje y sube NumberOfNotificationsFailed.
# - El tópico se quedó sin la suscripción, porque alguien la dio de baja. Ahí no falla ninguna
#   entrega, porque no hay a quién entregar, así que la alarma compara además lo publicado con lo
#   entregado: con un solo suscriptor, cada mensaje publicado tiene que dar una entrega o una falla.
#
# Período de 5 minutos, para que una entrega que cae en el minuto siguiente al de su publicación no
# la dispare.
resource "aws_cloudwatch_metric_alarm" "alarmas_sin_entregar" {
  alarm_name        = "${local.name}-alarmas-sin-entregar"
  alarm_description = "Un cambio de estado de una alarma no le llegó a la Lambda de alertas. Runbook: ${local.runbooks_url}/alarma-lambda-alertas.md"

  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  evaluation_periods  = 1
  datapoints_to_alarm = 1
  treat_missing_data  = "notBreaching"

  metric_query {
    id          = "sin_entregar"
    label       = "Cambios de estado que no le llegaron a la Lambda"
    return_data = true
    expression  = "FILL(fallidas, 0) + IF(FILL(publicadas, 0) > FILL(entregadas, 0) + FILL(fallidas, 0), 1, 0)"
  }

  metric_query {
    id = "publicadas"
    metric {
      namespace   = "AWS/SNS"
      metric_name = "NumberOfMessagesPublished"
      dimensions  = { TopicName = aws_sns_topic.alarms.name }
      period      = 300
      stat        = "Sum"
    }
  }

  metric_query {
    id = "entregadas"
    metric {
      namespace   = "AWS/SNS"
      metric_name = "NumberOfNotificationsDelivered"
      dimensions  = { TopicName = aws_sns_topic.alarms.name }
      period      = 300
      stat        = "Sum"
    }
  }

  metric_query {
    id = "fallidas"
    metric {
      namespace   = "AWS/SNS"
      metric_name = "NumberOfNotificationsFailed"
      dimensions  = { TopicName = aws_sns_topic.alarms.name }
      period      = 300
      stat        = "Sum"
    }
  }

  alarm_actions = [aws_sns_topic.avisos.arn]
  ok_actions    = [aws_sns_topic.avisos.arn]
}
