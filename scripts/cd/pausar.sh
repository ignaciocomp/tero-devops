#!/usr/bin/env bash
# Pausa Dev al final de una corrida del CD: los seis servicios en 0 y la base parada. Así Dev gasta
# unos USD 2 por día en lugar de 4,8: los ALB y Redis no se pueden parar (ADR 0007).
#
# Uso: bash scripts/cd/pausar.sh
#
# No cambia el estado de Terraform. El próximo despliegue vuelve a poner las tareas del .tfvars, y
# desplegar.sh arranca la base si está parada. AWS vuelve a arrancar sola una base parada a los
# 7 días: si Dev queda pausado más tiempo, hay que pararla de nuevo.
source "$(dirname "$0")/lib.sh"

resumen "## Pausar Dev"
resumen ""
iniciar dev

if ! tf state list -no-color 2>/dev/null | grep -q '^module\.data\.aws_db_instance\.'; then
  resumen "- Dev no existe: no hay nada que pausar."
  exit 0
fi

CLUSTER="$(tf output -raw cluster_name)"
for servicio in $(tf output -json service_names | jq -r '.[]'); do
  aws ecs update-service --cluster "$CLUSTER" --service "$servicio" --desired-count 0 \
    --query 'service.[serviceName, desiredCount]' --output text
done

read -r ID ESTADO <<< "$(estado_base "$(tf output -raw db_address)")"
if [ "$ESTADO" = available ]; then
  aws rds stop-db-instance --db-instance-identifier "$ID" --query DBInstance.DBInstanceStatus --output text
  resumen "- Servicios en 0 y la base \`$ID\` parándose."
else
  aviso "La base $ID está en '$ESTADO': no se puede parar ahora."
  resumen "- Servicios en 0. La base \`$ID\` estaba en \`$ESTADO\` y no se paró."
fi
