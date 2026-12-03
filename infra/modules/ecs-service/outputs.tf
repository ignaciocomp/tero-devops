output "service_name" {
  description = "Nombre del servicio de ECS."
  value       = aws_ecs_service.this.name
}

output "task_definition_arn" {
  description = "Task definition que corre el servicio, con su revisión."
  value       = aws_ecs_task_definition.this.arn
}

output "log_group_name" {
  description = "Grupo de CloudWatch Logs del servicio."
  value       = aws_cloudwatch_log_group.this.name
}

output "service_arn" {
  description = "ARN del servicio de ECS. Sirve para dar permisos sobre este servicio, como los de la Lambda de alertas."
  value       = aws_ecs_service.this.arn
}

output "log_group_arn" {
  description = "ARN del grupo de CloudWatch Logs del servicio. Sirve para dar permisos de lectura, como los de la Lambda de alertas."
  value       = aws_cloudwatch_log_group.this.arn
}

# Los que siguen son para las pruebas de la raíz (tests/plan.tftest.hcl): muestran lo que el
# módulo le pide a ECS, y no solo las variables que recibe. Así, una regresión dentro del módulo
# también hace fallar terraform test.

output "security_group_ids" {
  description = "Security groups de las tareas, tal como quedan en el servicio: app, y las llaves de lo que usa (la base, Redis o el ALB interno)."
  value       = aws_ecs_service.this.network_configuration[0].security_groups
}

output "wait_for_steady_state" {
  description = "Si el apply espera a que termine el despliegue, y falla si ECS vuelve atrás."
  value       = aws_ecs_service.this.wait_for_steady_state
}

output "force_new_deployment" {
  description = "Si el servicio se redespliega cuando cambia redeploy_triggers. Sin esto, cambiar triggers no arma un despliegue nuevo."
  value       = aws_ecs_service.this.force_new_deployment
}

output "redeploy_triggers" {
  description = "Valores que, al cambiar, redespliegan el servicio: la versión de cada clave que usa."
  value       = aws_ecs_service.this.triggers
}
