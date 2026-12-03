#!/usr/bin/env bash
# Despliega un SHA en un ambiente y lo prueba con Newman. Lo corre el CD (.github/workflows/cd.yml).
#
# Uso: bash scripts/cd/desplegar.sh <dev|test|prod> <SHA completo> [--probar-rollback]
#
# 1. Si el ambiente no existe, lo crea en las tres fases del primer apply (README de infra/,
#    "Primer apply de un ambiente"): todo con catalog y carts en 0, una tarea única con psql que
#    crea catalogdb, cartdb y cart_items, y el apply normal.
# 2. Si existe, lo despliega con un plan y su apply, en este mismo job: el plan arma el zip de la
#    Lambda de alertas, y el apply lo necesita.
# 3. Gate: la colección de Newman contra la ui_url del ambiente.
# 4. Si el apply o Newman fallan y el ambiente ya tenía otro SHA, vuelve a ese SHA, lo prueba y
#    termina con error, así el CD no pasa al ambiente siguiente. Si el ambiente se creó en esta
#    corrida, termina con error sin rollback, y el paso siguiente del workflow lo destruye (Test y
#    Prod, salvo con mantener_test o mantener_prod) o lo pausa (Dev, salvo con pausar_dev
#    desmarcado).
#    El rollback vuelve las imágenes, no la infra: el infra/ es el del commit que corre el workflow.
#
# --probar-rollback (solo Dev): el gate corre contra una ruta que no existe, así falla a propósito
# y se ve el rollback completo. El SHA anterior tiene que ser otro.
#
# Necesita ALARM_EMAILS (ver cargar_mails en lib.sh).
source "$(dirname "$0")/lib.sh"

AMBIENTE="${1:-}"
SHA="${2:-}"
PROBAR_ROLLBACK=false
if [ "${3:-}" = "--probar-rollback" ]; then PROBAR_ROLLBACK=true; fi

ambiente_valido "$AMBIENTE"
if ! sha_valido "$SHA"; then
  error "SHA inválido: tiene que ser el SHA completo, de 40 caracteres en minúscula."
  exit 2
fi
if $PROBAR_ROLLBACK && [ "$AMBIENTE" != dev ]; then
  error "--probar-rollback es solo para Dev."
  exit 2
fi

# Como las imágenes de lib.sh: si no vienen en el entorno, salen de cd.yml, así el script también
# corre desde una terminal (README, "Desplegar Dev desde cero").
NEWMAN_IMAGE="${NEWMAN_IMAGE:-$(_imagen_de_cd NEWMAN_IMAGE)}"
NEWMAN_VERSION="${NEWMAN_VERSION:-$(_imagen_de_cd NEWMAN_VERSION | tr -d '"')}"
NEWMAN_DEPS_BEFORE="${NEWMAN_DEPS_BEFORE:-$(_imagen_de_cd NEWMAN_DEPS_BEFORE | tr -d '"')}"
: "${NEWMAN_IMAGE:?falta NEWMAN_IMAGE}"
: "${NEWMAN_VERSION:?falta NEWMAN_VERSION}"
: "${NEWMAN_DEPS_BEFORE:?falta NEWMAN_DEPS_BEFORE}"
# La imagen de la fase 2 del README de infra/, fijada por digest como las demás: recibe la
# contraseña de retail_user.
PSQL_IMAGE="${PSQL_IMAGE:-public.ecr.aws/docker/library/postgres:16-alpine@sha256:f2f98726820d0342055351c6e9d36e705f5bfffb3dd53ff556325114b08afb6d}"
# Los reportes de Newman, fuera del repo como en el CI. El workflow sube los JUnit.
NEWMAN_DIR="${RUNNER_TEMP:-$CD_DIR}/newman"

cargar_mails

# Sin CLAVE_ESTADO, si un apply se corta, el errored.tfstate no se puede guardar y se pierde con el
# job: se corta antes de tocar nada. El workflow pasa solo si el secret existe, no su valor. Suelto,
# fuera del CD, no se mira.
if [ "${HAY_CLAVE_ESTADO:-true}" != true ]; then
  error "Falta el secret CLAVE_ESTADO en el environment $AMBIENTE: sin él, un apply cortado pierde el estado."
  exit 2
fi

VARS=("-var-file=envs/$AMBIENTE.tfvars")

# Plan y apply, con el plan en el resumen de la corrida. $1: nombre del plan; el resto, variables.
aplicar() {
  local nombre="$1"
  shift
  echo "::group::terraform plan ($nombre)"
  tf plan -no-color "${VARS[@]}" "$@" -out=".cd/$nombre.tfplan" | tee "$CD_DIR/$nombre.plan.txt" || return 1
  echo "::endgroup::"
  resumen "- Plan \`$nombre\`: $(grep -E '^(Plan:|No changes)' "$CD_DIR/$nombre.plan.txt" | tail -n 1)"
  echo "::group::terraform apply ($nombre)"
  tf apply -no-color ".cd/$nombre.tfplan" || return 1
  echo "::endgroup::"
}

# Fase 2 del primer apply: catalogdb, cartdb y cart_items, con una tarea única de psql en la red
# de catalog (sus subredes y sus security groups, que la base acepta), con el mismo rol de
# ejecución, que puede leer el secreto. La task definition no la maneja Terraform: es de un solo uso.
crear_bases() {
  local cluster direccion secreto servicio red definicion rol familia lanzada tarea codigo
  # Dentro de un "||", bash no corta con set -e: cada paso que puede fallar lleva su return.
  cluster="$(tf output -raw cluster_name)" || return 1
  direccion="$(tf output -raw db_address)" || return 1
  secreto="$(tf output -raw db_secret_arn)" || return 1
  servicio="$(aws ecs describe-services --cluster "$cluster" --services catalog --output json)" || return 1
  red="$(jq -c '.services[0].networkConfiguration' <<< "$servicio")"
  definicion="$(jq -r '.services[0].taskDefinition' <<< "$servicio")"
  rol="$(aws ecs describe-task-definition --task-definition "$definicion" \
    --query taskDefinition.executionRoleArn --output text)" || return 1
  familia="tero-$AMBIENTE-db-init"

  local sql
  sql="psql -c 'CREATE DATABASE catalogdb'; psql -c 'CREATE DATABASE cartdb'; "
  sql+="psql -v ON_ERROR_STOP=1 -d cartdb -c 'CREATE TABLE IF NOT EXISTS cart_items (customer_id VARCHAR(255) NOT NULL, item_id VARCHAR(255) NOT NULL, quantity INTEGER NOT NULL, unit_price INTEGER NOT NULL, PRIMARY KEY (customer_id, item_id))' && psql -l"

  jq -n --arg familia "$familia" --arg rol "$rol" --arg host "$direccion" --arg secreto "$secreto" \
    --arg sql "$sql" --arg imagen "$PSQL_IMAGE" --arg grupo "/tero/$AMBIENTE/catalog" --arg region "$AWS_REGION" '{
      family: $familia, requiresCompatibilities: ["FARGATE"], networkMode: "awsvpc",
      cpu: "256", memory: "512", executionRoleArn: $rol,
      containerDefinitions: [{
        name: "db-init", image: $imagen, essential: true,
        environment: [
          {name: "PGHOST", value: $host}, {name: "PGUSER", value: "retail_user"},
          {name: "PGDATABASE", value: "orders"}, {name: "PGSSLMODE", value: "require"}
        ],
        secrets: [{name: "PGPASSWORD", valueFrom: ($secreto + ":password::")}],
        entryPoint: ["sh", "-c"], command: [$sql],
        logConfiguration: {logDriver: "awslogs", options: {
          "awslogs-group": $grupo, "awslogs-region": $region, "awslogs-stream-prefix": "db-init"}}
      }]
    }' > "$CD_DIR/db-init.json" || return 1

  echo "::group::Fase 2: catalogdb, cartdb y cart_items"
  aws ecs register-task-definition --cli-input-json "$(cat "$CD_DIR/db-init.json")" \
    --query taskDefinition.taskDefinitionArn --output text || return 1
  lanzada="$(aws ecs run-task --cluster "$cluster" --launch-type FARGATE --task-definition "$familia" \
    --network-configuration "$red" --output json)" || return 1
  # run-task sale con 0 aunque no lance la tarea: el motivo queda en failures.
  tarea="$(jq -r '.tasks[0].taskArn // empty' <<< "$lanzada")"
  if [ -z "$tarea" ]; then
    echo "::endgroup::"
    error "ECS no lanzó la tarea de psql: $(jq -c '.failures // []' <<< "$lanzada")"
    return 1
  fi
  echo "Tarea: $tarea"
  aws ecs wait tasks-stopped --cluster "$cluster" --tasks "$tarea" || return 1
  codigo="$(aws ecs describe-tasks --cluster "$cluster" --tasks "$tarea" \
    --query 'tasks[0].containers[0].exitCode' --output text)" || return 1
  echo "::endgroup::"
  # El wait termina bien aunque psql falle: lo que cuenta es el exitCode.
  if [ "$codigo" != 0 ]; then
    error "La tarea de psql terminó con '$codigo'. El detalle está en /tero/$AMBIENTE/catalog, en los streams db-init."
    return 1
  fi
  resumen "- Fase 2: \`catalogdb\`, \`cartdb\` y \`cart_items\` creadas (exit 0)."
}

# Fases 1 y 2 del primer apply. La 3 es el despliegue normal.
crear_ambiente() {
  # Fase 1: el mapa services del .tfvars, con catalog y carts en 0. Sale de terraform console, así
  # no se repite el mapa acá: si cambia el .tfvars, la fase 1 lo sigue.
  local mapa
  mapa="$(echo 'jsonencode({ for k, v in var.services : k => merge(v, { desired_count = contains(["catalog", "carts"], k) ? 0 : v.desired_count }) })' |
    tf console "${VARS[@]}" "-var=image_tag=$SHA" | jq -r .)" || return 1
  jq -n --argjson services "$mapa" '{services: $services}' > "$CD_DIR/fase1.tfvars.json" || return 1
  resumen "- Ambiente nuevo: primer apply en tres fases."
  aplicar "$AMBIENTE-fase1" "-var=image_tag=$SHA" "-var-file=.cd/fase1.tfvars.json" || return 1
  crear_bases
}

# Si la base está parada (Dev en pausa, ver pausar.sh), la arranca y espera a que esté disponible.
# Si se está parando (una corrida anterior acaba de pausar Dev), primero espera a que termine: el
# waiter de available no sirve ahí, porque la base termina en stopped y espera hasta vencer.
despertar_base() {
  local direccion id estado
  direccion="$(tf output -raw db_address)"
  read -r id estado <<< "$(estado_base "$direccion")"
  for _ in $(seq 1 60); do
    [ "$estado" = stopping ] || break
    echo "La base $id se está parando: espero a que termine para arrancarla."
    sleep 20
    read -r id estado <<< "$(estado_base "$direccion")"
  done
  if [ "$estado" = stopping ]; then
    error "La base $id sigue en stopping después de 20 minutos."
    exit 1
  fi
  if [ "$estado" = stopped ]; then
    aviso "La base $id está parada: la arranco antes de desplegar (tarda unos minutos)."
    aws rds start-db-instance --db-instance-identifier "$id" --query DBInstance.DBInstanceStatus --output text
  fi
  if [ "$estado" != available ]; then
    aws rds wait db-instance-available --db-instance-identifier "$id"
  fi
}

# Espera a que la tienda responda, hasta 5 minutos: después del apply, el ALB puede tardar en
# registrar las tareas nuevas.
esperar_tienda() {
  local url="$1"
  for _ in $(seq 1 30); do
    if curl -fsS -o /dev/null --max-time 10 "$url/"; then return 0; fi
    sleep 10
  done
  error "La tienda no respondió en 5 minutos."
  return 1
}

# La colección de Newman contra el ambiente: el mismo comando que el CI, sin --network y con la
# ui_url (README de tests/newman, "Contra un ambiente de AWS"), y el mismo control: si no corre
# ninguna aserción, falla. El contenedor no recibe las credenciales. $1: URL, $2: nombre del reporte.
# MSYS_NO_PATHCONV=1, como en tf() y aws() de lib.sh: en Git Bash, sin eso, -w /etc/newman y
# HOME=/tmp le llegan a docker como rutas de Windows.
newman() {
  local url="$1" nombre="$2" total fallidas
  mkdir -p "$NEWMAN_DIR/json"
  echo "::group::Newman ($nombre)"
  local estado=0
  MSYS_NO_PATHCONV=1 docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -e npm_config_before="$NEWMAN_DEPS_BEFORE" -e npm_config_ignore_scripts=true \
    -e npm_config_update_notifier=false \
    -v "$REPO_DIR/tests/newman:/etc/newman:ro" -v "$NEWMAN_DIR:/out" -w /etc/newman \
    "$NEWMAN_IMAGE" npx --yes "newman@$NEWMAN_VERSION" run tero.postman_collection.json \
    --env-var "baseUrl=$url" --timeout-request 10000 \
    --reporters cli,junit,json --reporter-junit-export "/out/$nombre.xml" \
    --reporter-json-export "/out/json/$nombre.json" || estado=$?
  echo "::endgroup::"
  # El JSON trae los cuerpos de las respuestas: queda en el runner y no se sube.
  total="$(jq '.run.stats.assertions.total // 0' "$NEWMAN_DIR/json/$nombre.json" 2> /dev/null || echo 0)"
  fallidas="$(jq '.run.stats.assertions.failed // 0' "$NEWMAN_DIR/json/$nombre.json" 2> /dev/null || echo 0)"
  resumen "- Newman (\`$nombre\`): pasaron $((total - fallidas)) de $total aserciones."
  if [ "$estado" -eq 0 ] && [ "$total" -eq 0 ]; then
    error "Newman no corrió ninguna aserción."
    estado=1
  fi
  return "$estado"
}

# ── Despliegue ──

resumen "## $AMBIENTE"
resumen ""
iniciar "$AMBIENTE"
resumen "- Imágenes de \`$SHA\`, infra de \`${GITHUB_SHA:-$(git -C "$REPO_DIR" rev-parse HEAD)}\`."

ANTERIOR=""
if existe; then
  ANTERIOR="$(sha_desplegado)"
  despertar_base
  resumen "- SHA del último apply: \`${ANTERIOR:-desconocido}\`."
else
  resumen "- El ambiente no existe: se crea en esta corrida."
fi

if $PROBAR_ROLLBACK && { [ -z "$ANTERIOR" ] || [ "$ANTERIOR" = "$SHA" ]; }; then
  error "Para probar el rollback, Dev tiene que tener desplegado otro SHA (ahora: '${ANTERIOR:-ninguno}')."
  exit 2
fi

fallo=""
if [ -z "$ANTERIOR" ] && ! existe; then
  crear_ambiente || fallo="el primer apply (fases 1 y 2)"
fi
if [ -z "$fallo" ]; then
  aplicar "$AMBIENTE" "-var=image_tag=$SHA" || fallo="el apply"
fi

if [ -z "$fallo" ]; then
  UI_URL="$(tf output -raw ui_url)"
  ocultar "$UI_URL"
  url_gate="$UI_URL"
  if $PROBAR_ROLLBACK; then
    # Una ruta que no existe: todos los requests dan 404 y las aserciones fallan.
    url_gate="$UI_URL/no-existe"
    aviso "Prueba del rollback: el gate corre contra una ruta que no existe, así falla a propósito."
  fi
  if ! esperar_tienda "$UI_URL" || ! newman "$url_gate" "$AMBIENTE"; then
    fallo="el gate de Newman"
  fi
fi

if [ -z "$fallo" ]; then
  resumen "- **Resultado: \`$SHA\` desplegado en $AMBIENTE, y Newman pasa.**"
  exit 0
fi

error "En $AMBIENTE falló $fallo con $SHA."
resumen "- **Falló $fallo.**"

if [ -z "$ANTERIOR" ] || [ "$ANTERIOR" = "$SHA" ]; then
  resumen "- Sin rollback: $AMBIENTE no tenía otro SHA. Si se creó en esta corrida, el paso siguiente lo destruye (Test y Prod, salvo con \`mantener_test\` o \`mantener_prod\`) o lo pausa (Dev, salvo con \`pausar_dev\` desmarcado)."
  exit 1
fi

# Rollback: el SHA anterior, con un plan y su apply como cualquier despliegue (runbook "Volver a
# una versión anterior"). No se restaura el estado.
aviso "Rollback de $AMBIENTE a $ANTERIOR."
if aplicar "$AMBIENTE-rollback" "-var=image_tag=$ANTERIOR"; then
  UI_URL="$(tf output -raw ui_url)"
  ocultar "$UI_URL"
  if esperar_tienda "$UI_URL" && newman "$UI_URL" "$AMBIENTE-rollback"; then
    resumen "- **Rollback a \`$ANTERIOR\`: hecho, y Newman pasa.**"
  else
    error "Rollback aplicado, pero Newman falla también con $ANTERIOR."
    resumen "- **Rollback a \`$ANTERIOR\` aplicado, pero Newman falla también.**"
  fi
else
  error "Falló el apply del rollback a $ANTERIOR."
  resumen "- **Falló el apply del rollback a \`$ANTERIOR\`.**"
fi
# El despliegue falló igual: el CD no sigue al ambiente siguiente.
exit 1
