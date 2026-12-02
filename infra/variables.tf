variable "environment" {
  description = "Ambiente: dev, test o prod."
  type        = string

  validation {
    condition     = contains(["dev", "test", "prod"], var.environment)
    error_message = "environment tiene que ser dev, test o prod."
  }
}

variable "region" {
  description = "Región de AWS. El Learner Lab trabaja en us-east-1."
  type        = string
  default     = "us-east-1"
}

# ── Imágenes ──

variable "image_registry" {
  description = "Registry y prefijo de las imágenes que publica el CI."
  type        = string
  default     = "ghcr.io/ignaciocomp"
}

variable "image_tag" {
  description = "SHA completo del commit de main que se despliega. El mismo en los tres ambientes: se promueve la imagen, no se reconstruye."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{40}$", var.image_tag))
    error_message = "image_tag tiene que ser el SHA completo (40 caracteres hexadecimales) de una imagen publicada por el CI."
  }
}

# ── Red ──

variable "vpc_cidr" {
  description = "Rango /16 de la VPC. Distinto en cada ambiente, por si algún día se conectan."
  type        = string
}

variable "enable_nat_gateway" {
  description = "true: las tareas corren en subredes privadas y salen por un NAT. false: corren en subredes públicas con IP pública (más barato; igual solo el ALB puede entrarles)."
  type        = bool
}

variable "admin_allowed_cidrs" {
  description = "Rangos que pueden entrar al panel de admin (puerto 8081 del ALB). Vacío: nadie."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for c in var.admin_allowed_cidrs : can(cidrnetmask(c)) && c != "0.0.0.0/0"])
    error_message = "admin_allowed_cidrs tiene que tener rangos CIDR válidos y no puede abrir el panel a todo internet (0.0.0.0/0)."
  }
}

# ── IAM ──

variable "lab_role_name" {
  description = "En el Learner Lab no se pueden crear roles: con el nombre de un rol existente (LabRole), ECS usa ese. Con null, Terraform crea los roles con permisos mínimos."
  type        = string
  default     = null
}

# ── Servicios ──

variable "services" {
  description = "Tamaño de cada servicio en Fargate. Faltar uno es un error: los seis tienen que estar."
  type = map(object({
    cpu           = number
    memory        = number
    desired_count = number
  }))

  validation {
    condition     = length(setsubtract(["ui", "catalog", "carts", "orders", "checkout", "admin"], keys(var.services))) == 0
    error_message = "services tiene que definir ui, catalog, carts, orders, checkout y admin."
  }
}

variable "log_retention_days" {
  description = "Días que CloudWatch Logs guarda los logs de cada servicio."
  type        = number
}

# ── Datos ──

variable "db_instance_class" {
  description = "Tipo de instancia de RDS. En el Learner Lab se permiten db.t3 y db.t4g, de micro a medium."
  type        = string
}

variable "db_multi_az" {
  description = "Si es true, RDS mantiene una réplica en otra zona y hace failover solo."
  type        = bool
}

variable "db_backup_retention_days" {
  description = "Días de backups automáticos de la base (0 a 35). Con 0 no hay restauración a un momento dado."
  type        = number
}

variable "deletion_protection" {
  description = "Protección contra borrado de la base y del ALB público. Para destruir el ambiente, primero se aplica con false."
  type        = bool
}

variable "db_final_snapshot" {
  description = "Si es true, al destruir la base queda un snapshot final, tero-<ambiente>-final-<sufijo>. El sufijo cambia cada vez que se crea el ambiente, pero no si se reemplaza solo la base: en ese caso, antes del destroy hay que borrar el snapshot anterior (README de infra, Apagar un ambiente)."
  type        = bool
}

variable "redis_node_type" {
  description = "Tipo de nodo de ElastiCache, por ejemplo cache.t4g.micro."
  type        = string
}

variable "secret_recovery_window_days" {
  description = "Días que Secrets Manager guarda un secreto borrado antes de eliminarlo. Con 0 se borra en el momento, y se puede volver a crear con el mismo nombre (útil en dev y test)."
  type        = number
}

variable "service_connect" {
  description = "true: los servicios se llaman por nombre con Service Connect (pide Cloud Map, que el Learner Lab deniega). false: se llaman a través de un ALB interno."
  type        = bool
  default     = false
}

variable "db_password_version" {
  description = "Versión de la contraseña de PostgreSQL. Al subirla, Terraform genera una clave nueva, la escribe en RDS y en el secreto, y redespliega catalog, carts, orders y admin."
  type        = number

  validation {
    condition     = var.db_password_version >= 1 && floor(var.db_password_version) == var.db_password_version
    error_message = "db_password_version tiene que ser un entero mayor o igual a 1."
  }
}

variable "admin_secret_version" {
  description = "Versión de la contraseña del panel de admin y de la clave de los JWT. Al subirla, Terraform genera valores nuevos y redespliega admin."
  type        = number

  validation {
    condition     = var.admin_secret_version >= 1 && floor(var.admin_secret_version) == var.admin_secret_version
    error_message = "admin_secret_version tiene que ser un entero mayor o igual a 1."
  }
}

variable "redis_password_version" {
  description = "Versión de la contraseña de Redis. Al subirla, Terraform genera una clave nueva, la escribe en ElastiCache y en el secreto, y redespliega checkout."
  type        = number

  validation {
    condition     = var.redis_password_version >= 1 && floor(var.redis_password_version) == var.redis_password_version
    error_message = "redis_password_version tiene que ser un entero mayor o igual a 1."
  }
}

variable "container_insights" {
  description = "Container Insights del cluster: enabled o disabled. Se cobra por métrica (unos USD 49 por mes por ambiente con seis servicios). CPU y memoria por servicio ya vienen gratis en AWS/ECS."
  type        = string
  default     = "disabled"

  validation {
    condition     = contains(["enabled", "disabled"], var.container_insights)
    error_message = "container_insights tiene que ser enabled o disabled."
  }
}

# ── Alarmas ──

variable "alarm_emails" {
  description = "Mails que reciben los avisos de las alarmas: se suscriben al tópico tero-<ambiente>-avisos, donde publica la Lambda de alertas (y su respaldo). No se versionan: van en infra/alarmas.auto.tfvars, que git ignora (ver alarmas.auto.tfvars.example). Cada mail tiene que confirmar la suscripción desde el aviso de AWS."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for e in var.alarm_emails : can(regex("^[^@ ]+@[^@ ]+[.][^@ ]+$", e))])
    error_message = "alarm_emails tiene que tener direcciones de mail válidas."
  }
}

variable "alarm_5xx_percent" {
  description = "Porcentaje de requests a la tienda que terminan en 5xx a partir del cual se dispara la alarma alb-5xx."
  type        = number
  default     = 5

  validation {
    condition     = var.alarm_5xx_percent > 0 && var.alarm_5xx_percent < 100
    error_message = "alarm_5xx_percent tiene que estar entre 0 y 100."
  }
}

variable "alarm_min_requests" {
  description = "Requests por minuto que hacen falta para que la alarma alb-5xx evalúe el porcentaje. Con menos, un solo error sería el 100 %."
  type        = number
  default     = 20

  validation {
    condition     = var.alarm_min_requests >= 1
    error_message = "alarm_min_requests tiene que ser al menos 1."
  }
}

variable "alarm_memory_percent" {
  description = "Porcentaje de la memoria reservada de un servicio a partir del cual se dispara su alarma de memoria. Al 100 %, ECS mata la tarea."
  type        = number
  default     = 85

  validation {
    condition     = var.alarm_memory_percent > 0 && var.alarm_memory_percent < 100
    error_message = "alarm_memory_percent tiene que estar entre 0 y 100."
  }
}

# ── Lambda de alertas ──

variable "alertas_apagada" {
  description = "Apaga la Lambda de alertas sin borrarla. Con true, su concurrencia reservada pasa a 0: Lambda manda cada evento directo a on_failure y los avisos llegan crudos a los mails. Con false (lo normal), corre sin concurrencia reservada. Ver docs/runbooks/alarma-lambda-alertas.md."
  type        = bool
  default     = false
  # Con null, el provider no sabría si apagarla: se pide true o false.
  nullable = false
}
