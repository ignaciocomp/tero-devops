# shellcheck shell=bash
# Funciones comunes del CD (.github/workflows/cd.yml). Las cargan desplegar.sh, destruir.sh y
# pausar.sh con "source". Decisiones: docs/adr/0007-cd.md
#
# Terraform y el CLI de AWS corren en contenedores con versión y digest fijos, como las
# herramientas del CI. Las credenciales llegan por el entorno (AWS_ACCESS_KEY_ID,
# AWS_SECRET_ACCESS_KEY y AWS_SESSION_TOKEN, de los secrets de cada environment, o de la terminal
# si se corre a mano): -e NOMBRE pasa el valor sin que aparezca en la línea de comandos.
set -euo pipefail

REPO_DIR="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel)}"

# Las imágenes salen de cd.yml si no vienen en el entorno: así los scripts también corren sueltos
# (por ejemplo, pausar.sh al terminar una sesión) con las mismas versiones que el CD.
_imagen_de_cd() {
  sed -n "s/^  $1: *//p" "$REPO_DIR/.github/workflows/cd.yml" | tr -d '\r' | head -n 1
}
TERRAFORM_IMAGE="${TERRAFORM_IMAGE:-$(_imagen_de_cd TERRAFORM_IMAGE)}"
AWS_CLI_IMAGE="${AWS_CLI_IMAGE:-$(_imagen_de_cd AWS_CLI_IMAGE)}"
: "${TERRAFORM_IMAGE:?falta TERRAFORM_IMAGE}"
: "${AWS_CLI_IMAGE:?falta AWS_CLI_IMAGE}"
export AWS_REGION="${AWS_REGION:-us-east-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"

# Archivos de trabajo del CD (planes, el tfvars de la fase 1, la lista del estado). Dentro del
# repo, porque es lo que ve el contenedor de Terraform; git los ignora.
CD_DIR="$REPO_DIR/infra/.cd"
mkdir -p "$CD_DIR"
RESUMEN="${GITHUB_STEP_SUMMARY:-/dev/null}"

# TF_VAR_alarm_emails llega solo si está definida (ver cargar_mails): si no, docker no la pasa.
_credenciales=(-e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN -e AWS_REGION
  -e AWS_DEFAULT_REGION -e TF_VAR_alarm_emails)

# terraform, desde infra/, con el repo entero montado: infra/alertas.tf arma el zip de la Lambda
# con serverless/alertas/src/alertas.py.
#
# MSYS_NO_PATHCONV=1 va solo en cada docker run: en Git Bash, sin eso, -w /repo/infra y HOME=/tmp
# le llegan a docker como rutas de Windows y el contenedor no arranca. En Linux no cambia nada.
tf() {
  MSYS_NO_PATHCONV=1 docker run --rm -i --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -e TF_IN_AUTOMATION=1 -e TF_INPUT=0 "${_credenciales[@]}" -v "$REPO_DIR:/repo" -w /repo/infra \
    "$TERRAFORM_IMAGE" "$@"
}

# aws, sin paginador y en JSON salvo que se pida otra cosa.
aws() {
  MSYS_NO_PATHCONV=1 docker run --rm -i -e HOME=/tmp -e AWS_PAGER= "${_credenciales[@]}" \
    "$AWS_CLI_IMAGE" "$@"
}

aviso() { echo "::notice::$*"; }
error() { echo "::error::$*"; }
resumen() { echo "$*" >> "$RESUMEN"; }
# Que un valor no aparezca en el log, que es público. Fuera de Actions no hace nada.
ocultar() { if [ -n "${1:-}" ] && [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::add-mask::$1"; fi; }

sha_valido() { [[ "${1:-}" =~ ^[0-9a-f]{40}$ ]]; }

ambiente_valido() {
  case "${1:-}" in
    dev | test | prod) ;;
    *) error "Ambiente inválido: '${1:-}'. Tiene que ser dev, test o prod."; exit 2 ;;
  esac
}

# Los mails de las alarmas, del secret ALARM_EMAILS (una lista en JSON). Sin ellos, el apply borra
# las suscripciones, porque infra/alarmas.auto.tfvars no está en el runner. GitHub enmascara el
# secret entero, pero no cada mail de la lista: por eso se enmascara uno por uno. Cada mail se
# valida con la misma regex que infra/variables.tf, así uno mal escrito corta acá y no en el plan,
# después de arrancar la base.
cargar_mails() {
  : "${ALARM_EMAILS:?falta el secret ALARM_EMAILS: sin él, el apply borra las suscripciones de las alarmas}"
  local mails mail
  if ! mails="$(jq -er 'if type == "array" and length > 0 and all(.[]; type == "string" and test("^[^@ ]+@[^@ ]+[.][^@ ]+$")) then .[] else error("") end' <<< "$ALARM_EMAILS" 2> /dev/null)"; then
    error "ALARM_EMAILS tiene que ser una lista en JSON de mails válidos, por ejemplo [\"nombre@dominio.com\"], con los mismos de infra/alarmas.auto.tfvars."
    exit 2
  fi
  while IFS= read -r mail; do ocultar "$mail"; done <<< "$mails"
  export TF_VAR_alarm_emails="$ALARM_EMAILS"
}

# init contra el estado del ambiente, en el bucket del lab (tero-tfstate-<cuenta>, ver el README
# de infra/). -lockfile=readonly: los providers tienen que coincidir con el lock file.
iniciar() {
  local ambiente="$1" cuenta
  # Con set -e, un error de sts cortaría con el mensaje crudo: se captura para dar el propio, con
  # el error de abajo (no siempre es la sesión: puede ser, por ejemplo, el pull de la imagen). Va
  # sin números de 12 dígitos, porque la cuenta todavía no está enmascarada.
  if ! cuenta="$(aws sts get-caller-identity --query Account --output text 2> "$CD_DIR/sts.err")" ||
    ! [[ "$cuenta" =~ ^[0-9]{12}$ ]]; then
    error "No se pudo leer la cuenta de AWS: ¿están cargados los secrets de la sesión del lab, y no vencieron? $(sed -E 's/[0-9]{12}/<cuenta>/g' "$CD_DIR/sts.err" | tr '\r\n' '  ')"
    exit 1
  fi
  # La cuenta aparece en los ARN del plan.
  ocultar "$cuenta"
  echo "::group::terraform init ($ambiente)"
  tf init -reconfigure -no-color -lockfile=readonly \
    -backend-config="backends/$ambiente.s3.tfbackend" -backend-config="bucket=tero-tfstate-$cuenta"
  echo "::endgroup::"
}

# Los recursos del estado, en $CD_DIR/recursos.txt (vacío si el ambiente nunca se creó). La lista
# va entera a un archivo y recién después se busca: con "state list | grep -q" y pipefail, docker
# puede salir con 1 si grep cierra el pipe antes de que termine de escribir, y el ambiente parece
# no existir. Si el estado no se puede leer, corta: no es lo mismo que "no hay estado".
listar_recursos() {
  if tf state list -no-color > "$CD_DIR/recursos.txt" 2> "$CD_DIR/recursos.err"; then
    ocultar_mails_del_estado
    return 0
  fi
  # Un ambiente que nunca se creó: state list sale con 1 y "No state file was found!".
  if grep -q 'No state file was found' "$CD_DIR/recursos.err"; then
    : > "$CD_DIR/recursos.txt"
    return 0
  fi
  error "No se pudo leer el estado: $(tr '\n' ' ' < "$CD_DIR/recursos.err")"
  exit 1
}

# Los mails son la clave de cada suscripción, así que el plan y el destroy los muestran. Además de
# los de ALARM_EMAILS (cargar_mails), se enmascaran los que ya están en el estado: cubre un secret
# que falta o no es válido, y un mail que se sacó de la lista.
ocultar_mails_del_estado() {
  local mail
  while IFS= read -r mail; do ocultar "$mail"; done <<< "$(
    sed -n 's/^aws_sns_topic_subscription\.email\["\(.*\)"\]$/\1/p' "$CD_DIR/recursos.txt"
  )"
}

# true si el recurso está en la última lista leída.
en_el_estado() { grep -qxF "$1" "$CD_DIR/recursos.txt"; }

# true si el ambiente ya existe: el estado tiene la base. Vuelve a leer el estado.
existe() {
  listar_recursos
  en_el_estado 'module.data.aws_db_instance.this'
}

# El SHA del último apply, o vacío si el ambiente no existe o la salida no es un SHA. Es el del
# último apply aunque haya fallado: no prueba que sea el que corre.
sha_desplegado() {
  local sha
  sha="$(tf output -raw image_tag 2> /dev/null || true)"
  if sha_valido "$sha"; then echo "$sha"; fi
}

# El identificador y el estado de la base del ambiente, por su endpoint.
estado_base() {
  local direccion="$1"
  aws rds describe-db-instances --output text \
    --query "DBInstances[?Endpoint.Address=='$direccion'] | [0].[DBInstanceIdentifier, DBInstanceStatus]"
}
