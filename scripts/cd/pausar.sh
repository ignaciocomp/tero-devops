#!/usr/bin/env bash
# Pausa Dev: los seis servicios en 0 y la base parada. Así Dev gasta unos USD 2 por día en lugar
# de 4,8: los ALB y Redis no se pueden parar (ADR 0007). Lo corre el CD al final, y también se
# puede correr suelto al terminar una sesión, con las credenciales del lab en la terminal:
#
#   bash scripts/cd/pausar.sh
#
# No cambia el estado de Terraform. El próximo despliegue vuelve a poner las tareas del .tfvars, y
# desplegar.sh arranca la base si está parada. AWS vuelve a arrancar sola una base parada a los
# 7 días: si Dev queda pausado más tiempo, hay que pararla de nuevo.
#
# Usa el CLI por fuera de Terraform, sin el lock del estado: no hay que correrlo mientras alguien
# trabaja en Dev.
source "$(dirname "$0")/lib.sh"

resumen "## Pausar Dev"
resumen ""
iniciar dev

if ! existe; then
  resumen "- Dev no existe: no hay nada que pausar."
  exit 0
fi

# Los outputs antes de tocar nada: si alguno falla, set -e corta acá y no se informa una pausa
# que no se hizo.
CLUSTER="$(tf output -raw cluster_name)"
SERVICIOS_ECS="$(tf output -json service_names | jq -r '.[]')"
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
