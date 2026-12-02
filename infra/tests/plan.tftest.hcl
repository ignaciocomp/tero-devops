# Pruebas sin AWS: los providers son simulados (mock_provider), así que "plan" arma el plan
# completo sin credenciales ni costo. Comprueban que cada .tfvars es válido y que las reglas de
# cada ambiente se cumplen, también en lo que planifican los módulos. Se corren una vez por
# ambiente:
#
#   terraform test -var-file=envs/dev.tfvars
#   terraform test -var-file=envs/test.tfvars
#   terraform test -var-file=envs/prod.tfvars

mock_provider "aws" {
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
}

# random va sin simular: no llama a ninguna API, y los mocks todavía no soportan los recursos
# efímeros (ephemeral.random_password de secrets.tf).

variables {
  image_tag = "0123456789abcdef0123456789abcdef01234567"
}

run "plan_del_ambiente" {
  command = plan

  assert {
    condition     = length(module.service) == 6
    error_message = "Tienen que planificarse los seis servicios."
  }

  assert {
    condition = alltrue([
      for k, s in module.service : s.log_group_name == "/tero/${var.environment}/${k}"
    ])
    error_message = "Cada servicio tiene que tener su grupo de logs /tero/<ambiente>/<servicio>."
  }

  assert {
    condition     = toset(keys(aws_lb_target_group.this)) == toset(["ui", "admin"])
    error_message = "Detrás del ALB van solo ui y admin."
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.alb_admin) == length(var.admin_allowed_cidrs)
    error_message = "El 8081 de admin solo se abre a los rangos de admin_allowed_cidrs."
  }

  assert {
    condition     = var.environment != "prod" || (var.db_multi_az && var.deletion_protection && var.db_final_snapshot && var.enable_nat_gateway)
    error_message = "Prod tiene que tener la base Multi-AZ, protegida contra borrado, con snapshot final, y las tareas detrás de un NAT."
  }

  assert {
    condition     = aws_lb.this.enable_deletion_protection == var.deletion_protection
    error_message = "La protección contra borrado del ALB tiene que seguir a deletion_protection, para poder apagarla desde el .tfvars."
  }

  assert {
    condition     = module.network.app_assign_public_ip == !var.enable_nat_gateway
    error_message = "Con NAT, las tareas van sin IP pública, en las subredes privadas."
  }

  assert {
    condition     = var.environment != "prod" || alltrue([for k, s in var.services : s.desired_count >= 2 if k != "admin"])
    error_message = "En Prod, todos los servicios menos admin tienen que tener al menos dos tareas."
  }

  # Desde acá, lo que planifican los módulos, y no solo las variables, con los outputs que exponen
  # para estas pruebas. Así, una regresión dentro de un módulo también hace fallar la prueba en el
  # ambiente que la sufre.

  assert {
    condition     = module.data.db_multi_az == var.db_multi_az
    error_message = "La base tiene que seguir a db_multi_az (en Prod, Multi-AZ): el módulo data no puede fijar multi_az."
  }

  assert {
    condition     = length(module.network.nat_gateway_ids) == (var.enable_nat_gateway ? 1 : 0)
    error_message = "Tiene que haber un NAT con enable_nat_gateway y ninguno sin él: sin NAT, las tareas de Prod no pueden bajar las imágenes de GHCR, y un NAT de más en Dev o Test cuesta unos 32 USD por mes."
  }

  assert {
    condition     = alltrue([for s in module.service : s.wait_for_steady_state])
    error_message = "Los seis servicios tienen que tener wait_for_steady_state: sin eso, el apply no espera el despliegue, y el CD da por desplegado un SHA que no arrancó."
  }

  assert {
    condition     = alltrue([for s in module.service : s.force_new_deployment])
    error_message = "Los seis servicios tienen que tener force_new_deployment: sin eso, redeploy_triggers no redespliega, y al rotar una clave las tareas siguen con la vieja."
  }
}

run "rotar_las_claves" {
  command = plan

  variables {
    db_password_version    = 2
    admin_secret_version   = 3
    redis_password_version = 4
  }

  assert {
    condition     = aws_secretsmanager_secret_version.db.secret_string_wo_version == 2
    error_message = "db_password_version tiene que llegar a la versión del secreto de la base."
  }

  assert {
    condition     = aws_secretsmanager_secret_version.admin.secret_string_wo_version == 3
    error_message = "admin_secret_version tiene que llegar a la versión del secreto de admin."
  }

  assert {
    condition     = aws_secretsmanager_secret_version.redis.secret_string_wo_version == 4
    error_message = "redis_password_version tiene que llegar a la versión del secreto de Redis."
  }

  assert {
    condition     = module.data.db_password_version == 2
    error_message = "db_password_version tiene que llegar también a RDS (password_wo_version): si no, el secreto cambia de clave y la base se queda con la vieja."
  }

  assert {
    condition     = module.data.redis_password_version == 4
    error_message = "redis_password_version tiene que llegar también a ElastiCache (auth_token_wo_version): si no, el secreto cambia de clave y Redis se queda con la vieja."
  }

  # jsonencode, porque == entre un mapa y un objeto da false aunque tengan lo mismo.
  assert {
    condition = alltrue([
      for k, triggers in {
        catalog  = { db_password = "2" }
        carts    = { db_password = "2" }
        orders   = { db_password = "2" }
        admin    = { db_password = "2", admin = "3" }
        checkout = { redis = "4" }
        ui       = {}
      } : jsonencode(module.service[k].redeploy_triggers) == jsonencode(triggers)
    ])
    error_message = "Al rotar una clave se redespliegan los servicios que la usan: la de la base, catalog, carts, orders y admin; la de admin, admin, y la de Redis, checkout. ui no usa ninguna."
  }
}

run "learner_lab_usa_el_labrole" {
  command = plan

  variables {
    lab_role_name = "LabRole"
  }

  assert {
    condition     = length(aws_iam_role.execution) == 0 && length(aws_iam_role.task) == 0
    error_message = "Con lab_role_name no se tiene que crear ningún rol."
  }

  assert {
    condition     = local.execution_role_arn == "arn:aws:iam::123456789012:role/LabRole"
    error_message = "Con lab_role_name, ECS tiene que usar ese rol."
  }

  assert {
    condition     = local.task_role_arn == null
    error_message = "Con lab_role_name, las tareas van sin rol: las credenciales de LabRole no pueden llegar a los contenedores."
  }
}

run "en_el_lab_los_servicios_se_llaman_por_el_alb_interno" {
  command = plan

  assert {
    condition     = length(aws_service_discovery_http_namespace.this) == 0
    error_message = "Sin service_connect no se puede crear el namespace de Cloud Map: el Learner Lab lo deniega."
  }

  assert {
    condition     = length(aws_lb.internal) == 1 && aws_lb.internal[0].internal
    error_message = "Sin service_connect tiene que haber un ALB interno."
  }

  assert {
    condition     = toset(keys(aws_lb_listener.internal)) == toset(["catalog", "carts", "orders", "checkout"])
    error_message = "El ALB interno necesita un listener por cada servicio que llama otro: catalog, carts, orders y checkout."
  }

  assert {
    condition     = length(distinct([for l in aws_lb_listener.internal : l.port])) == 4
    error_message = "Cada listener del ALB interno tiene que tener su propio puerto."
  }
}

# Las llaves de main.tf: quién tiene cada una y a quién aceptan el ALB interno, la base y Redis. El
# ALB interno acepta solo a internal_alb_clients (ui y checkout), la base solo a db_clients y Redis
# solo a redis_clients. En el plan, los IDs de los security groups no se conocen y las condiciones
# no se podrían evaluar: por eso cada uno recibe un ID fijo (override_during = plan).
run "cada_servicio_tiene_solo_las_llaves_que_usa" {
  command = plan

  override_resource {
    target          = aws_security_group.app
    override_during = plan
    values          = { id = "sg-app" }
  }

  override_resource {
    target          = aws_security_group.internal_alb
    override_during = plan
    values          = { id = "sg-alb-interno" }
  }

  override_resource {
    target          = aws_security_group.internal_alb_clients
    override_during = plan
    values          = { id = "sg-alb-interno-clients" }
  }

  override_resource {
    target          = aws_security_group.db_clients
    override_during = plan
    values          = { id = "sg-db-clients" }
  }

  override_resource {
    target          = aws_security_group.redis_clients
    override_during = plan
    values          = { id = "sg-redis-clients" }
  }

  # Los listeners cuya regla de entrada acepta a internal_alb_clients: tienen que ser todos.
  assert {
    condition = sort([
      for k, r in aws_vpc_security_group_ingress_rule.internal_alb : k
      if r.security_group_id == aws_security_group.internal_alb[0].id && r.referenced_security_group_id == aws_security_group.internal_alb_clients[0].id
    ]) == sort(keys(aws_lb_listener.internal))
    error_message = "El ALB interno acepta solo a internal_alb_clients, en cada listener. Con el security group app llegarían los seis servicios, y admin, que está expuesto en el 8081, a las rutas /chaos de catalog."
  }

  assert {
    condition = sort([
      for k, s in module.service : k if contains(s.security_group_ids, aws_security_group.internal_alb_clients[0].id)
    ]) == sort(["checkout", "ui"])
    error_message = "Solo ui y checkout llaman por el ALB interno: tienen que ser los únicos con internal_alb_clients."
  }

  assert {
    condition = alltrue([
      for k, s in module.service :
      contains(s.security_group_ids, aws_security_group.app.id) &&
      contains(s.security_group_ids, aws_security_group.db_clients.id) == contains(["catalog", "carts", "orders", "admin"], k) &&
      contains(s.security_group_ids, aws_security_group.redis_clients.id) == (k == "checkout")
    ])
    error_message = "Los seis tienen app, db_clients lo tienen solo catalog, carts, orders y admin, que usan la base, y redis_clients solo checkout."
  }

  # A quién aceptan la base y Redis, según las reglas que planifica el módulo data.
  assert {
    condition     = module.data.db_client_security_group_ids == [aws_security_group.db_clients.id]
    error_message = "La base acepta solo a db_clients (catalog, carts, orders y admin). Con el security group app llegarían los seis, ui incluido."
  }

  assert {
    condition     = module.data.redis_client_security_group_ids == [aws_security_group.redis_clients.id]
    error_message = "Redis acepta solo a redis_clients (checkout). Con el security group app llegarían los seis."
  }

  assert {
    condition = alltrue([
      aws_vpc_security_group_egress_rule.internal_alb_to_app[0].referenced_security_group_id == aws_security_group.app.id,
      aws_vpc_security_group_ingress_rule.app_from_internal_alb[0].referenced_security_group_id == aws_security_group.internal_alb[0].id,
    ])
    error_message = "El ALB interno sigue llegando al 8080 de los servicios por el security group app: se limita quién lo llama, no a quién llama."
  }
}

run "con_service_connect_no_hay_alb_interno" {
  command = plan

  variables {
    service_connect = true
  }

  assert {
    condition     = length(aws_service_discovery_http_namespace.this) == 1 && length(aws_lb.internal) == 0
    error_message = "Con service_connect, los servicios se llaman por nombre y no hace falta el ALB interno."
  }

  assert {
    condition     = length(aws_security_group.internal_alb_clients) == 0
    error_message = "Con service_connect no hay ALB interno, así que tampoco su llave (internal_alb_clients)."
  }

  assert {
    condition     = local.endpoints["orders"] == "http://orders:8080"
    error_message = "Con service_connect, las URL son las mismas que en compose."
  }
}

run "cuenta_propia_crea_los_roles" {
  command = plan

  variables {
    lab_role_name = null
  }

  assert {
    condition     = length(aws_iam_role.execution) == 1 && length(aws_iam_role.task) == 1
    error_message = "Sin lab_role_name, Terraform tiene que crear el rol de ejecución y el de tarea."
  }
}

run "admin_no_se_abre_a_internet" {
  command = plan

  variables {
    admin_allowed_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.admin_allowed_cidrs]
}

run "image_tag_tiene_que_ser_un_sha" {
  command = plan

  variables {
    image_tag = "latest"
  }

  expect_failures = [var.image_tag]
}

run "faltan_servicios" {
  command = plan

  variables {
    services = {
      ui = { cpu = 256, memory = 512, desired_count = 1 }
    }
  }

  expect_failures = [var.services]
}
