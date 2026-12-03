# Runbook: diagnosticar un pipeline que falló

## Cuándo se usa

- Una corrida del CI o del CD terminó en rojo, o quedó cancelada.
- Un PR no se puede mergear porque un check obligatorio falló o no terminó.
- En la defensa, en "Resolver": el auditor muestra una corrida que falló y hay que diagnosticarla en voz alta.

Si el despliegue anduvo y después se rompe algo en el ambiente, es el runbook de la alarma que sonó: [5xx](alarma-5xx.md), [memoria](alarma-memoria.md) o [la Lambda de alertas](alarma-lambda-alertas.md).

## Qué corre en cada pipeline

```text
CI, .github/workflows/ci.yml: en cada PR y en cada push a main
  secretos ──────┐
  sast ──────────┼──> imagenes ──> publicar (solo en push a main)
  dependencias ──┘
  infra, lambda y calidad: en paralelo, sin depender de ningún otro job
  resumen: siempre, al final

CD, .github/workflows/cd.yml: a mano, desde main, con un SHA
  verificar ──> dev ──> test ──> prod (con aprobación)
                │        │         │
                pausar   destruir  destruir
```

- **Seis jobs del CI son checks obligatorios de `main`:** `Secretos (Gitleaks)`, `SAST y calidad (Semgrep)`, `Dependencias (Trivy fs)`, `Terraform (fmt, validate y pruebas)`, `Lambda de alertas (pytest)` e `Imágenes (build, escaneo, prueba de humo y Newman)`. `Publicar en GHCR` y `Resumen` no lo son ([ADR 0002](../adr/0002-estrategia-de-ramas.md)). `Calidad (SonarQube Cloud)` se suma cuando el dueño active SonarQube Cloud (README, "Activar SonarQube Cloud").
- **Un job que espera a otro no corre si ese falla.** Con un gate de seguridad en rojo, `imagenes` aparece como "no corrió". En el CD, si falla Dev, Test y Prod no corren.
- **Las decisiones y los umbrales** están en el [ADR 0003](../adr/0003-ci-y-quality-gates.md) (CI) y en el [ADR 0007](../adr/0007-cd.md) (CD).

## Primeros minutos: qué falló y dónde se ve

1. **Ubicá la corrida.** En la pestaña Actions, o desde la terminal:

   ```bash
   gh run list --workflow ci.yml --repo ignaciocomp/tero-devops --limit 5
   gh run list --workflow cd.yml --repo ignaciocomp/tero-devops --limit 5
   gh pr checks <número de PR> --required --repo ignaciocomp/tero-devops
   ```

2. **Leé el resumen** de la corrida (pestaña Summary):
   - **CI:** al final, la tabla "Resumen de CI" dice el commit, qué disparó la corrida y cómo terminó cada gate: `pasó`, `**falló**`, `no corrió` o `cancelado`. Arriba, cada job deja su detalle: la tabla de Semgrep, la salida de Trivy, las fallas de Newman, los pasos de Terraform, las últimas líneas de pytest, el resultado de SonarQube Cloud con su link y las imágenes publicadas.
   - **CD:** una sección por job. En la de cada ambiente: con qué imágenes y qué infra corrió, el SHA del último apply, la línea de cada plan, cuántas aserciones de Newman pasaron, el resultado y si hubo rollback. Después, la pausa de Dev, el destroy de Test y Prod y, si un apply se cortó, "Estado sin guardar".
   - **`cancelado`** es normal en un PR: un push nuevo cancela la corrida anterior. Mirá la más nueva. En `main` pasa si entra otro merge mientras uno espera detrás del que corre: el que esperaba se cancela (ADR 0003, como con el #58), ese commit queda sin el CI en verde y el CD no lo acepta. Se despliega un merge posterior.
3. **Abrí el primer paso en rojo** del job en rojo. Los `::error::` del workflow y de los scripts dicen el motivo: aparecen como anotaciones en la página de la corrida y en el log. Lo que explica la causa suele estar justo arriba. Desde la terminal:

   ```bash
   gh run view <id> --log-failed --repo ignaciocomp/tero-devops
   ```

4. **En el CD, primero lo que gasta o vence:** una línea en negrita con "quedó prendido" o "puede haber quedado prendido", o la sección "Estado sin guardar". Van antes que la causa: un ambiente prendido gasta crédito, y el artifact del estado dura un día (ver "Al final: pausar, destruir y el estado").
5. **Decidí de qué lado está la causa:** el código del PR, la configuración (secrets, credenciales o environments) o algo de afuera. Hay fallas sin cambios en el código (ADR 0003, "Consecuencias"). Si no respondió un registry (el de Terraform, el de npm o el de Semgrep) o no bajó la base de Trivy, se arregla volviendo a correr. Si la base de Trivy trae una CVE nueva con parche, o un pack de Semgrep trae una regla nueva, volver a correr da lo mismo: va un PR, aunque el cambio no la haya traído. Lo demás, también con un PR.

**Los artifacts**, para el detalle. Se bajan con `gh run download <id> -n <artifact> --repo ignaciocomp/tero-devops`:

| Artifact | De dónde | Qué trae | Dura |
|---|---|---|---|
| `semgrep` | CI, job `sast` | El JSON de Semgrep, con cada hallazgo | 30 días |
| `newman` | CI, job `imagenes` | El reporte JUnit de Newman | 30 días |
| `imagenes` | CI, solo en push a `main` | Los tar de las seis imágenes, para `publicar` | 1 día |
| `newman-<ambiente>` | CD | Los JUnit de Newman del ambiente, y el del rollback si hubo | 30 días |
| `estado-<ambiente>` | CD | El `errored.tfstate` cifrado, si un apply o un destroy se cortó | 1 día |

No se suben el reporte de Gitleaks, porque sus hallazgos están en el log con los valores tapados, ni el JSON de Newman, porque trae los cuerpos de las respuestas.

## Qué hacer en el CI

Volver a correr sirve solo cuando algo de afuera no respondió: desde la página de la corrida, o con `gh run rerun <id> --failed --repo ignaciocomp/tero-devops`. Un gate que falla por el código, o por una CVE o una regla nueva, no cambia por volver a correrlo.

### Secretos (Gitleaks)

Falla con cualquier hallazgo que no esté en `.gitleaksignore`. Escanea todo el historial: el commit que trajo el valor sigue fallando aunque otro commit lo saque.

| Lo que ves | Causa probable | Qué hacer |
|---|---|---|
| "Hallazgos en todo el historial: N" en el resumen, y cada hallazgo en el log, con la regla, el archivo, el commit y el fingerprint | Una contraseña escrita en el compose, en `.env.example` o como valor por defecto en el código (las reglas propias de `.gitleaks.toml`), o un token que reconocen las reglas por defecto | Runbook [Rotar una credencial](rotar-una-credencial.md), "Si Gitleaks encuentra una credencial en un PR": si es real, se rota primero, y recién después va el fingerprint a `.gitleaksignore` |
| Vuelven hallazgos de `56fd8cb`, que ya estaban en `.gitleaksignore` | Una entrada que se borró o se cambió. Si pasa en una corrida local en Windows, también puede ser el archivo con CRLF: los fingerprints no coinciden (`.gitattributes`) | Comparar el archivo con el de `main` |
| "Hallazgos en todo el historial: sin reporte" | Gitleaks no llegó a escanear | El error está en el log del paso |

### SAST y calidad (Semgrep)

Falla con un hallazgo ERROR, CRITICAL o HIGH (gate de seguridad), o con más WARNING o MEDIUM que `SEMGREP_MAX_WARNINGS`, hoy 1 (quality gate). La tabla del resumen lista cada hallazgo con su severidad, su regla y su ubicación, y el artifact `semgrep` trae el JSON.

| Lo que ves | Causa probable | Qué hacer |
|---|---|---|
| `Semgrep: N hallazgos ERROR/CRITICAL/HIGH (el máximo es 0)` | Un problema de seguridad nuevo en el código | Corregirlo. Si es un falso positivo, `nosemgrep: <regla>` en esa línea, con un comentario que explique por qué. Si es un riesgo aceptado, además su ADR y su fila en la tabla del [informe de análisis estático](../informes/analisis-estatico.md) (ADR 0003, "Cómo se maneja una excepción") |
| `Semgrep: N hallazgos WARNING/MEDIUM (el máximo es 1)` | Un WARNING o MEDIUM nuevo | Lo mismo. El umbral es un trinquete: no se sube |
| Hallazgos nuevos en un PR que no tocó ese código | Cambiaron los packs del registry, que se bajan en cada corrida, sin versión fija | Se ajusta con un PR, igual que un hallazgo propio |
| Falla el paso "Semgrep", no el gate | Semgrep no pudo correr, por ejemplo porque no bajaron las reglas | El error está en el log. Si es el registry, volver a correr |

"Archivos que Semgrep no pudo analizar del todo" no corta el build: es informativo.

### Dependencias (Trivy fs)

Falla con una vulnerabilidad CRITICAL o HIGH que **tiene parche**, salvo que esté en `.trivyignore`. La salida de Trivy queda en el resumen, en "Dependencias: gate". El informe que sigue, con las que no tienen parche, nunca corta el build.

| Lo que ves | Causa probable | Qué hacer |
|---|---|---|
| Una CVE con su versión corregida en la tabla del gate | Una dependencia vulnerable: nueva en el PR, o recién publicada en la base de Trivy, que aparece sin cambios en el código | Subir la dependencia en su archivo (`go.mod`, `package-lock.json`, `yarn.lock` o `requirements.txt`). Si el parche no se puede aplicar todavía, una entrada en `.trivyignore`, con justificación y vencimiento corto (ADR 0003) |
| Falla "Bajar la base de vulnerabilidades" | Trivy no pudo bajar su base | No es el código: volver a correr |

Las que no tienen parche no van en `.trivyignore`: se registran en el [informe de seguridad](../informes/seguridad.md), y el gate avisa solo cuando sale el parche.

### Terraform (fmt, validate y pruebas)

El resumen tiene una tabla con cada paso: `init`, `fmt -check`, `validate` y `terraform test` con el `.tfvars` de cada ambiente. Si falla uno, sigue con los demás, salvo `init`. En el log, cada comando va en su grupo.

| Paso en rojo | Causa probable | Qué hacer |
|---|---|---|
| `init` | Un provider que no coincide con `.terraform.lock.hcl` (`-lockfile=readonly`), o `registry.terraform.io` que no respondió | Si es el registry, volver a correr. Si es el lock, va actualizado en el mismo PR que cambia el provider |
| `fmt -check` | Un `.tf` sin formato: el log muestra el diff | `terraform fmt -recursive` en `infra/` |
| `validate` | Un error de configuración | El mensaje dice el archivo y la línea |
| `test` | Una prueba de `infra/tests` que falla: por ejemplo, una regla de Prod aflojada en `envs/prod.tfvars`, una variable inválida, o que falte `serverless/alertas/src/alertas.py` | El log dice qué prueba y qué condición fallaron. Se repite sin AWS con "Pruebas sin AWS" del [README de `infra/`](../../infra/README.md) |

### Lambda de alertas (pytest)

El resumen muestra las últimas cinco líneas de pytest, y el log, la salida completa.

| Lo que ves | Causa probable | Qué hacer |
|---|---|---|
| Pruebas que fallan | Un cambio en `serverless/alertas` | Correrlas en local con el comando de "Las pruebas" del [README de la Lambda](../../serverless/alertas/README.md) |
| `FAIL Required test coverage of 93.0% not reached`, con todas las pruebas en verde | La cobertura bajó del mínimo de `serverless/alertas/.coveragerc`: código nuevo sin pruebas, o una prueba que se sacó | Sumar pruebas para las líneas de la columna `Missing` del reporte. El mínimo es un trinquete: no se baja |
| Falla `pip install`, antes de pytest | Una dependencia sin hash o con otro hash (`--require-hashes`), o sin wheel (`PIP_ONLY_BINARY`) | Corregir `serverless/alertas/tests/requirements.txt` |

### Calidad (SonarQube Cloud)

En un PR hacia `main`, falla si el código nuevo no pasa el quality gate de SonarQube Cloud, Sonar way. En un push a `main` no espera el gate: falla solo si el análisis no se pudo subir. Con SonarQube Cloud activado (`SONARQUBE_ACTIVO` en `true`, en el `env` del workflow), falla también si no le llega el token. El resumen dice qué pasó y trae el link al análisis, con cada condición y cada hallazgo. Los umbrales están en el [informe de análisis estático](../informes/analisis-estatico.md#sonarqube-cloud).

| Lo que ves | Causa probable | Qué hacer |
|---|---|---|
| `QUALITY GATE STATUS: FAILED` en el log, y "**no pasó** el quality gate" en el resumen | El código nuevo del PR trae un bug, una vulnerabilidad, un hotspot sin revisar, más deuda técnica que la nota A o más de 3 % de duplicación | El link del resumen dice qué condición falló y dónde. Corregirlo en el PR. Un hotspot se revisa en SonarQube Cloud (Safe, Fixed o Acknowledged), y un falso positivo se marca ahí, siempre explicado en el PR (ADR 0003, "Cómo se maneja una excepción"). Después, volver a correr el job |
| `You are running CI analysis while Automatic Analysis is enabled` | Automatic Analysis quedó prendido en el proyecto | Apagarlo (README, "Activar SonarQube Cloud", paso 3) y volver a correr el job |
| `Project not found` o `Not authorized` | Las claves de `sonar-project.properties` no son las del proyecto, o el token venció o se borró | Comparar `sonar.organization` y `sonar.projectKey` con Information, en el proyecto. Si es el token, generar otro y cargarlo (README, "Activar SonarQube Cloud", paso 6) |
| `SonarQube Cloud está activado (SONARQUBE_ACTIVO), pero el job no recibió el secret SONAR_TOKEN`, en "Decidir si se analiza" | Se borró o se renombró el secret, o el PR es de Dependabot, que no recibe los secrets de Actions | Cargarlo (README, "Activar SonarQube Cloud", paso 6) y volver a correr el job. Para Dependabot, cargarlo también en sus secrets: `gh secret set SONAR_TOKEN --app dependabot --repo ignaciocomp/tero-devops`, y renovar los dos juntos |
| Falla sin llegar al gate, con un error de conexión, o después de esperarlo 5 minutos | SonarQube Cloud no respondió, o tardó en procesar el análisis | No es el código: volver a correr el job |
| Falla en un push a `main` | Alguna de las de arriba, salvo el gate, que en `main` no se espera | La corrida queda en rojo, y el CD no acepta ese SHA. Resolver la causa y volver a correr solo ese job: `gh run rerun <id> --failed`, si fue el único en rojo. Volver a correr todo el CI publicaría las imágenes de nuevo |
| En verde, con el aviso `SonarQube Cloud: no se analiza, porque ...` | Falta `SONAR_TOKEN`, el PR viene de un fork o no va a `main` | No es una falla: el motivo está en el resumen. Si dice que falta el token y SonarQube Cloud ya está activado, también falta `SONARQUBE_ACTIVO: "true"` en `ci.yml` (README, "Activar SonarQube Cloud", paso 10): cargar el token (paso 6) y sumar el cambio con un PR |

### Imágenes (build, escaneo, prueba de humo y Newman)

Corre solo si pasaron secretos, sast y dependencias. Mirá el primer paso en rojo:

| Paso en rojo | Lo que ves | Causa y qué hacer |
|---|---|---|
| Construir las seis imágenes | El error, en el grupo `docker build tero-<servicio>` del log | Un `Dockerfile`, una dependencia que no instala o una imagen base que no baja |
| Gate de imágenes | `Imágenes que no pasan el gate: tero-<servicio>`, y la tabla de Trivy de cada imagen en el resumen | Una CVE con parche en la imagen. Si es de una dependencia, igual que en "Dependencias". Si es de la imagen base, en carts el próximo build la trae por el `apt-get upgrade`, y en las distroless hay que esperar la imagen nueva: mientras tanto, `.trivyignore` con vencimiento corto (informe de seguridad, "Vulnerabilidades sin parche") |
| Levantar el stack con las imágenes escaneadas | compose no levanta, o `<servicio> corre <id> y no la imagen escaneada <id>` | El log del paso |
| Prueba de humo | `FALLA <prueba>: esperaba X, obtuve Y`, y al final `Resultado: N OK, M fallas` | "Diagnóstico si algo falló" muestra `docker compose ps -a` y los logs de los contenedores, con los valores del `.env` tapados. En local, `bash scripts/smoke-test.sh` con el stack levantado |
| Pruebas de integración (Newman) | "Aserciones que pasaron: X de Y" y la tabla de fallas en el resumen, y el JUnit en el artifact `newman` | Mirá la primera falla: las siguientes suelen ser consecuencia ([README de `tests/newman`](../../tests/newman/README.md), "Cómo se ve una falla") |
| Newman, sin reporte | "Newman terminó sin reporte (código N)" | npm no respondió: volver a correr |
| Newman, sin aserciones | `Newman no corrió ninguna aserción` | La colección quedó sin tests: revisar el cambio |

Newman corre aunque falle la prueba de humo, si el stack levantó: una sola corrida muestra las dos cosas.

### Publicar en GHCR

Corre solo en push a `main`, si pasaron los gates de seguridad y de imágenes. En un PR aparece salteado, y el resumen dice "no corresponde".

| Lo que ves | Causa probable | Qué hacer |
|---|---|---|
| Falla `sha256sum -c`, o `tero-<servicio>: se cargó ... y se esperaba ...` | Los tar no son los que escaneó y probó `imagenes` | No publicar eso: volver a correr el CI de ese commit |
| Falla el login o un `docker push`, por ejemplo con un `EOF` | GHCR, o un incidente de GitHub (githubstatus.com) | Volver a correr, salvo que ya se haya publicado un merge posterior (abajo) |

Mientras ese SHA no se publique, el CD no lo acepta. Volver a correr el CI de un commit de `main` construye las seis imágenes de nuevo y las sube con el mismo tag y otro digest (ADR 0007), y mueve `:main`: hacelo solo si la publicación de ese SHA falló y no se publicó ningún merge posterior. Si ya se publicó uno, volver a correr deja `:main` en un commit anterior: no se vuelve a correr, y se despliega el posterior. Pasó el 2026-12-02 con cda3c31 (ver "Cómo probarlo").

### Un check obligatorio que no termina

Pasó cuando un PR cambió el nombre del job de imágenes: los PRs abiertos quedaron esperando un check con el nombre nuevo, que sus corridas no tenían. Volver a correr no alcanzó: hizo falta un push o mergear `main` en cada uno ([lecciones aprendidas](../lecciones-aprendidas.md)). Los obligatorios de un PR se ven con `gh pr checks <número> --required`, y la protección, con el `gh api` de la evidencia del ADR 0002.

## Qué hacer en el CD

Para volver a intentar, conviene una corrida nueva (Actions > CD > Run workflow) antes que volver a correr un job: volver a correr usa el mismo commit de `main` que la corrida original, sin los arreglos que se hayan mergeado después.

### Verificar el SHA

No usa credenciales de AWS: si falla, no se tocó ningún ambiente.

| Error | Qué quiere decir | Qué hacer |
|---|---|---|
| `El SHA tiene que ser completo, de 40 caracteres en minúscula.` | Un SHA corto o con mayúsculas | `git rev-parse <corto>`, o `git log --first-parent --format='%H %s' origin/main` |
| `<sha> no es un commit de main.` | Un commit de una rama sin mergear | El SHA del merge en `main` |
| `<sha> no tiene una corrida del CI en verde en main: ...` | El CI del push a `main` de ese commit falló, no terminó o quedó cancelado. O es un commit de una rama ya mergeada y no el merge: está en `main`, pero nunca tuvo un CI de push a `main` | Esperar a que termine, ver qué falló (arriba) o desplegar un commit posterior con el CI en verde. Si es de una rama, el SHA del merge, de `git log --first-parent --format='%H %s' origin/main` |
| `En la corrida <id> del CI, Publicar en GHCR terminó en '...'.` | La publicación falló | "Publicar en GHCR", arriba |
| `No está ghcr.io/ignaciocomp/tero-<servicio>:<sha>` | Falta una imagen en GHCR, o el paquete dejó de ser público | [README de `infra/`](../../infra/README.md), "Imágenes" |
| "Verificar el SHA" salteado, y nada más corre | El CD se lanzó desde otra rama: corre solo desde `main` | Lanzarlo desde `main` |

### Dev, Test y Prod: el despliegue

Cada ambiente corre `scripts/cd/desplegar.sh`. Los primeros controles cortan antes de tocar nada. Después, el log va en grupos: `terraform init`, `terraform plan`, `terraform apply`, la fase 2 si el ambiente es nuevo, y `Newman`.

| Lo que ves | Qué quiere decir | Qué hacer |
|---|---|---|
| `falta el secret ALARM_EMAILS`, o `ALARM_EMAILS tiene que ser una lista en JSON de mails válidos, ...` | Falta el secret en ese environment, o tiene otro formato | Runbook [Rotar una credencial](rotar-una-credencial.md), "ALARM_EMAILS" |
| `Falta el secret CLAVE_ESTADO en el environment <ambiente>: ...` | Lo mismo, con `CLAVE_ESTADO` | Rotar una credencial, "CLAVE_ESTADO" |
| `No se pudo leer la cuenta de AWS: ¿están cargados los secrets de la sesión del lab, y no vencieron? ...` | Credenciales vencidas (`ExpiredToken`) o que faltan, o una imagen que no bajó: el error que sigue lo dice | Cargar las de una sesión nueva (Rotar una credencial) y lanzar otra corrida |
| Falla el grupo `terraform init (<ambiente>)`, con un error de que el bucket no existe | Las credenciales no son del lab de Nacho: el bucket lleva la cuenta en el nombre (`tero-tfstate-<cuenta>`) | Cargar las de una sesión del lab de Nacho (Rotar una credencial) y lanzar otra corrida |
| `No se pudo leer el estado: ...` | `terraform state list` falló, y no porque el ambiente no exista | El error que sigue |
| `Para probar el rollback, Dev tiene que tener desplegado otro SHA ...` | `probar_rollback` con el SHA que ya tiene Dev, o con Dev sin crear | Otro SHA, o antes una corrida normal |
| `La base <id> sigue en stopping después de 20 minutos.` | La base de Dev no terminó de pararse | Esperar a que diga `stopped` y lanzar otra corrida |
| "Falló el primer apply (fases 1 y 2)", con `ECS no lanzó la tarea de psql: ...` o `La tarea de psql terminó con '<código>'. ...` | La tarea que crea `catalogdb`, `cartdb` y `cart_items` no arrancó o falló | Su log está en `/tero/<ambiente>/catalog`, en los streams `db-init`. Test y Prod se destruyen al final, salvo con `mantener_test` o `mantener_prod`. En Dev, o en un Test o un Prod que no se destruyó, la próxima corrida ve la base y no la reintenta: la fase 2 va a mano ([README de `infra/`](../../infra/README.md), "Primer apply de un ambiente"), con la base arrancada si el CD pausó Dev (paso 5 de "Antes de empezar" del runbook [Volver a una versión anterior](volver-a-una-version-anterior.md)) |
| "Falló el apply" | Ver "Cuando falla un apply", abajo | |
| `La tienda no respondió en 5 minutos.` | Después del apply, el ALB no respondió en `/` | El estado de ui en ECS, como en el paso 4 del runbook de [5xx](alarma-5xx.md) |
| "Falló el gate de Newman", y "Newman (`<ambiente>`): pasaron X de Y aserciones" | La colección falló contra la tienda del ambiente | El grupo `Newman (<ambiente>)` del log trae la tabla de fallas, y el JUnit está en `newman-<ambiente>`. Mirá la primera falla. La URL de la tienda aparece tapada |

**Cuando falla un apply**, la causa está en el grupo `terraform apply` del log:

- **`ExpiredToken`:** la sesión venció en el medio. Seguramente hay un "Estado sin guardar": ver "Recuperar un estado sin guardar".
- **El lock del estado tomado:** quedó de una corrida cortada, o alguien está aplicando a mano. Se suelta con `terraform force-unlock`, solo después de comprobar que no hay otra corrida en curso (`gh run list --workflow cd.yml --status in_progress --repo ignaciocomp/tero-devops`) ni nadie aplicando (ADR 0007).
- **Un servicio que no llega a estable:** las tareas nuevas no arrancan, el circuit breaker de ECS vuelve atrás y el apply falla (`wait_for_steady_state`). Los eventos del servicio dicen por qué: la imagen no baja, el secreto no se lee o no pasa el health check. Con la base parada, tampoco arrancan (runbook [Volver a una versión anterior](volver-a-una-version-anterior.md), "Antes de empezar"):

  ```bash
  aws ecs describe-services --cluster tero-<ambiente> --services <servicio> \
    --query 'services[0].{deseadas:desiredCount,corriendo:runningCount,eventos:events[0:5].message}'
  ```

- **El lab niega algo:** el apply falla, y el rollback, que aplica el mismo `infra/`, falla igual ([README](../../README.md), "Antes de la primera corrida").
- **La cuota de Fargate:** con `mantener_prod` o con `pausar_dev` desmarcado, un despliegue de Prod puede pasarse de las 6 vCPU (ADR 0007).

### El rollback

Si el apply o Newman fallan y el ambiente ya tenía otro SHA, `desplegar.sh` vuelve a ese SHA con un plan y su apply, y lo prueba con Newman. El job termina en rojo igual, y el ambiente siguiente no corre. Vuelven las imágenes, no la infra: el `infra/` es siempre el de la punta de `main` (ADR 0007).

| En el resumen | Qué quiere decir | Qué hacer |
|---|---|---|
| "Rollback a `<sha>`: hecho, y Newman pasa." | El ambiente quedó con el SHA anterior, y anda | Buscar la causa en el SHA nuevo: un issue y un PR |
| "Rollback a `<sha>` aplicado, pero Newman falla también." | El problema no es el SHA: la infra, la base o los datos | Los runbooks de las alarmas, y el plan de la corrida |
| "Falló el apply del rollback a `<sha>`." | El ambiente quedó a mitad de camino | Runbook [Volver a una versión anterior](volver-a-una-version-anterior.md), "A mano, con Terraform" |
| "Sin rollback: `<ambiente>` no tenía otro SHA. ..." | El ambiente es nuevo (en una corrida normal, Test y Prod) o ya tenía este mismo SHA, por ejemplo al repetir una corrida o al rotar una clave con el SHA del último apply | El paso siguiente lo destruye (Test y Prod, salvo con `mantener_test` o `mantener_prod`) o lo pausa (Dev, salvo con `pausar_dev` desmarcado). Si ya tenía este SHA, la causa no es la imagen: buscala en el apply o en Newman |

Con `probar_rollback`, el gate de Dev falla a propósito (aviso "Prueba del rollback: ...") y el job termina en rojo aunque el rollback ande: lo que cuenta es la línea "Rollback a `<sha>`: hecho, y Newman pasa.".

### Al final: pausar, destruir y el estado

Estos pasos corren aunque el despliegue haya fallado (`always()`), también si el job se canceló o llegó al timeout.

| En el resumen | Qué quiere decir | Qué hacer |
|---|---|---|
| "`<ambiente>` quedó prendido: falló el destroy." | Test o Prod siguen gastando crédito | "Apagar un ambiente", del [README de `infra/`](../../infra/README.md), a mano. Si el error es del lock, ver "Cuando falla un apply". Si es `DBSnapshotAlreadyExists` (en Prod), primero se borra el snapshot viejo: "Si el snapshot final ya existe", en el mismo README |
| "`<ambiente>` puede haber quedado prendido: destruir.sh cortó antes de terminar." | Cortó antes del destroy, por ejemplo con la sesión vencida | Lo mismo, con credenciales nuevas |
| "`<ambiente>` quedó prendido: no había un SHA para destruirlo." | No estaba el SHA del último apply ni el de la corrida | Lo mismo: para destruir sirve cualquier SHA válido |
| Aviso `No se pudo apagar la protección contra borrado: ...` | En Prod, falló el apply que apaga la protección de la base y del ALB | Si después falló el destroy, "Apagar un ambiente", a mano |
| "Dev puede haber quedado prendido: pausar.sh cortó antes de terminar." | Dev no se pausó | `pausar.sh` a mano ([README de `infra/`](../../infra/README.md), "Qué queda prendido") |
| "Servicios en 0. La base `<id>` estaba en `<estado>` y no se paró." | La base no estaba `available` | Volver a correr `pausar.sh` cuando lo esté |
| "Estado sin guardar", con el aviso `Un apply no pudo guardar el estado: ...` | Un apply o un destroy no pudo subir el estado a S3 | "Recuperar un estado sin guardar", antes de que pase un día |
| `Falta el secret CLAVE_ESTADO: el errored.tfstate no se guardó y se pierde con el job. ...` | El estado se perdió con el job | Lo que creó ese apply quedó fuera del estado y sigue gastando: el plan siguiente lo quiere crear de nuevo (runbook [interpretar un terraform plan](interpretar-terraform-plan.md), "Si el plan muestra algo raro") |

Si aparecen a la vez "Estado sin guardar" y "quedó prendido", va primero el estado: sin él, el destroy a mano no ve lo que creó el apply cortado, y el lock sigue tomado.

### Recuperar un estado sin guardar

Es "Si la sesión vence en medio de un apply" del [README de `infra/`](../../infra/README.md), con el archivo que guardó el CD. En Git Bash, desde `infra/`, con los pasos 1 a 4 de "Antes de empezar" del runbook [Volver a una versión anterior](volver-a-una-version-anterior.md): `main` al día, credenciales de una sesión nueva, `alarmas.auto.tfvars` y el `init` de ese ambiente.

```bash
gh run download <id> -n estado-<ambiente> --repo ignaciocomp/tero-devops   # deja errored.tfstate.enc
read -rs CLAVE_ESTADO && export CLAVE_ESTADO                               # la del gestor de contraseñas
openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -in errored.tfstate.enc -out errored.tfstate \
  -pass env:CLAVE_ESTADO
terraform force-unlock <ID>          # el ID del lock que sale en el error del apply, en el log de la corrida
terraform state push errored.tfstate
terraform plan "-var-file=envs/<ambiente>.tfvars" "-var=image_tag=<SHA de la corrida>"
```

- **`force-unlock` va antes que `state push`,** que también toma el lock.
- **En el plan, mirá lo que quedó *tainted*.** Si crea o reemplaza la base o el replication group sin su `aws_secretsmanager_secret_version`, o al revés, se sube la versión de esa clave en el mismo apply (README de `infra/`).
- **Git ignora `errored.tfstate` y el `.enc`** (`*.tfstate` y `*.tfstate.*` en `.gitignore`). Borralos cuando el estado esté arriba.

### Una corrida que queda esperando

- **En cola:** hay otra corrida del CD en curso. Corren de a una: la que está corriendo no se cancela por una nueva (`concurrency`), pero detrás espera una sola. Si se lanza otra mientras una espera, la que esperaba queda cancelada.
- **Prod esperando:** pide la aprobación de la otra persona. La espera corre con el mismo reloj que la sesión del lab: hay que aprobar enseguida.
- **Prod no pidió aprobación:** el environment `prod` no tiene "Required reviewers". Si el CD corrió antes de que existieran los environments, GitHub los creó sin reglas (README, "Antes de la primera corrida").

## Verificar

- **La corrida nueva, en verde.** En el CI, todos los gates en `pasó` en "Resumen de CI" y, en `main`, la publicación con las seis imágenes.
- **En el CD, por ambiente:** "Resultado: `<sha>` desplegado en `<ambiente>`, y Newman pasa."; "`<ambiente>` destruido." en Test y Prod, salvo con `mantener_test` o `mantener_prod`; "Servicios en 0 y la base `tero-dev` parándose." en Dev, salvo con `pausar_dev` desmarcado; y ninguna sección "Estado sin guardar".
- **Nada prendido de más:** con el `init` de Test o de Prod, `terraform state list` tiene que salir vacío, salvo que se haya querido mantener.
- **En un PR:** `gh pr checks <número> --required --repo ignaciocomp/tero-devops`, todos en verde.

## Qué no hacer

- **No aflojar un gate para que pase:** ni subir `SEMGREP_MAX_WARNINGS`, ni bajar el mínimo de cobertura de `serverless/alertas/.coveragerc`, ni un `nosemgrep` sin regla, ni un `NOSONAR`, ni un hallazgo de SonarQube Cloud marcado sin explicarlo en el PR, ni `SONARQUBE_ACTIVO` de vuelta en `false` porque falta el token, ni una CVE sin parche en `.trivyignore`, ni el fingerprint de una credencial real sin rotarla antes (ADR 0003).
- **No volver a correr el CI de un commit de `main` que ya publicó:** sube imágenes nuevas con el mismo tag (ADR 0007).
- **No cancelar una corrida del CD en medio de un apply:** deja el lock tomado y el estado a medio subir (ADR 0007).
- **No soltar un lock** sin comprobar que no hay otra corrida ni alguien aplicando a mano.
- **No aplicar ni lanzar otra corrida con un `estado-*` pendiente:** aplicar sin subirlo bifurca el estado (README de `infra/`).
- **No dar por terminado el CD con un "quedó prendido" en el resumen:** Test o Prod siguen gastando el crédito.
- **No correr el CD con `pausar_dev` mientras alguien trabaja en Dev** (ADR 0007).
- **No renombrar un job obligatorio** sin ordenar los merges: los PRs abiertos quedan esperando el nombre nuevo (lecciones aprendidas).

## Cómo probarlo

"Un gate se prueba haciéndolo fallar" ([lecciones aprendidas](../lecciones-aprendidas.md)). Ya se vieron fallar a propósito el gate de Newman del CI (la corrida roja del #52), una regla de Prod en `terraform test`, el formato de un `.tf` y el handler de la Lambda, y el gate de Newman del CD, con `probar_rollback` (46468389939).

**Ensayado el 2026-12-02**, con los "Primeros minutos" y fallas reales:

- **CI, una CVE nueva sin cambios en el código.** La noche del 1/12 quedaron en rojo el push a `main` del #67 (46784417213), el del #68 (46784428543) y el PR #69 (46787691150), sin tocar dependencias: `Dependencias (Trivy fs)` falló, e `Imágenes` y `Publicar en GHCR` no corrieron. `gh run view <id> --log-failed` muestra la tabla del gate: `cross-spawn │ CVE-2026-137199 │ CRITICAL │ fixed │ 7.0.6 │ 7.1.0, 6.0.7`. Es la primera fila de "Dependencias (Trivy fs)": volver a correr da lo mismo, y va un PR que sube la dependencia. Fue el #70, con cross-spawn 7.1.2 en `src/checkout/yarn.lock` ([informe de seguridad](../informes/seguridad.md)).
- **CI, algo de afuera.** El push a `main` del #70 (cda3c31, 46940004104) pasó todos los gates y falló en "Publicar con tag = SHA del commit", con un `EOF` de `docker push`, durante un incidente de GitHub Actions. Es la fila "Falla el login o un `docker push`" de "Publicar en GHCR": volver a correr. Pero el merge siguiente (40be34c, 46948387233) ya estaba publicado, y volver a correr el de cda3c31 habría dejado `:main` en un commit anterior. No se volvió a correr, y Dev se desplegó con 40be34c. De ahí sale la salvedad de "Publicar en GHCR".
- **CD, las tres corridas del 2026-11-30**, leídas con este runbook. Sin sesión en GitHub, la página de la corrida muestra solo las anotaciones; con sesión, también el resumen. Desde la terminal, `gh run view <id> --log` trae los planes y la tabla de Newman. En 46468389939, las anotaciones dicen la causa ("Prueba del rollback: ..." y "En dev falló el gate de Newman con a9e93bb...") y "Rollback de dev a 6fce202...". En el log, el plan del despliegue y el del rollback dan `Plan: 6 to add, 6 to change, 6 to destroy.`, y Newman falla las 12 aserciones contra la ruta que no existe y pasa 12 de 12 después del rollback: es la fila "Rollback a `<sha>`: hecho, y Newman pasa." de "El rollback". En 46469940431, Test muestra las fases del primer apply (`96 to add` en la fase 1 y `0 to add, 2 to change` en la 3), Newman pasa 12 de 12 en cada ambiente y, al final, Test y Prod se destruyen.
- **Gitleaks**, en una copia local: el recorrido entero está en "Cómo probarlo" del runbook [Rotar una credencial](rotar-una-credencial.md).

## Guion para la defensa

Para contar en voz alta una corrida que falló:

1. **Qué corrió:** CI o CD, qué la disparó (un PR, un push a `main` o una corrida a mano con un SHA) y sobre qué commit.
2. **Qué gate falló y qué controla:** la tabla del resumen, y la decisión que hay detrás (ADR 0003 o ADR 0007).
3. **La causa:** el `::error::` y el log del paso, o el artifact.
4. **Qué haría:** el arreglo por PR, la excepción documentada o volver a correr si algo de afuera no respondió. En el CD, primero que no quede nada prendido ni un estado sin guardar.
5. **Qué no haría:** aflojar el gate.
