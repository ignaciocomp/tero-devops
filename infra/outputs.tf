# Las dos URL son sensibles para que el plan y el apply no las muestren: en el CD van a un log
# público. terraform output -raw ui_url las sigue dando.
output "ui_url" {
  description = "URL de la tienda."
  value       = "http://${aws_lb.this.dns_name}"
  sensitive   = true
}

output "admin_url" {
  description = "URL del panel de admin, accesible solo desde admin_allowed_cidrs."
  value       = "http://${aws_lb.this.dns_name}:8081"
  sensitive   = true
}

output "image_tag" {
  description = "SHA de la imagen desplegada. Para volver a una versión anterior, se aplica con el SHA que estaba antes."
  value       = var.image_tag
}

output "cluster_name" {
  description = "Nombre del cluster de ECS del ambiente (tero-<ambiente>)."
  value       = aws_ecs_cluster.this.name
}

output "service_names" {
  description = "Nombre de cada servicio de ECS, por servicio. Sirve para ecs update-service y para las alarmas."
  value       = { for k, s in module.service : k => s.service_name }
}

output "log_groups" {
  description = "Un grupo de CloudWatch Logs por servicio."
  value       = { for k, s in module.service : k => s.log_group_name }
}

output "db_address" {
  description = "Host de PostgreSQL en RDS, solo accesible desde los servicios que la usan."
  value       = module.data.db_address
}

output "db_secret_arn" {
  description = "Secreto de Secrets Manager con el usuario y la contraseña de PostgreSQL."
  value       = aws_secretsmanager_secret.db.arn
}

output "redis_secret_arn" {
  description = "Secreto de Secrets Manager con la contraseña de Redis."
  value       = aws_secretsmanager_secret.redis.arn
}

output "admin_secret_arn" {
  description = "Secreto de Secrets Manager con la contraseña del panel de admin y la clave de los JWT."
  value       = aws_secretsmanager_secret.admin.arn
}

output "dashboard_url" {
  description = "Dashboard de CloudWatch del ambiente. Qué mirar está en el README de infra."
  value       = local.dashboard_url
}

output "alarm_topic_arn" {
  description = "Tópico de SNS al que avisan las alarmas. Lo lee la Lambda de alertas, que es su único suscriptor: los mails están en avisos_topic_arn."
  value       = aws_sns_topic.alarms.arn
}

output "avisos_topic_arn" {
  description = "Tópico de SNS donde están los mails: recibe el aviso con contexto de la Lambda, el evento crudo si la Lambda falla y las alarmas de respaldo. Para suscribir otro mail: alarm_emails."
  value       = aws_sns_topic.avisos.arn
}

output "alertas_function_name" {
  description = "Nombre de la Lambda de alertas (tero-<ambiente>-alertas). Sirve para aws lambda invoke y para apagarla en una emergencia (ver docs/runbooks/alarma-lambda-alertas.md)."
  value       = aws_lambda_function.alertas.function_name
}

output "alertas_log_group" {
  description = "Grupo de CloudWatch Logs de la Lambda de alertas: cada aviso deja ahí sus líneas alarma recibida y aviso enviado."
  value       = aws_cloudwatch_log_group.alertas.name
}

output "alarm_names" {
  description = "Nombre de cada alarma: la de 5xx de la tienda, una de memoria por servicio y las dos de respaldo de la Lambda de alertas. Sirven para probarlas con aws cloudwatch set-alarm-state (ver los runbooks)."
  value = {
    alb_5xx = aws_cloudwatch_metric_alarm.alb_5xx.alarm_name
    memoria = { for k, a in aws_cloudwatch_metric_alarm.memory : k => a.alarm_name }
    respaldo = {
      errores      = aws_cloudwatch_metric_alarm.alertas_errores.alarm_name
      sin_entregar = aws_cloudwatch_metric_alarm.alarmas_sin_entregar.alarm_name
    }
  }
}
