# shellcheck shell=bash
# Funciones comunes del CD (.github/workflows/cd.yml). Las cargan desplegar.sh, destruir.sh y
# pausar.sh con "source". Decisiones: docs/adr/0007-cd.md
#
# Terraform y el CLI de AWS corren en contenedores con versión y digest fijos, como las
# herramientas del CI. Las credenciales llegan por el entorno (AWS_ACCESS_KEY_ID,
# AWS_SECRET_ACCESS_KEY y AWS_SESSION_TOKEN, de los secrets del repo): -e NOMBRE pasa el valor sin
# que aparezca en la línea de comandos.
set -euo pipefail

: "${TERRAFORM_IMAGE:?falta TERRAFORM_IMAGE}"
: "${AWS_CLI_IMAGE:?falta AWS_CLI_IMAGE}"
export AWS_REGION="${AWS_REGION:-us-east-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"

REPO_DIR="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel)}"
# Archivos de trabajo del CD (planes, el tfvars de la fase 1). Dentro del repo, porque es lo que
# ve el contenedor de Terraform; git los ignora.
CD_DIR="$REPO_DIR/infra/.cd"
mkdir -p "$CD_DIR"
RESUMEN="${GITHUB_STEP_SUMMARY:-/dev/null}"

_credenciales=(-e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN -e AWS_REGION -e AWS_DEFAULT_REGION)

# terraform, desde infra/, con el repo entero montado: infra/alertas.tf arma el zip de la Lambda
# con serverless/alertas/src/alertas.py.
tf() {
  docker run --rm -i --user "$(id -u):$(id -g)" -e HOME=/tmp -e TF_IN_AUTOMATION=1 -e TF_INPUT=0 \
    "${_credenciales[@]}" -v "$REPO_DIR:/repo" -w /repo/infra "$TERRAFORM_IMAGE" "$@"
}

# aws, sin paginador y en JSON salvo que se pida otra cosa.
aws() {
  docker run --rm -i -e HOME=/tmp -e AWS_PAGER= "${_credenciales[@]}" "$AWS_CLI_IMAGE" "$@"
}

aviso() { echo "::notice::$*"; }
error() { echo "::error::$*"; }
resumen() { echo "$*" >> "$RESUMEN"; }

sha_valido() { [[ "${1:-}" =~ ^[0-9a-f]{40}$ ]]; }

ambiente_valido() {
  case "${1:-}" in
    dev | test | prod) ;;
    *) error "Ambiente inválido: '${1:-}'. Tiene que ser dev, test o prod."; exit 2 ;;
  esac
}

# init contra el estado del ambiente, en el bucket del lab (tero-tfstate-<cuenta>, ver el README
# de infra/). -lockfile=readonly: los providers tienen que coincidir con el lock file.
iniciar() {
  local ambiente="$1" cuenta
  cuenta="$(aws sts get-caller-identity --query Account --output text)"
  if ! [[ "$cuenta" =~ ^[0-9]{12}$ ]]; then
    error "No se pudo leer la cuenta de AWS: ¿están cargados los secrets de la sesión del lab, y no vencieron?"
    exit 1
  fi
  echo "::group::terraform init ($ambiente)"
  tf init -reconfigure -no-color -lockfile=readonly \
    -backend-config="backends/$ambiente.s3.tfbackend" -backend-config="bucket=tero-tfstate-$cuenta"
  echo "::endgroup::"
}

# true si el ambiente ya existe: el estado tiene la base.
existe() {
  tf state list -no-color 2>/dev/null | grep -q '^module\.data\.aws_db_instance\.'
}

# El SHA desplegado ahora, o vacío si el ambiente no existe o la salida no es un SHA.
sha_desplegado() {
  local sha
  sha="$(tf output -raw image_tag 2>/dev/null || true)"
  if sha_valido "$sha"; then echo "$sha"; fi
}

# El identificador y el estado de la base del ambiente, por su endpoint.
estado_base() {
  local direccion="$1"
  aws rds describe-db-instances --output text \
    --query "DBInstances[?Endpoint.Address=='$direccion'] | [0].[DBInstanceIdentifier, DBInstanceStatus]"
}
