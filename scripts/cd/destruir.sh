#!/usr/bin/env bash
# Destruye Test o Prod al final de una corrida del CD, para cuidar el crédito del lab (ADR 0007).
# Es "Apagar un ambiente" del README de infra/, sin pasos a mano.
#
# Uso: bash scripts/cd/destruir.sh <test|prod>
#
# Dev no se destruye acá: se pausa (pausar.sh). En Prod, primero se apaga la protección contra
# borrado de la base y del ALB, con un apply limitado a esos dos recursos: un apply completo
# retomaría lo que haya quedado pendiente de un despliegue cortado y podría fallar antes del
# destroy. El destroy corre igual aunque ese paso falle. RDS deja el snapshot final de Prod
# (tero-prod-final-<sufijo>), que se borra a mano cuando ya no sirve. Si la base se reemplazó
# desde que se creó Prod, ya hay uno con ese nombre y el destroy falla con DBSnapshotAlreadyExists:
# antes hay que borrarlo ("Si el snapshot final ya existe", en el README de infra/).
source "$(dirname "$0")/lib.sh"

AMBIENTE="${1:-}"
case "$AMBIENTE" in
  test | prod) ;;
  *) error "destruir.sh es para test o prod, no para '$AMBIENTE'."; exit 2 ;;
esac

resumen "## Destruir $AMBIENTE"
resumen ""

# Si corta antes de terminar (por ejemplo, venció la sesión o no se pudo leer el estado), el resumen
# lo dice: es la forma más probable de que el ambiente quede prendido. Las dos salidas que ya lo
# dicen ponen avisado=1, para no repetirlo.
avisado=""
avisar_si_corta() {
  local rc=$?
  if [ "$rc" -ne 0 ] && [ -z "$avisado" ]; then
    resumen "- **$AMBIENTE puede haber quedado prendido: destruir.sh cortó antes de terminar.** Ver \"Apagar un ambiente\" en el README de infra/."
  fi
}
trap avisar_si_corta EXIT

iniciar "$AMBIENTE"

listar_recursos
if [ ! -s "$CD_DIR/recursos.txt" ]; then
  resumen "- El estado está vacío: no hay nada que destruir."
  exit 0
fi

# Cualquier SHA válido sirve para destruir. Si el ambiente quedó a medio crear y no tiene la
# salida, se usa el de esta corrida.
SHA="$(sha_desplegado)"
SHA="${SHA:-${CD_SHA:-}}"
if ! sha_valido "$SHA"; then
  error "No hay un SHA para pasarle a Terraform: ni el del último apply ni CD_SHA."
  avisado=1
  resumen "- **$AMBIENTE quedó prendido: no había un SHA para destruirlo.** Ver \"Apagar un ambiente\" en el README de infra/."
  exit 1
fi
VARS=("-var-file=envs/$AMBIENTE.tfvars" "-var=image_tag=$SHA")

if [ "$AMBIENTE" = prod ]; then
  VARS+=("-var=deletion_protection=false")
  # Solo los que están en el estado: con -target, uno que no está se crearía.
  objetivos=()
  for recurso in module.data.aws_db_instance.this aws_lb.this; do
    if en_el_estado "$recurso"; then objetivos+=("-target=$recurso"); fi
  done
  if [ ${#objetivos[@]} -gt 0 ]; then
    echo "::group::Apagar la protección contra borrado"
    if ! tf apply -no-color -auto-approve -lock-timeout=5m "${VARS[@]}" "${objetivos[@]}"; then
      aviso "No se pudo apagar la protección contra borrado: el destroy corre igual, y puede fallar."
    fi
    echo "::endgroup::"
  fi
fi

echo "::group::terraform destroy ($AMBIENTE)"
if ! tf destroy -no-color -auto-approve -lock-timeout=5m "${VARS[@]}"; then
  echo "::endgroup::"
  error "Falló el destroy de $AMBIENTE: el ambiente sigue prendido y gastando crédito."
  avisado=1
  resumen "- **$AMBIENTE quedó prendido: falló el destroy.** Ver \"Apagar un ambiente\" en el README de infra/."
  exit 1
fi
echo "::endgroup::"
resumen "- **$AMBIENTE destruido.**"
if [ "$AMBIENTE" = prod ]; then
  resumen "- Queda el snapshot final de la base: se borra a mano cuando ya no sirve (README de infra/)."
fi
