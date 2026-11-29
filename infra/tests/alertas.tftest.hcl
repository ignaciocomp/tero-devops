# Pruebas de la Lambda de alertas (alertas.tf), sin AWS: los dos caminos de IAM, el cableado (los
# dos tópicos, la suscripción de la Lambda y su permiso, el destino de respaldo y las alarmas de
# respaldo), la función con su grupo de logs y el dashboard. Se corren junto con las otras:
#
#   terraform test -var-file=envs/dev.tfvars
#
# A diferencia de plan.tftest.hcl, acá los ARN tienen que tener valor ya en el plan, para poder
# compararlos: por eso override_during = plan, más los valores fijos de mock_resource y de
# override_resource. override_during solo no alcanza: el ARN queda sin calcular y la condición, sin
# evaluar. archive no se simula: arma el zip de verdad, así que la prueba falla si falta el código.
# random tampoco, como en las otras pruebas (los mocks no soportan los recursos efímeros).

mock_provider "aws" {
  override_during = plan

  override_data {
    target = module.network.data.aws_availability_zones.available
    values = { names = ["us-east-1a", "us-east-1b", "us-east-1c"] }
  }

  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  mock_data "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/LabRole" }
  }

  # Los ARN que las pruebas comparan. Un mock_resource le da el mismo ARN a todos los recursos de
  # ese tipo; los que tienen que ser distintos van abajo, con override_resource.
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/tero-alertas" }
  }

  mock_resource "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:us-east-1:123456789012:function:tero-alertas" }
  }

  mock_resource "aws_ecs_cluster" {
    defaults = { arn = "arn:aws:ecs:us-east-1:123456789012:cluster/tero-prueba" }
  }

  mock_resource "aws_ecs_service" {
    defaults = { arn = "arn:aws:ecs:us-east-1:123456789012:service/tero-prueba/servicio" }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-east-1:123456789012:log-group:/tero/prueba" }
  }

  mock_resource "aws_cloudwatch_metric_alarm" {
    defaults = { arn = "arn:aws:cloudwatch:us-east-1:123456789012:alarm:tero-prueba" }
  }
}

override_resource {
  target          = aws_sns_topic.alarms
  override_during = plan
  values = {
    arn  = "arn:aws:sns:us-east-1:123456789012:tero-alarmas"
    name = "tero-alarmas"
  }
}

override_resource {
  target          = aws_sns_topic.avisos
  override_during = plan
  values = {
    arn  = "arn:aws:sns:us-east-1:123456789012:tero-avisos"
    name = "tero-avisos"
  }
}

override_resource {
  target          = aws_cloudwatch_metric_alarm.alertas_errores
  override_during = plan
  values          = { arn = "arn:aws:cloudwatch:us-east-1:123456789012:alarm:tero-alertas-errores" }
}

override_resource {
  target          = aws_cloudwatch_metric_alarm.alarmas_sin_entregar
  override_during = plan
  values          = { arn = "arn:aws:cloudwatch:us-east-1:123456789012:alarm:tero-alarmas-sin-entregar" }
}

variables {
  image_tag    = "0123456789abcdef0123456789abcdef01234567"
  alarm_emails = ["guardia@example.com"]
}

run "en_el_lab_la_lambda_usa_el_labrole" {
  command = plan

  variables {
    lab_role_name = "LabRole"
  }

  assert {
    condition     = aws_lambda_function.alertas.role == "arn:aws:iam::123456789012:role/LabRole"
    error_message = "En el lab, la Lambda usa LabRole."
  }

  assert {
    condition     = length(aws_iam_role.alertas) == 0 && length(aws_iam_role_policy.alertas) == 0
    error_message = "En el lab no se crea ningún rol ni política para la Lambda: iam:CreateRole está denegado."
  }
}

run "en_cuenta_propia_la_lambda_tiene_un_rol_minimo" {
  command = plan

  variables {
    lab_role_name = null
  }

  assert {
    condition     = length(aws_iam_role.alertas) == 1 && aws_lambda_function.alertas.role == aws_iam_role.alertas[0].arn
    error_message = "En cuenta propia, Terraform crea el rol de la Lambda y la función lo usa."
  }

  assert {
    condition = alltrue([
      for p in data.aws_iam_policy_document.lambda_trust.statement[0].principals :
      p.type == "Service" && p.identifiers == toset(["lambda.amazonaws.com"])
    ])
    error_message = "El rol de la Lambda solo lo puede asumir el servicio de Lambda."
  }

  assert {
    condition = toset(flatten([for s in data.aws_iam_policy_document.alertas.statement : s.actions])) == toset([
      "logs:CreateLogStream", "logs:PutLogEvents", "logs:FilterLogEvents",
      "ecs:DescribeServices", "ecs:ListTasks", "ecs:DescribeTasks", "ecs:DescribeTaskDefinition",
      "sns:Publish",
    ])
    error_message = "El rol de la Lambda solo escribe sus logs, lee los de los servicios, mira los servicios y sus tareas en ECS y publica avisos."
  }

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.alertas.statement :
      s.resources == toset([aws_sns_topic.avisos.arn]) if contains(s.actions, "sns:Publish")
    ])
    error_message = "La Lambda publica solo en el tópico de avisos: nunca en el de las alarmas, que es el que lee."
  }

  # Los mocks les dan el mismo ARN a los seis grupos y a los seis servicios: se comprueba que no
  # haya comodines y que cada recurso sea de un servicio, no que estén los seis.
  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.alertas.statement :
      !contains(s.resources, "*") && alltrue([
        for r in s.resources : contains(flatten([for m in module.service : [m.log_group_arn, "${m.log_group_arn}:*"]]), r)
      ]) if contains(s.actions, "logs:FilterLogEvents")
    ])
    error_message = "La Lambda lee solo los logs de los servicios, sin comodines."
  }

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.alertas.statement :
      !contains(s.resources, "*") && alltrue([for r in s.resources : contains([for m in module.service : m.service_arn], r)]) if contains(s.actions, "ecs:DescribeServices")
    ])
    error_message = "La Lambda mira solo los servicios de su ambiente, sin comodines."
  }

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.alertas.statement :
      one(s.condition).variable == "ecs:cluster" && one(s.condition).values == tolist(["arn:aws:ecs:us-east-1:123456789012:cluster/tero-prueba"]) if contains(s.actions, "ecs:ListTasks")
    ])
    error_message = "ecs:ListTasks no admite permisos por recurso: tiene que quedar limitado al cluster del ambiente con una condición."
  }

  assert {
    condition = alltrue([
      for s in data.aws_iam_policy_document.alertas.statement :
      s.resources == toset(["arn:aws:ecs:us-east-1:123456789012:task/tero-prueba/*"]) if contains(s.actions, "ecs:DescribeTasks")
    ])
    error_message = "ecs:DescribeTasks queda limitado a las tareas del cluster del ambiente."
  }
}

run "los_avisos_no_arman_un_loop" {
  command = plan

  assert {
    condition     = aws_sns_topic_subscription.alertas.topic_arn == aws_sns_topic.alarms.arn && aws_sns_topic_subscription.alertas.protocol == "lambda"
    error_message = "La Lambda escucha en el tópico de las alarmas."
  }

  assert {
    condition     = aws_sns_topic_subscription.alertas.endpoint == aws_lambda_function.alertas.arn
    error_message = "La suscripción del tópico de las alarmas apunta a esta función."
  }

  assert {
    condition = (
      aws_lambda_permission.alertas_sns.principal == "sns.amazonaws.com" &&
      aws_lambda_permission.alertas_sns.action == "lambda:InvokeFunction" &&
      aws_lambda_permission.alertas_sns.source_arn == aws_sns_topic.alarms.arn
    )
    error_message = "SNS puede invocar la función solo desde el tópico de las alarmas: sin ese permiso, SNS descarta cada cambio de estado."
  }

  assert {
    condition     = aws_lambda_function.alertas.environment[0].variables.ALERTS_TOPIC_ARN == aws_sns_topic.avisos.arn && aws_sns_topic.avisos.arn != aws_sns_topic.alarms.arn
    error_message = "La Lambda publica en avisos, que no es el tópico en el que escucha."
  }

  assert {
    condition     = length(aws_sns_topic_subscription.email) == 1 && alltrue([for s in aws_sns_topic_subscription.email : s.topic_arn == aws_sns_topic.avisos.arn])
    error_message = "Los mails están en avisos: reciben el aviso con contexto, y no el mensaje crudo de la alarma."
  }

  assert {
    condition = alltrue([
      for a in concat([aws_cloudwatch_metric_alarm.alb_5xx], values(aws_cloudwatch_metric_alarm.memory)) :
      a.alarm_actions == toset([aws_sns_topic.alarms.arn]) && a.ok_actions == toset([aws_sns_topic.alarms.arn])
    ])
    error_message = "Las alarmas de los servicios avisan solo al tópico de las alarmas, que lee la Lambda."
  }

  assert {
    condition = alltrue([
      for a in [aws_cloudwatch_metric_alarm.alertas_errores, aws_cloudwatch_metric_alarm.alarmas_sin_entregar] :
      a.alarm_actions == toset([aws_sns_topic.avisos.arn]) && a.ok_actions == toset([aws_sns_topic.avisos.arn])
    ])
    error_message = "Las alarmas de respaldo avisan directo a avisos, al dispararse y al volver a OK: si la Lambda falla, no pueden depender de ella."
  }
}

run "si_la_lambda_falla_el_evento_llega_igual" {
  command = plan

  assert {
    condition     = aws_lambda_function_event_invoke_config.alertas.destination_config[0].on_failure[0].destination == aws_sns_topic.avisos.arn
    error_message = "Si la Lambda falla, el evento crudo va a avisos (on_failure)."
  }

  assert {
    condition     = aws_lambda_function_event_invoke_config.alertas.maximum_retry_attempts == 1 && aws_lambda_function_event_invoke_config.alertas.maximum_event_age_in_seconds == 900
    error_message = "Un reintento y, como mucho, 15 minutos de espera antes del respaldo."
  }

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.alertas_errores.dimensions.FunctionName == aws_lambda_function.alertas.function_name &&
      aws_cloudwatch_metric_alarm.alertas_errores.metric_name == "Errors" &&
      aws_cloudwatch_metric_alarm.alertas_errores.datapoints_to_alarm == 1 &&
      aws_cloudwatch_metric_alarm.alertas_errores.evaluation_periods == 5
    )
    error_message = "La alarma de errores mira esta función, y se dispara con un error en los últimos 5 minutos."
  }

  assert {
    condition = alltrue([
      for a in [aws_cloudwatch_metric_alarm.alertas_errores, aws_cloudwatch_metric_alarm.alarmas_sin_entregar] :
      a.treat_missing_data == "notBreaching"
    ])
    error_message = "Sin datos, las alarmas de respaldo están en OK: si no, quedan en INSUFFICIENT_DATA y nunca avisan que volvieron."
  }

  assert {
    condition = toset(flatten([
      for q in aws_cloudwatch_metric_alarm.alarmas_sin_entregar.metric_query : [
        for m in q.metric : "${m.namespace} ${m.metric_name} ${m.dimensions.TopicName}"
      ]
      ])) == toset([
      "AWS/SNS NumberOfMessagesPublished ${aws_sns_topic.alarms.name}",
      "AWS/SNS NumberOfNotificationsDelivered ${aws_sns_topic.alarms.name}",
      "AWS/SNS NumberOfNotificationsFailed ${aws_sns_topic.alarms.name}",
    ])
    error_message = "La alarma sin-entregar compara lo publicado en el tópico de las alarmas con lo entregado y lo fallido: así ve también un tópico que se quedó sin la suscripción de la Lambda."
  }
}

run "la_funcion_y_su_grupo_de_logs" {
  command = plan

  assert {
    condition     = aws_cloudwatch_log_group.alertas.name == "/aws/lambda/tero-${var.environment}-alertas" && aws_cloudwatch_log_group.alertas.retention_in_days == var.log_retention_days
    error_message = "El grupo de logs de la Lambda es el de siempre, con el vencimiento del ambiente."
  }

  assert {
    condition = (
      aws_lambda_function.alertas.function_name == "tero-${var.environment}-alertas" &&
      aws_lambda_function.alertas.runtime == "python3.13" &&
      aws_lambda_function.alertas.handler == "alertas.handler" &&
      aws_lambda_function.alertas.timeout == 30 &&
      aws_lambda_function.alertas.memory_size == 256
    )
    error_message = "tero-<ambiente>-alertas, con Python 3.13, 30 segundos y 256 MB."
  }

  assert {
    condition     = length(aws_lambda_function.alertas.vpc_config) == 0
    error_message = "La Lambda va fuera de la VPC: en Dev y Test no hay NAT, y adentro no llegaría a las APIs de AWS."
  }

  assert {
    condition     = jsondecode(aws_lambda_function.alertas.environment[0].variables.SERVICES) == { for s in ["ui", "catalog", "carts", "orders", "checkout", "admin"] : s => "/tero/${var.environment}/${s}" }
    error_message = "La Lambda conoce el grupo de logs de cada uno de los seis servicios."
  }

  assert {
    condition     = aws_lambda_function.alertas.environment[0].variables.CLUSTER_NAME == aws_ecs_cluster.this.name && aws_lambda_function.alertas.environment[0].variables.ENVIRONMENT == var.environment
    error_message = "La Lambda mira el cluster de su propio ambiente."
  }

  assert {
    condition     = aws_lambda_function.alertas.source_code_hash == data.archive_file.alertas.output_base64sha256
    error_message = "El hash del código sale del zip, así un cambio en el handler redespliega la función."
  }

  assert {
    condition     = aws_lambda_function.alertas.reserved_concurrent_executions == -1
    error_message = "Lo normal es sin concurrencia reservada."
  }
}

run "apagar_la_lambda" {
  command = plan

  variables {
    alertas_apagada = true
  }

  assert {
    condition     = aws_lambda_function.alertas.reserved_concurrent_executions == 0
    error_message = "Con alertas_apagada, la concurrencia reservada pasa a 0 y cada evento va directo a on_failure."
  }
}

# Sobre los widgets (local.dashboard_widgets) y no sobre el JSON del dashboard: el JSON lleva
# valores que en el plan no se conocen, como el ARN del ALB.
run "el_dashboard_muestra_la_lambda" {
  command = plan

  assert {
    condition = alltrue([
      for arn in [aws_cloudwatch_metric_alarm.alertas_errores.arn, aws_cloudwatch_metric_alarm.alarmas_sin_entregar.arn] :
      contains(local.dashboard_widgets[1].properties.alarms, arn)
    ])
    error_message = "El widget de alarmas del dashboard muestra también las dos de respaldo."
  }

  assert {
    condition = length([
      for w in local.dashboard_widgets : w
      if try(w.properties.title, "") == "Lambda de alertas: invocaciones, errores y duración"
    ]) == 1
    error_message = "El dashboard tiene un widget con las invocaciones, los errores y la duración de la Lambda."
  }

  assert {
    condition = alltrue(flatten([
      for w in local.dashboard_widgets : [
        for m in w.properties.metrics : m[0] == "AWS/Lambda" && m[3] == aws_lambda_function.alertas.function_name
      ] if try(w.properties.title, "") == "Lambda de alertas: invocaciones, errores y duración"
    ]))
    error_message = "El widget de la Lambda mira esta función."
  }
}
