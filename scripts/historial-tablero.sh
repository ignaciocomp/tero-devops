#!/usr/bin/env bash
# Reconstruye el historial del tablero (GitHub Project #2) con la API de GitHub.
# Solo lee: no mueve tarjetas ni toca issues ni PRs.
#
# Uso:
#   bash scripts/historial-tablero.sh ["AAAA-MM-DD HH:MM" ...]
#
# Imprime los issues del tablero, cada evento (entrada al tablero, cambio de
# columna, cierre), cuántos issues había en cada columna en los momentos
# pedidos y ahora, y los PRs con las fechas en que se abrieron y se mergearon.
# Las horas son de Uruguay (UTC-3), como las muestra la web de GitHub desde acá.
#
# Necesita gh con el scope "read:project", que alcanza porque solo lee:
#   gh auth refresh -s read:project
set -euo pipefail

# Fijos a propósito: en un clon con el remoto de la cátedra, gh resolvería otro repo.
DUENO=ignaciocomp
REPO=tero-devops
PROYECTO=2

# Que la fecha exista, no solo el formato: "2026-11-31 10:00" tiene buena forma.
fecha_existe() {
  local a=$((10#${1:0:4})) m=$((10#${1:5:2})) d=$((10#${1:8:2})) h=$((10#${1:11:2})) mi=$((10#${1:14:2}))
  local dias=(31 28 31 30 31 30 31 31 30 31 30 31)
  if (( a % 4 == 0 && (a % 100 != 0 || a % 400 == 0) )); then dias[1]=29; fi
  (( m >= 1 && m <= 12 && d >= 1 && d <= dias[m - 1] && h <= 23 && mi <= 59 ))
}

cortes=""
for c in "$@"; do
  if [[ ! $c =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}$ ]] || ! fecha_existe "$c"; then
    echo "Fecha inválida: '$c'. Formato: \"AAAA-MM-DD HH:MM\", en hora de Uruguay, y una fecha que exista." >&2
    exit 2
  fi
  cortes+="${cortes:+,}\"$c\""
done

consulta_tablero='
query($dueno: String!, $proyecto: Int!) {
  user(login: $dueno) {
    projectV2(number: $proyecto) {
      field(name: "Status") { ... on ProjectV2SingleSelectField { options { name } } }
      items(first: 100, archivedStates: [ARCHIVED, NOT_ARCHIVED]) {
        pageInfo { hasNextPage }
        nodes {
          type isArchived
          columna: fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { name } }
          content {
            ... on Issue {
              number title state
              assignees(first: 5) { nodes { login } }
              labels(first: 10) { nodes { name } }
              timelineItems(first: 100, itemTypes: [ADDED_TO_PROJECT_V2_EVENT, REMOVED_FROM_PROJECT_V2_EVENT,
                  PROJECT_V2_ITEM_STATUS_CHANGED_EVENT, CLOSED_EVENT, REOPENED_EVENT]) {
                pageInfo { hasNextPage }
                nodes {
                  __typename
                  ... on AddedToProjectV2Event { createdAt actor { login } project { number } }
                  ... on RemovedFromProjectV2Event { createdAt actor { login } project { number } }
                  ... on ProjectV2ItemStatusChangedEvent { createdAt actor { login } previousStatus status project { number } }
                  ... on ClosedEvent { createdAt actor { login } closer { ... on PullRequest { number } ... on Commit { abbreviatedOid } } }
                  ... on ReopenedEvent { createdAt actor { login } }
                }
              }
            }
          }
        }
      }
    }
  }
}'

# El estado en un momento sale de repetir los eventos hasta ese minuto:
# la última entrada o salida del tablero, el último cambio de columna y el último cierre o reapertura.
jq_tablero='
def uy: fromdateiso8601 - 10800 | strftime("%Y-%m-%d %H:%M");
def ultimo(f): map(select(f)) | sort_by(.createdAt) | last;
def estado($c):
  [.eventos[] | select((.createdAt | uy) <= $c)]
  | { en_tablero: (ultimo(.__typename == "AddedToProjectV2Event" or .__typename == "RemovedFromProjectV2Event")
                   | .__typename == "AddedToProjectV2Event"),
      columna: (ultimo(.__typename == "ProjectV2ItemStatusChangedEvent") | .status // "(sin columna)"),
      cerrado: (ultimo(.__typename == "ClosedEvent" or .__typename == "ReopenedEvent")
                | .__typename == "ClosedEvent") };
.data.user.projectV2
| if .items.pageInfo.hasNextPage or any(.items.nodes[]; .content.timelineItems.pageInfo.hasNextPage)
  then error("Hay más de 100 tarjetas o de 100 eventos en un issue: el script no pagina.") else . end
| if any(.items.nodes[]; .type != "ISSUE")
  then error("Hay tarjetas que no son issues (\([.items.nodes[] | select(.type != "ISSUE") | .type] | unique | join(", "))): el script solo cuenta issues. Convertilas en issue o sacalas del tablero.")
  else . end
| [.field.options[].name] as $columnas
| (now - 10800 | strftime("%Y-%m-%d %H:%M")) as $ahora
| [ .items.nodes[] | {
      n: .content.number, titulo: .content.title, actual: (.columna.name // "(sin columna)"),
      archivada: .isArchived, cerrado_ahora: (.content.state == "CLOSED"),
      responsables: ([.content.assignees.nodes[].login] | join(",")),
      etiquetas: ([.content.labels.nodes[].name] | join(",")),
      eventos: [ .content.timelineItems.nodes | to_entries[] | .value + {orden: .key}
                 | select(.project == null or .project.number == $proyecto) ] } ] | sort_by(.n) as $issues
| "== Issues del tablero (\($issues | length)): columna actual, responsable, etiquetas y título",
  ($issues[] | ["#\(.n)", .actual + (if .archivada then " (archivada)" else "" end), .responsables, .etiquetas, .titulo] | @tsv),
  "",
  "== Eventos, en hora de Uruguay (UTC-3)",
  ( [$issues[] | .n as $n | .eventos[] | . + {n: $n}] | sort_by(.createdAt, .n, .orden)[]
    | [ (.createdAt | uy), "#\(.n)",
        ( if .__typename == "AddedToProjectV2Event" then "entra al tablero"
          elif .__typename == "RemovedFromProjectV2Event" then "sale del tablero"
          elif .__typename == "ProjectV2ItemStatusChangedEvent"
          then "\(if (.previousStatus // "") == "" then "(sin columna)" else .previousStatus end) -> \(.status)"
          elif .__typename == "ClosedEvent"
          then "se cierra" + ( if .closer.number then " con el PR #\(.closer.number)"
                               elif .closer.abbreviatedOid then " con el commit \(.closer.abbreviatedOid)"
                               else " a mano" end )
          else "se reabre" end ),
        (.actor.login // "-") ] | @tsv ),
  "",
  "== Issues por columna en cada momento",
  (["momento", $columnas[], "total", "cerrados", "cerrados fuera de Hecho"] | @tsv),
  ( ($cortes + [$ahora])[] as $c
    | [$issues[] | estado($c) + {n}] as $estados
    | [$estados[] | select(.en_tablero)] as $t
    | [ (if $c == $ahora then "\($c) (ahora)" else $c end),
        ($columnas[] as $col | [$t[] | select(.columna == $col)] | length),
        ($t | length),
        ([$t[] | select(.cerrado)] | length),
        ([$t[] | select(.cerrado and .columna != "Hecho") | "#\(.n)"] | join(" ")) ] | @tsv ),
  "",
  ( [ $issues[] | estado($ahora) as $e
      | select(($e.en_tablero | not) or $e.columna != .actual or $e.cerrado != .cerrado_ahora) | "#\(.n)" ] as $distintos
    | if $distintos == []
      then "Control: lo reconstruido para ahora coincide con la columna y con el estado (abierto o cerrado) de las \($issues | length) tarjetas."
      else "Control: lo reconstruido NO coincide con la columna o el estado de \($distintos | join(" "))." end ),
  ( [$issues[] | select(.archivada) | "#\(.n)"] as $archivadas
    | if $archivadas == [] then empty
      else "Ojo, tarjetas archivadas: \($archivadas | join(" ")). No se ven en las vistas ni en las capturas, pero se cuentan." end )'

consulta_prs='
query($dueno: String!, $repo: String!) {
  repository(owner: $dueno, name: $repo) {
    pullRequests(first: 100, orderBy: {field: CREATED_AT, direction: ASC}) {
      pageInfo { hasNextPage }
      nodes { number title state createdAt mergedAt body }
    }
  }
}'

jq_prs='
def uy: fromdateiso8601 - 10800 | strftime("%Y-%m-%d %H:%M");
.data.repository.pullRequests
| if .pageInfo.hasNextPage then error("Hay más de 100 PRs: el script no pagina.") else . end
| "== PRs, en hora de Uruguay: cuándo se abrieron, cuándo se mergearon y qué issues nombran",
  (["pr", "estado", "abierto", "mergeado", "referencias", "título"] | @tsv),
  ( .nodes[]
    | [ "#\(.number)", .state, (.createdAt | uy), (if .mergedAt then (.mergedAt | uy) else "-" end),
        ([.body // "" | scan("(?i)(?:refs|closes|fixes|resolves) #[0-9]+")] | join(", ")),
        .title ] | @tsv )'

gh api graphql -F dueno="$DUENO" -F proyecto="$PROYECTO" -f query="$consulta_tablero" \
  --jq "[$cortes] as \$cortes | $PROYECTO as \$proyecto | $jq_tablero"
echo
gh api graphql -F dueno="$DUENO" -F repo="$REPO" -f query="$consulta_prs" --jq "$jq_prs"
