# Roles de ECS y de la Lambda de alertas. Hay dos caminos, según dónde se despliegue (ver el
# ADR 0005):
#
# - Learner Lab: no deja crear roles, así que con lab_role_name = "LabRole" ese rol es el de
#   ejecución: con él ECS baja las imágenes, escribe los logs y lee los secretos. Esas credenciales
#   no llegan a los contenedores. Las tareas van sin rol: LabRole tiene permisos casi de consola, y
#   si fuera el rol de tarea, un RCE en ui o en admin (expuestos en el ALB) alcanzaría para leer
#   los secretos, borrar la base o gastar el crédito. Ningún servicio llama a las APIs de AWS.
#   La Lambda de alertas también corre con LabRole, porque necesita un rol y su confianza incluye
#   lambda.amazonaws.com (ver el ADR 0006).
# - Cuenta propia: con lab_role_name = null, Terraform crea un rol de ejecución que solo puede
#   bajar imágenes, escribir logs y leer los secretos de este ambiente, un rol de tarea sin
#   permisos y un rol para la Lambda con lo justo para armar y mandar los avisos.

locals {
  create_roles = var.lab_role_name == null

  execution_role_arn = local.create_roles ? aws_iam_role.execution[0].arn : data.aws_iam_role.lab[0].arn
  task_role_arn      = local.create_roles ? aws_iam_role.task[0].arn : null
  alertas_role_arn   = local.create_roles ? aws_iam_role.alertas[0].arn : data.aws_iam_role.lab[0].arn
}

data "aws_iam_role" "lab" {
  count = local.create_roles ? 0 : 1

  name = var.lab_role_name
}

data "aws_iam_policy_document" "ecs_tasks_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  count = local.create_roles ? 1 : 0

  name               = "${local.name}-ecs-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_trust.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  count = local.create_roles ? 1 : 0

  role       = aws_iam_role.execution[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "read_secrets" {
  statement {
    actions = ["secretsmanager:GetSecretValue"]
    resources = [
      aws_secretsmanager_secret.db.arn,
      aws_secretsmanager_secret.admin.arn,
      aws_secretsmanager_secret.redis.arn,
    ]
  }
}

resource "aws_iam_role_policy" "execution_secrets" {
  count = local.create_roles ? 1 : 0

  name   = "leer-secretos"
  role   = aws_iam_role.execution[0].id
  policy = data.aws_iam_policy_document.read_secrets.json
}

resource "aws_iam_role" "task" {
  count = local.create_roles ? 1 : 0

  name               = "${local.name}-ecs-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_trust.json
}

# ── Lambda de alertas (alertas.tf) ──
#
# En cuenta propia, el rol escribe los logs de la función, lee los de los seis servicios, mira esos
# servicios y sus tareas en ECS y publica en avisos. sns:Publish cubre también el destino
# on_failure, que sale con el rol de la función. No lleva logs:CreateLogGroup: el grupo lo crea
# Terraform.

data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "alertas" {
  count = local.create_roles ? 1 : 0

  name               = local.alertas_name
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
}

data "aws_iam_policy_document" "alertas" {
  statement {
    sid       = "EscribirSusLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.alertas.arn}:*"]
  }

  statement {
    sid       = "LeerLosLogsDeLosServicios"
    actions   = ["logs:FilterLogEvents"]
    resources = flatten([for s in module.service : [s.log_group_arn, "${s.log_group_arn}:*"]])
  }

  statement {
    sid       = "VerLosServicios"
    actions   = ["ecs:DescribeServices"]
    resources = [for s in module.service : s.service_arn]
  }

  # ListTasks no admite permisos por recurso: se limita al cluster del ambiente con la condición.
  statement {
    sid       = "ListarLasTareasDetenidas"
    actions   = ["ecs:ListTasks"]
    resources = ["*"]

    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [aws_ecs_cluster.this.arn]
    }
  }

  statement {
    sid       = "VerLasTareasDetenidas"
    actions   = ["ecs:DescribeTasks"]
    resources = ["${replace(aws_ecs_cluster.this.arn, ":cluster/", ":task/")}/*"]
  }

  # DescribeTaskDefinition tampoco admite permisos por recurso.
  statement {
    sid       = "VerLaImagenDesplegada"
    actions   = ["ecs:DescribeTaskDefinition"]
    resources = ["*"]
  }

  statement {
    sid       = "PublicarLosAvisos"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.avisos.arn]
  }
}

resource "aws_iam_role_policy" "alertas" {
  count = local.create_roles ? 1 : 0

  name   = "avisos-con-contexto"
  role   = aws_iam_role.alertas[0].id
  policy = data.aws_iam_policy_document.alertas.json
}
