#!/usr/bin/env bash
# Arma el zip de la entrega (#39): el repositorio con todo su historial, la documentación en PDF y
# las capturas del tablero. Clona GitHub, así que entra lo que está ahí (main, las otras ramas y
# los tags), no lo que hay en esta copia: se corre después del congelamiento.
#
# Uso, desde Git Bash, en Windows:
#   bash scripts/entrega/armar-zip.sh [carpeta-de-salida]
#
# Sin carpeta, deja el zip en ~/tero-entrega, fuera del repo. Necesita git, gh logueado, node,
# Microsoft Edge, Docker levantado (Gitleaks corre en un contenedor, como en el CI) y el tar.exe
# de Windows. Si algo falla, corta y deja la carpeta de trabajo para revisarla.
# Qué entra y por qué: scripts/entrega/README.md
set -euo pipefail

REPO=ignaciocomp/tero-devops
URL="https://github.com/$REPO"
ZIP=tero-devops-entrega.zip
# Los 40 MB de la letra, contados de la forma más estricta: no sabemos cómo los cuenta Gestión.
LIMITE=40000000
# Los documentos del equipo que pasan a PDF. src/ no tiene ninguno: es el código de la app, y
# nunca tuvo un README. La plantilla de .github/ no es un documento: es el formulario de cada PR.
DOCUMENTOS=(README.md CONTRIBUTING.md ':(glob)docs/**/*.md' ':(glob)infra/**/README.md'
  ':(glob)serverless/**/README.md' ':(glob)tests/**/README.md' ':(glob)scripts/**/README.md')
DIR_SCRIPT="$(cd "$(dirname "$0")" && pwd)"
SECONDS=0

uso() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; }
error() {
  echo "ERROR: $*" >&2
  exit 1
}
paso() { printf '\n== %s\n' "$*"; }
mb() { awk -v b="$1" 'BEGIN { printf "%.1f MB", b / 1000000 }' | tr . ,; }
# Un PDF completo: empieza con %PDF- y termina con %%EOF.
es_pdf() { [ -s "$1" ] && [ "$(head -c 5 "$1")" = '%PDF-' ] && tail -c 1024 "$1" | grep -aq '%%EOF'; }
# Una ruta como texto literal de PowerShell, entre comillas simples.
literal_ps() { printf "'%s'" "${1//\'/\'\'}"; }

case "${1:-}" in
  -h | --help | --ayuda)
    uso
    exit 0
    ;;
  -*)
    uso >&2
    exit 2
    ;;
esac
if [ $# -gt 1 ]; then
  uso >&2
  exit 2
fi

command -v cygpath > /dev/null || error "Es para Git Bash, en Windows: usa Edge, el tar.exe de Windows y PowerShell."
for programa in git gh node docker powershell.exe diff; do
  command -v "$programa" > /dev/null || error "No encuentro $programa en el PATH."
done
gh auth status > /dev/null 2>&1 || error "gh no está logueado: corré gh auth login."
docker info > /dev/null 2>&1 || error "Docker no responde: levantá Docker Desktop. Gitleaks corre en un contenedor, como en el CI."
TAR="$(cygpath -u "${SYSTEMROOT:-C:\\Windows}")/System32/tar.exe"
[ -x "$TAR" ] || error "No encuentro el tar.exe de Windows en $TAR."
if [ -z "${EDGE:-}" ]; then
  for EDGE in "/c/Program Files (x86)/Microsoft/Edge/Application/msedge.exe" \
    "/c/Program Files/Microsoft/Edge/Application/msedge.exe"; do
    if [ -x "$EDGE" ]; then break; fi
  done
fi
[ -x "$EDGE" ] || error "No encuentro Microsoft Edge. Si está en otro lado: EDGE=/ruta/a/msedge.exe bash $0"

# Fuera del repo: adentro, el clon y el zip quedarían como archivos sin versionar.
SALIDA="$(cygpath -au "${1:-$HOME/tero-entrega}")"
REPO_LOCAL="$(git -C "$DIR_SCRIPT" rev-parse --show-toplevel 2> /dev/null || true)"
if [ -n "$REPO_LOCAL" ]; then
  salida_min="$(cygpath -am "$SALIDA" | tr '[:upper:]' '[:lower:]')/"
  repo_min="$(cygpath -am "$REPO_LOCAL" | tr '[:upper:]' '[:lower:]')/"
  [[ "$salida_min" != "$repo_min"* ]] || error "La carpeta de salida tiene que estar fuera del repo: $(cygpath -w "$SALIDA")"
fi
mkdir -p "$SALIDA"

TRABAJO="$(mktemp -d "${TMPDIR:-/tmp}/tero-entrega.XXXXXX")"
CONTENIDO="$TRABAJO/contenido" # lo que va en el zip
CLON="$CONTENIDO/tero-devops"
GITLEAKS_PID=
GITLEAKS_CONTENEDOR="tero-entrega-gitleaks-$$"
PARCIAL= # la copia a medio hacer en la carpeta de salida
terminar() {
  local estado=$?
  if [ -n "$GITLEAKS_PID" ]; then
    # Matar el cliente de docker no para el contenedor: seguiría revisando el historial.
    kill "$GITLEAKS_PID" 2> /dev/null || true
    MSYS_NO_PATHCONV=1 docker rm -f "$GITLEAKS_CONTENEDOR" > /dev/null 2>&1 || true
  fi
  if [ -n "$PARCIAL" ]; then rm -f "$PARCIAL"; fi
  if [ "$estado" -eq 0 ]; then
    rm -rf "$TRABAJO" 2> /dev/null || echo "AVISO: no se pudo borrar la carpeta de trabajo, $(cygpath -w "$TRABAJO")." >&2
  else
    echo "La carpeta de trabajo quedó en $(cygpath -w "$TRABAJO"), para ver qué falló." >&2
  fi
}
trap terminar EXIT

# Lo que nunca tiene que entrar, según .gitignore: el .env, los mails de las alarmas, el estado y
# los planes de Terraform, las dependencias y los archivos de trabajo del CD y de la Lambda.
prohibidos() {
  find "$1" -name .git -prune -o \( -name .env -o \( -name '.env.*' ! -name .env.example \) \
    -o -name alarmas.auto.tfvars -o -name '*.tfstate' -o -name '*.tfstate.*' -o -name '*.tfplan' \
    -o -name node_modules -o -name .terraform -o -path '*/infra/.cd' -o -path '*/infra/.build' \) -print
}

paso "1/5 Clonando $URL"
mkdir -p "$CONTENIDO"
# Con LF, como lo guarda git. Con core.autocrlf=true, lo normal en Windows, quedaría con CRLF, y
# en una máquina sin esa opción git status mostraría todos los archivos cambiados.
git -c core.autocrlf=false -c core.eol=lf clone --quiet "$URL" "$CLON"
# Sin el mantenimiento automático: el fetch lo larga en segundo plano, escribe un commit-graph en
# .git mientras sigue el script, y el zip cambia de una corrida a otra.
git -C "$CLON" -c maintenance.auto=false fetch --quiet --tags origin
# Las otras ramas, también como ramas locales: así aparecen en git branch, no solo con -a.
git -C "$CLON" for-each-ref --format='%(refname:lstrip=3)' refs/remotes/origin > "$TRABAJO/ramas"
while IFS= read -r rama; do
  if [ "$rama" != HEAD ] && [ "$rama" != main ]; then
    git -C "$CLON" branch --quiet --track "$rama" "origin/$rama"
  fi
done < "$TRABAJO/ramas"
# Los reflogs guardan el nombre y el mail de git de quien clonó, y no le sirven a nadie más.
rm -rf "$CLON/.git/logs" "$CLON/.git/FETCH_HEAD"

# Cada rama y cada tag de GitHub, con el mismo commit en el clon.
git ls-remote "$URL" 'refs/heads/*' 'refs/tags/*' > "$TRABAJO/github"
ramas=0
tags=0
while read -r sha ref; do
  case "$ref" in
    *'^{}') continue ;;
    refs/heads/*)
      local_ref="refs/remotes/origin/${ref#refs/heads/}"
      ramas=$((ramas + 1))
      ;;
    *)
      local_ref="$ref"
      tags=$((tags + 1))
      ;;
  esac
  [ "$(git -C "$CLON" rev-parse --verify --quiet "$local_ref" || true)" = "$sha" ] ||
    error "El clon no tiene $ref como en GitHub. ¿Alguien hizo push mientras se clonaba? Corrélo de nuevo."
done < "$TRABAJO/github"
SHA="$(git -C "$CLON" rev-parse HEAD)"
COMMIT="$(git -C "$CLON" log -1 --format='%h (%cs)')"
COMMITS="$(git -C "$CLON" rev-list --all --count)"
echo "  main en $COMMIT, $COMMITS commits, $ramas ramas y $tags tags: lo mismo que en GitHub"

encontrados="$(prohibidos "$CLON")"
[ -z "$encontrados" ] || error "El clon trae archivos que no pueden entrar al zip: $encontrados"
# Y nada versionado que ignore .gitignore (subido con git add -f). Solo .gitignore: el ignore
# global de quien corre el script podría tener archivos que el repo sí versiona.
ignorados="$(git -C "$CLON" ls-files -ci --exclude-per-directory=.gitignore)"
[ -z "$ignorados" ] || error "El clon trae archivos versionados que ignora .gitignore: $(head -n 5 <<< "$ignorados")"

# Gitleaks revisa todo el historial, con la imagen y la configuración del CI, mientras se arman
# los PDF: tarda más de un minuto. El clon se monta de solo lectura. Con safe.directory, git
# acepta el clon aunque el contenedor lo vea con otro dueño, como en Linux o con otra
# configuración de Docker (ver docs/informes/seguridad.md): si no, Gitleaks no revisaría nada y
# saldría igual con 0.
GITLEAKS_IMAGE="$(sed -n 's/^  GITLEAKS_IMAGE: *//p' "$CLON/.github/workflows/ci.yml" | tr -d '\r' | head -n 1)"
[ -n "$GITLEAKS_IMAGE" ] || error "No encontré GITLEAKS_IMAGE en .github/workflows/ci.yml."
gitleaks_docker=(--rm -v "$(cygpath -w "$CLON"):/repo:ro" -w /repo
  -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0=/repo)
MSYS_NO_PATHCONV=1 docker run "${gitleaks_docker[@]}" --name "$GITLEAKS_CONTENEDOR" "$GITLEAKS_IMAGE" git \
  --config .gitleaks.toml --gitleaks-ignore-path .gitleaksignore --ignore-gitleaks-allow --redact \
  --no-banner --no-color --exit-code 1 . > "$TRABAJO/gitleaks.log" 2>&1 &
GITLEAKS_PID=$!
echo "  Gitleaks revisa el historial en segundo plano"

paso "2/5 Pasando los documentos a PDF"
git -C "$CLON" ls-files -z -- "${DOCUMENTOS[@]}" > "$TRABAJO/documentos"
mapfile -d '' -t docs < "$TRABAJO/documentos"
[ "${#docs[@]}" -gt 0 ] || error "No encontré ningún documento para pasar a PDF."
git -C "$CLON" ls-files -z > "$TRABAJO/archivos"
git -C "$CLON" rev-parse --short HEAD > "$TRABAJO/commit" # el del pie
echo "$SHA" > "$TRABAJO/sha"                              # el de los links a GitHub
JS="$DIR_SCRIPT/html-para-pdf.js"
node "$JS" markdown "$(cygpath -m "$CLON")" "$(cygpath -m "$TRABAJO")" "${docs[@]}"
echo "  HTML de ${#docs[@]} documentos, con la API de Markdown de GitHub"
for doc in "${docs[@]}"; do
  mkdir -p "$(dirname "$TRABAJO/api/$doc")"
  gh api markdown -f mode=gfm -f "context=$REPO" -F "text=@$(cygpath -m "$TRABAJO/md/$doc")" \
    > "$TRABAJO/api/${doc%.md}.html" || error "La API de GitHub no pudo convertir $doc."
done
node "$JS" html "$(cygpath -m "$CLON")" "$(cygpath -m "$TRABAJO")" "${docs[@]}"
# Edge sin interfaz, con un perfil propio: no toca el del usuario, aunque Edge esté abierto.
edge=(--headless --disable-gpu --no-first-run --no-default-browser-check --disable-extensions
  --no-pdf-header-footer "--user-data-dir=$(cygpath -w "$TRABAJO/perfil-edge")")
n=0
for doc in "${docs[@]}"; do
  n=$((n + 1))
  pdf="$CONTENIDO/documentacion/${doc%.md}.pdf"
  mkdir -p "$(dirname "$pdf")"
  printf '  [%2d/%d] documentacion/%s\n' "$n" "${#docs[@]}" "${doc%.md}.pdf"
  MSYS_NO_PATHCONV=1 "$EDGE" "${edge[@]}" "--print-to-pdf=$(cygpath -w "$pdf")" \
    "$(cygpath -w "$TRABAJO/html/${doc%.md}.html")" > "$TRABAJO/edge.log" 2>&1 || true
  es_pdf "$pdf" || error "Edge no pudo imprimir $doc. Lo que dijo está en $(cygpath -w "$TRABAJO/edge.log")."
done

paso "3/5 Juntando las capturas del tablero"
shopt -s nullglob
capturas=("$CLON"/docs/gestion/*.png)
shopt -u nullglob
[ "${#capturas[@]}" -gt 0 ] || error "No hay capturas del tablero en docs/gestion/."
mkdir -p "$CONTENIDO/capturas-del-tablero"
cp "${capturas[@]}" "$CONTENIDO/capturas-del-tablero/"
for captura in "${capturas[@]}"; do echo "  capturas-del-tablero/${captura##*/}"; done
# Cada una tiene que estar también en el PDF de docs/gestion, como pide el #38. El anexo suma las
# imágenes que el documento enlaza: la que no enlaza no llega al PDF.
for captura in "${capturas[@]#"$CLON/"}"; do
  grep -Fxq "docs/gestion/README.md"$'\t'"$captura" "$TRABAJO/imagenes" ||
    error "$captura no está en el PDF de docs/gestion/README.md: el documento no la enlaza. Sumala a la tabla de capturas."
done
echo "  Todas están también en el PDF de docs/gestion/README.md"
# La letra pide capturas de al menos tres momentos. Cuenta la fecha del nombre, que fija
# docs/gestion/README.md (tablero-AAAA-MM-DD.png): las dos vistas del mismo día son un momento.
fechas=()
for captura in "${capturas[@]##*/}"; do
  [[ "$captura" =~ ^tablero-([0-9]{4}-[0-9]{2}-[0-9]{2}) ]] || continue
  [[ " ${fechas[*]} " == *" ${BASH_REMATCH[1]} "* ]] || fechas+=("${BASH_REMATCH[1]}")
done
printf -v momentos '%s, ' "${fechas[@]}"
echo "  De ${#fechas[@]} momentos, por la fecha del nombre: ${momentos%, }"

paso "4/5 Armando el zip"
# El zip se arma y se prueba en la carpeta de trabajo: a la de salida llega solo si pasa todo.
zip_armado="$TRABAJO/$ZIP"
MSYS_NO_PATHCONV=1 "$TAR" -a -c -f "$(cygpath -w "$zip_armado")" -C "$(cygpath -w "$CONTENIDO")" \
  tero-devops documentacion capturas-del-tablero
tamano="$(stat -c %s "$zip_armado")"
echo "  $ZIP: $(mb "$tamano")"

paso "5/5 Verificando el zip"
[ "$tamano" -le "$LIMITE" ] ||
  error "El zip pesa $tamano bytes ($(mb "$tamano")), y la letra pide 40 MB como máximo: 40.000.000 bytes."
echo "  Pesa $(mb "$tamano"), de 40 MB"

# Se extrae con PowerShell (otra implementación de zip que la de tar.exe), como en otra máquina.
extraido="$TRABAJO/extraido"
mkdir -p "$extraido"
MSYS_NO_PATHCONV=1 powershell.exe -NoProfile -NonInteractive -Command \
  "\$ProgressPreference = 'SilentlyContinue'; \$ErrorActionPreference = 'Stop'; Expand-Archive -LiteralPath $(literal_ps "$(cygpath -w "$zip_armado")") -DestinationPath $(literal_ps "$(cygpath -w "$extraido")")" ||
  error "PowerShell no pudo extraer el zip."
diff -r -q "$CONTENIDO" "$extraido" > "$TRABAJO/diferencias" 2>&1 ||
  error "Lo extraído no es igual a lo que entró al zip: $(head -n 5 "$TRABAJO/diferencias")"
raiz="$(find "$extraido" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | tr '\n' ' ')"
[ "$raiz" = "capturas-del-tablero documentacion tero-devops " ] || error "El zip tiene otras cosas en la raíz: $raiz"
echo "  Se extrae con PowerShell, y lo extraído es igual, archivo por archivo, a lo que entró"

repo="$extraido/tero-devops"
# Con --ignored, también los archivos sin versionar que ignora .gitignore: no tiene que haber ninguno.
for autocrlf in false true; do
  cambios="$(git -C "$repo" -c core.autocrlf="$autocrlf" status --porcelain --untracked-files=all --ignored)" ||
    error "git status falló en la copia extraída."
  [ -z "$cambios" ] || error "git status no está limpio en la copia extraída (core.autocrlf=$autocrlf): $(head -n 5 <<< "$cambios")"
done
git -C "$repo" fsck --full --no-progress > "$TRABAJO/fsck.log" 2>&1 ||
  error "git fsck encontró errores en la copia extraída: $(head -n 5 "$TRABAJO/fsck.log")"
[ "$(git -C "$repo" rev-parse main)" = "$SHA" ] || error "En la copia extraída, main no está en $SHA."
commits_extraido="$(git -C "$repo" rev-list --all --count)"
[ "$commits_extraido" = "$COMMITS" ] || error "La copia extraída tiene $commits_extraido commits, y el clon $COMMITS."
echo "  git status limpio (con core.autocrlf en false y en true) y git fsck sin errores"
echo "  main en $COMMIT y $COMMITS commits, como en el clon"

for doc in "${docs[@]}"; do
  es_pdf "$extraido/documentacion/${doc%.md}.pdf" || error "Falta el PDF de $doc, o está incompleto."
done
pdfs="$(find "$extraido/documentacion" -type f | wc -l)"
[ "$pdfs" -eq "${#docs[@]}" ] || error "documentacion/ tiene $pdfs archivos, y los documentos son ${#docs[@]}."
echo "  $pdfs PDF, uno por documento"

encontrados="$(prohibidos "$extraido")"
[ -z "$encontrados" ] || error "El zip trae archivos que no pueden entrar: $encontrados"
[ "$(git -C "$repo" config --get remote.origin.url)" = "$URL" ] ||
  error "El remoto del repo no es $URL: podría llevar credenciales."
[ ! -e "$repo/.git/logs" ] || error "El repo del zip tiene reflogs, con el mail de quien lo clonó."
echo "  Sin .env ni nada que ignore .gitignore, y el remoto sin credenciales"
if ! wait "$GITLEAKS_PID"; then
  GITLEAKS_PID=
  error "Gitleaks encontró secretos, o no pudo correr: $(tail -n 20 "$TRABAJO/gitleaks.log")"
fi
GITLEAKS_PID=
# Gitleaks sale con 0 aunque git falle: deja una línea ERR y revisa menos commits, o ninguno.
# Tiene que revisar cada commit que cambia alguna línea de texto, aunque solo borre líneas: los
# merges, los binarios, los archivos borrados o vacíos y los que solo cambian de nombre o de
# permisos no le traen nada. Se cuentan con el mismo git log que corre Gitleaks, en la misma
# imagen: así no cambia por la configuración de git de quien corre el script.
if grep -q ' ERR ' "$TRABAJO/gitleaks.log"; then
  error "Gitleaks no pudo revisar el historial: $(grep ' ERR ' "$TRABAJO/gitleaks.log" | head -n 5)"
fi
revisados="$(sed -n 's/.* \([0-9][0-9]*\) commits scanned.*/\1/p' "$TRABAJO/gitleaks.log")"
esperados="$(MSYS_NO_PATHCONV=1 docker run "${gitleaks_docker[@]}" --entrypoint git "$GITLEAKS_IMAGE" \
  log --all --full-history --diff-filter=tuxdb --numstat --format=@%H |
  awk '/^@/ { commit = $0; next } $1 ~ /^[0-9]+$/ && $1 + $2 > 0 && commit != contado { contado = commit; n++ } END { print n + 0 }')" ||
  error "No pude contar los commits del historial con la imagen de Gitleaks."
[ "$revisados" = "$esperados" ] ||
  error "Gitleaks revisó ${revisados:-0} commits, y los que cambian texto son $esperados: $(tail -n 5 "$TRABAJO/gitleaks.log")"
echo "  Gitleaks, con la configuración del CI: sin hallazgos en los $revisados commits que cambian texto"

# A la carpeta de salida, que puede estar en otro disco, el zip llega primero con otro nombre: si
# la copia se corta, no queda un zip trunco con el nombre del bueno. El SHA-256 del resumen dice
# cuál es, si en la carpeta queda el de una corrida anterior.
sha256="$(sha256sum "$zip_armado" | cut -d ' ' -f 1)"
PARCIAL="$SALIDA/.$ZIP.parcial"
cp -f "$zip_armado" "$PARCIAL"
[ "$(sha256sum "$PARCIAL" | cut -d ' ' -f 1)" = "$sha256" ] ||
  error "La copia en $(cygpath -w "$SALIDA") no es igual al zip armado."
mv -f "$PARCIAL" "$SALIDA/$ZIP"
PARCIAL=
paso "Listo, en $((SECONDS / 60)) min $((SECONDS % 60)) s"
echo "  $(cygpath -w "$SALIDA/$ZIP"): $(mb "$tamano"), de 40 MB"
echo "  SHA-256: $sha256"
echo "  tero-devops/: el repo con .git, main en $COMMIT, $COMMITS commits, $ramas ramas y $tags tags"
echo "  documentacion/: ${#docs[@]} PDF, uno por documento"
echo "  capturas-del-tablero/: ${#capturas[@]} capturas, de ${#fechas[@]} momentos, todas en el PDF de docs/gestion"
if [ "${#fechas[@]}" -lt 3 ]; then
  echo "AVISO: la letra pide capturas del tablero de al menos tres momentos, y son de ${#fechas[@]}. Si es el zip final, falta la de cierre (#38) en main." >&2
fi
# Los avisos de los PDF salen en el medio del paso 2: acá se repiten, para que no se pierdan.
if [ -s "$TRABAJO/avisos" ]; then
  echo "AVISO: hubo avisos al pasar los documentos a PDF. Los PDF se arman igual, pero conviene corregir los documentos:" >&2
  sed 's/^/  /' "$TRABAJO/avisos" >&2
fi
echo "Antes de subirlo, abrí documentacion/docs/gestion/README.pdf y fijate que el anexo, al final, tenga la captura de cierre."
