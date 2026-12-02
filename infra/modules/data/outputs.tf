output "db_address" {
  description = "Host de PostgreSQL."
  value       = aws_db_instance.this.address
}

output "db_port" {
  description = "Puerto de PostgreSQL."
  value       = aws_db_instance.this.port
}

output "db_username" {
  description = "Usuario maestro de PostgreSQL. Su contraseña está en el secreto db de la raíz."
  value       = aws_db_instance.this.username
}

output "db_identifier" {
  description = "Identificador de la instancia de RDS, para la consola y las métricas de AWS/RDS."
  value       = aws_db_instance.this.identifier
}

output "redis_address" {
  description = "Host del nodo primario de Redis. Se conecta con TLS (rediss://)."
  value       = aws_elasticache_replication_group.this.primary_endpoint_address
}

output "redis_port" {
  description = "Puerto de Redis."
  value       = aws_elasticache_replication_group.this.port
}

output "redis_cluster_id" {
  description = "Identificador del nodo de Redis, la dimensión CacheClusterId de las métricas de AWS/ElastiCache."
  value       = one(aws_elasticache_replication_group.this.member_clusters)
}

# Los que siguen son para las pruebas de la raíz (tests/plan.tftest.hcl): muestran lo que el
# módulo le pide a RDS, a ElastiCache y a sus security groups, y no solo las variables que recibe.
# Así, una regresión dentro del módulo también hace fallar terraform test.

output "db_multi_az" {
  description = "Si la base tiene una réplica en otra zona (Multi-AZ)."
  value       = aws_db_instance.this.multi_az
}

output "db_password_version" {
  description = "Versión de la contraseña de PostgreSQL que recibe RDS (password_wo_version). Cuando sube, RDS recibe la clave nueva."
  value       = aws_db_instance.this.password_wo_version
}

output "redis_password_version" {
  description = "Versión de la contraseña de Redis que recibe ElastiCache (auth_token_wo_version). Cuando sube, ElastiCache recibe la clave nueva."
  value       = aws_elasticache_replication_group.this.auth_token_wo_version
}

output "db_client_security_group_ids" {
  description = "Security groups que acepta PostgreSQL, sacados de sus reglas de entrada (las de db_client_security_groups)."
  value       = [for r in aws_vpc_security_group_ingress_rule.db : r.referenced_security_group_id]
}

output "redis_client_security_group_ids" {
  description = "Security groups que acepta Redis, sacados de sus reglas de entrada (las de redis_client_security_groups)."
  value       = [for r in aws_vpc_security_group_ingress_rule.redis : r.referenced_security_group_id]
}
