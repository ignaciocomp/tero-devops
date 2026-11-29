#!/usr/bin/env bash
# Destruye Test o Prod al final de una corrida del CD, para cuidar el crédito del lab (ADR 0007).
# Es "Apagar un ambiente" del README de infra/, sin pasos a mano.
#
# Uso: bash scripts/cd/destruir.sh <test|prod>
#
# Dev no se destruye acá: se pausa (pausar.sh). En Prod, primero se apaga la protección contra
# borrado con un apply que no redespliega nada (el mismo SHA), y después se destruye. RDS deja el
# snapshot final de Prod (tero-prod-final-<sufijo>), que se borra a mano cuando ya no sirve.
source "$(dirname "$0")/lib.sh"

AMBIENTE="${1:-}"
case "$AMBIENTE" in
  test | prod) ;;
  *) error "destruir.sh es para test o prod, no para '$AMBIENTE'."; exit 2 ;;
esac

resumen "## Destruir $AMBIENTE"
resumen ""
iniciar "$AMBIENTE"

if ! tf state list -no-color 2>/dev/null | grep -q .; then
  resumen "- El estado está vacío: no hay nada que destruir."
  exit 0
fi

# Cualquier SHA válido sirve para destruir. Si el ambiente quedó a medio crear y no tiene la
# salida, se usa el de esta corrida.
SHA="$(sha_desplegado)"
SHA="${SHA:-${CD_SHA:-}}"
if ! sha_valido "$SHA"; then
  error "No hay un SHA para pasarle a Terraform: ni el desplegado ni CD_SHA."
  exit 1
fi
VARS=("-var-file=envs/$AMBIENTE.tfvars" "-var=image_tag=$SHA")

if [ "$AMBIENTE" = prod ]; then
  VARS+=("-var=deletion_protection=false")
  echo "::group::Apagar la protección contra borrado"
  tf apply -no-color -auto-approve "${VARS[@]}"
  echo "::endgroup::"
fi

echo "::group::terraform destroy ($AMBIENTE)"
tf destroy -no-color -auto-approve "${VARS[@]}"
echo "::endgroup::"
resumen "- **$AMBIENTE destruido.**"
if [ "$AMBIENTE" = prod ]; then
  resumen "- Queda el snapshot final de la base: se borra a mano cuando ya no sirve (README de infra/)."
fi
