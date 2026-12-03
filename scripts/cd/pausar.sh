#!/usr/bin/env bash
# Pausa Dev: los seis servicios en 0 y la base parada. Así Dev gasta unos USD 2 por día en lugar
# de 4,8: los ALB y Redis no se pueden parar (ADR 0007). Lo corre el CD al final, y también se
# puede correr suelto al terminar una sesión, desde la raíz del repo. Las credenciales tienen que
# estar exportadas en la terminal (AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY y AWS_SESSION_TOKEN),
# porque los contenedores no ven ~/.aws. En Git Bash, desde ~/.aws/credentials (el tr saca el \r
# con el que el CLI de AWS termina cada línea en Windows, que si no queda dentro de cada valor):
#
#   eval "$(aws configure export-credentials --format env | tr -d '\r')"
#   bash scripts/cd/pausar.sh
#
# Deja infra/ inicializado contra el estado de Dev: un plan a mano de otro ambiente necesita antes
# su init. No cambia el estado de Terraform. El próximo despliegue vuelve a poner las tareas del .tfvars, y
# desplegar.sh arranca la base si está parada. AWS vuelve a arrancar sola una base parada a los
# 7 días: si Dev queda pausado más tiempo, hay que pararla de nuevo.
#
# Usa el CLI por fuera de Terraform, sin el lock del estado: no hay que correrlo mientras alguien
# trabaja en Dev.
source "$(dirname "$0")/lib.sh"

resumen "## Pausar Dev"
resumen ""

# Si corta antes de terminar (por ejemplo, venció la sesión o no se pudo leer el estado), el resumen
# lo dice: Dev puede haber quedado prendido.
avisar_si_corta() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    resumen "- **Dev puede haber quedado prendido: pausar.sh cortó antes de terminar.** Ver \"Qué queda prendido\" en el README de infra/."
  fi
}
trap avisar_si_corta EXIT

iniciar dev

if ! existe; then
  resumen "- Dev no existe: no hay nada que pausar."
  exit 0
fi

# Los outputs antes de tocar nada: si alguno falla, set -e corta acá y no se informa una pausa
# que no se hizo.
CLUSTER="$(tf output -raw cluster_name)"
# Los nombres son los valores del mapa ({"admin": "admin", ...}). Sin jq, que Git Bash no trae:
# se sacan los espacios y las claves, y después las comillas y las llaves.
SERVICIOS_ECS="$(tf output -json service_names | tr -d '\r\n' |
  sed -E 's/ //g; s/"[^"]*":("[^"]*")/\1/g; s/[][{}"]//g; s/,/ /g')"
DIRECCION="$(tf output -raw db_address)"
if [ -z "$CLUSTER" ] || [ -z "$SERVICIOS_ECS" ] || [ -z "$DIRECCION" ]; then
  error "Faltan outputs de Dev (cluster, servicios o base): no se pausó nada."
  exit 1
fi

for servicio in $SERVICIOS_ECS; do
  aws ecs update-service --cluster "$CLUSTER" --service "$servicio" --desired-count 0 \
    --query 'service.[serviceName, desiredCount]' --output text
done

read -r ID ESTADO <<< "$(estado_base "$DIRECCION")"
if [ "$ESTADO" = available ]; then
  aws rds stop-db-instance --db-instance-identifier "$ID" --query DBInstance.DBInstanceStatus --output text
  resumen "- Servicios en 0 y la base \`$ID\` parándose."
else
  aviso "La base $ID está en '$ESTADO': no se puede parar ahora."
  resumen "- Servicios en 0. La base \`$ID\` estaba en \`$ESTADO\` y no se paró."
fi
