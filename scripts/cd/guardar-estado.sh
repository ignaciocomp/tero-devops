#!/usr/bin/env bash
# Cifra infra/errored.tfstate para subirlo como artifact (cd.yml, con un día de retención). Lo deja
# Terraform cuando un apply o un destroy no pudo guardar el estado en S3, por ejemplo porque venció
# la sesión del lab. Sin ese archivo, lo que creó el apply cortado queda fuera del estado y sigue
# gastando. Se cifra porque el repo es público: no trae contraseñas (son write-only), pero sí la
# cuenta y los recursos.
#
# Uso: CLAVE_ESTADO=... bash scripts/cd/guardar-estado.sh
#
# Para descifrarlo (README de infra/, "Si la sesión vence en medio de un apply"):
#   openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -in errored.tfstate.enc -out errored.tfstate \
#     -pass env:CLAVE_ESTADO
set -euo pipefail

REPO_DIR="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel)}"
ORIGEN="$REPO_DIR/infra/errored.tfstate"
DESTINO="${RUNNER_TEMP:-$REPO_DIR/infra/.cd}/estado"

if [ ! -s "$ORIGEN" ]; then
  echo "No hay errored.tfstate: no hay nada que guardar."
  exit 0
fi
if [ -z "${CLAVE_ESTADO:-}" ]; then
  echo "::error::Falta el secret CLAVE_ESTADO: el errored.tfstate no se guardó y se pierde con el job. Ver el README de infra/, \"Si la sesión vence en medio de un apply\"."
  exit 1
fi

mkdir -p "$DESTINO"
openssl enc -aes-256-cbc -pbkdf2 -iter 600000 -salt -in "$ORIGEN" -out "$DESTINO/errored.tfstate.enc" \
  -pass env:CLAVE_ESTADO
echo "::warning::Un apply no pudo guardar el estado: quedó cifrado en el artifact de esta corrida, por un día."
{
  echo "## Estado sin guardar"
  echo ""
  echo "- **Un apply o un destroy no pudo guardar el estado en S3.** El \`errored.tfstate\` quedó cifrado en el artifact \`estado-*\` de esta corrida, por un día. Ver \"Si la sesión vence en medio de un apply\" en el README de infra/."
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
