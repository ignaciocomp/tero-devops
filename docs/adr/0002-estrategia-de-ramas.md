# ADR 0002: Estrategia de ramas: GitHub Flow

- **Estado:** aceptada
- **Fecha:** 2026-11-22
- **Actualización (2026-11-28):** los checks del CI pasan a ser obligatorios en la protección de `main` (issue #16).
- **Actualización (2026-11-28):** `Terraform (fmt, validate y pruebas)` (del #55) y `Lambda de alertas (pytest)` (issue #29) se suman a los checks obligatorios. La protección los exige desde que entra a `main` el PR de la Lambda: antes, el de la Lambda frenaría a los PRs que no lo tienen.
- **Actualización (2026-12-02):** `Calidad (SonarQube Cloud)` (issue #20) se suma a los checks obligatorios cuando el dueño active SonarQube Cloud, con el comando del README, en "Activar SonarQube Cloud". Antes pasa sin analizar, así que como obligatorio no frenaría nada.
- **Relacionada con:** el requisito de control de versiones de la entrega (estrategia de ramas justificada, PRs con revisión entre integrantes y ramas protegidas) y la observación 5 de la auditoría: "no hay forma de saber qué versión se está ejecutando ni de repetir un despliegue de la misma manera dos veces".

## Contexto

- Somos dos personas y cada una lleva una parte distinta (aplicación y CI por un lado, infraestructura por el otro). Cada cambio lo revisa la otra persona.
- Entregamos de forma continua: cada bloque de trabajo es chico y entra a `main` en uno o dos días.
- Los ambientes Dev, Test y Prod no dependen de ramas. El pipeline construye las imágenes de cada commit de `main`, las etiqueta con su SHA y promueve esa misma imagen de Dev a Test y a Prod si pasa los controles.
- La letra pide una estrategia definida y justificada, al menos dos PRs con comentarios de revisión, y que ninguna rama se fusione sin la aprobación de alguien distinto al autor.
- Los PR #1, #2 y #3 ya se trabajaron así, pero la estrategia no estaba escrita.

## Decisión

Usamos **GitHub Flow**: una sola rama de larga vida, `main`, que siempre se puede desplegar, y ramas cortas por cambio que entran por pull request.

| Regla | Cómo se aplica |
|---|---|
| `main` protegida | PR obligatorio, 1 aprobación de alguien distinto al autor, todas las conversaciones resueltas y los checks obligatorios del CI en verde. Cada push nuevo descarta la aprobación anterior, y quien hizo el último push no puede aprobar. Sin force push ni borrado, también para administradores. |
| Una rama por bloque | Sale de `main` actualizada, vive pocos días y lleva un prefijo según el tipo de cambio (ver [CONTRIBUTING.md](../../CONTRIBUTING.md)). |
| Revisión real | Comentarios en líneas concretas. El autor responde y corrige con commits nuevos; después de pedir revisión no se reescribe la historia de la rama. |
| Merge commit | Se fusiona con "Create a merge commit": en `main` queda un commit "Merge pull request #N" por PR, con la historia de la rama. Así se ve qué entró en cada PR y se puede revertir un PR entero. |
| Versiones por SHA | Cada commit de `main` genera imágenes con su SHA como tag, y esa misma imagen se promueve entre ambientes. No hay ramas de release. |
| Arreglos urgentes | Igual que cualquier cambio: rama `fix/...` desde `main`, PR revisado y merge. Si se rompe producción, primero se vuelve atrás sin merge (ver la sección siguiente). |
| Controles automáticos | Seis jobs del CI son checks obligatorios de la protección de `main` (issue #16): `Secretos (Gitleaks)`, `SAST y calidad (Semgrep)`, `Dependencias (Trivy fs)`, `Terraform (fmt, validate y pruebas)`, `Lambda de alertas (pytest)` e `Imágenes (build, escaneo, prueba de humo y Newman)`. Con uno en rojo, o sin terminar, GitHub no deja mergear. `Publicar en GHCR` y `Resumen` no son obligatorios: el primero corre solo en `main`, y el segundo informa, pero no falla. `Calidad (SonarQube Cloud)` se vuelve obligatorio cuando el dueño active SonarQube Cloud (README, "Activar SonarQube Cloud"). No exigimos que la rama esté al día con `main` (ver "Consecuencias"). |

### Si se rompe producción y la otra persona no está

La protección de `main` no tiene excepciones, ni para administradores: nadie puede mergear solo. Para salir del paso no hace falta un merge:

1. Se vuelve a desplegar la imagen del último SHA que funcionaba. Cada commit de `main` deja sus imágenes en el registry con el SHA como tag, así que volver atrás no toca el código ni la rama.
2. El arreglo entra después por PR, con una rama `fix/...` o con `git revert` del merge commit, cuando la otra persona pueda revisarlo.

## Alternativas consideradas

- **Git Flow** (`main`, `develop`, `feature/*`, `release/*`, `hotfix/*`). Está pensado para versiones planificadas y varias líneas de desarrollo en paralelo. Con dos personas y entrega continua suma dos ramas de larga vida y merges dobles sin beneficio. Además, nuestras "versiones" ya son el SHA que se promueve entre ambientes.
- **Trunk-Based Development con feature flags.** Commits directos o ramas de horas contra `main`, con flags para esconder lo que no está terminado. Necesita una infraestructura de flags que Tero no tiene y deja menos lugar a la revisión por PR, que es justamente la evidencia que pide la letra.
- **Ramas por ambiente** (`dev`, `test`, `prod`). Mezclan el código con el estado de cada ambiente, obligan a hacer merges para promover y permiten que un ambiente corra un código distinto del que se revisó. Promover la misma imagen por SHA es más simple y se puede verificar.
- **Squash merge o rebase merge.** El squash deja un solo commit por PR y pierde los commits de la revisión (por ejemplo, las tres correcciones del PR #3) y quién hizo cada uno. El rebase reescribe los SHA de la rama. Preferimos el merge commit.

## Consecuencias

- `main` tiene que estar siempre desplegable. El CI corre en cada PR y frena el merge si falla alguno de los seis checks obligatorios. No exigimos que la rama esté al día con `main` antes de mergear: como cada push descarta la aprobación, habría que volver a aprobar cada PR cada vez que entra otro. El costo es que el CI prueba la rama y no el resultado del merge. Por eso, cuando dos PRs tocan los mismos archivos, el segundo se prueba mergeado con `main` antes de mergearlo, como el #43 después del #45.
- Cada cambio deja evidencia de revisión: el PR, los comentarios, las respuestas y la aprobación.
- Las ramas tienen que ser cortas. Si una vive mucho, aparecen conflictos; se resuelven con `git merge origin/main` dentro de la rama, sin rebase ni force push.
- Sin ramas de release, la versión que corre en cada ambiente se conoce por el SHA de la imagen desplegada.
- El botón "Revert" de GitHub crea una rama que deshace el PR: se usa solo a propósito, y también entra por PR.

## Evidencia

- Los PR #1 (credenciales), #2 (imágenes) y #3 (puertos) entraron con merge commit: `7557228`, `11e37c1` y `5f19eae`.
- El [PR #44](https://github.com/ignaciocomp/tero-devops/pull/44) (base de Terraform, de Franco, revisado por Nacho) tiene 16 comentarios de revisión en líneas, cada uno con la respuesta del autor. De esa revisión salieron los issues #47 a #50.
- El [PR #41](https://github.com/ignaciocomp/tero-devops/pull/41) (el CI, de Nacho, revisado por Franco) tiene 4 comentarios de revisión en líneas, cada uno con la respuesta del autor.
- El PR #3 tiene 9 comentarios de revisión en líneas. El revisor sumó 3 commits de corrección, que el autor revisó y probó, y todas las conversaciones se resolvieron antes del merge.
- En el #57, el #58, el #59 y el #60, Nacho pidió cambios dos veces antes de aprobar.
- Los 33 PRs mergeados hasta el #74 tienen la aprobación del otro integrante: Franco aprobó los 21 de Nacho y Nacho, los 12 de Franco. El #52 se cerró sin mergear, a propósito.
- La protección de `main` se puede consultar con `gh api repos/ignaciocomp/tero-devops/branches/main/protection`, y los checks obligatorios con `--jq .required_status_checks`. La API pide ser admin del repo.
- Salida al 4/12: `required_approving_review_count` 1, `dismiss_stale_reviews` true, `require_last_push_approval` true (quien hizo el último push no puede aprobar), `enforce_admins` true, `required_conversation_resolution` true, `allow_force_pushes` false y `allow_deletions` false. Los checks obligatorios son los seis de la tabla de arriba.
- Diagrama: [docs/diagramas/ramas.md](../diagramas/ramas.md).
