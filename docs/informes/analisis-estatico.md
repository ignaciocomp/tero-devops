# Informe de análisis estático

- **Fecha:** 2026-11-22
- **Herramienta:** Semgrep 1.186.0, en el job `sast` del pipeline (ver el [ADR 0003](../adr/0003-ci-y-quality-gates.md)).
- **Reglas:** packs del registry `p/default`, `p/golang`, `p/python`, `p/javascript`, `p/typescript`, `p/nodejs` y `p/dockerfile`. Desde el PR del #18 (2026-11-27), también las reglas propias de [`.semgrep/`](../../.semgrep/tero.yml).
- **Alcance:** los archivos versionados del repo (96 al 2026-11-22): código de los seis servicios, Dockerfiles, HTML y configuración. Desde el #44, también `infra/`, y desde el #29, la Lambda de alertas (`serverless/alertas`). Sin un `.semgrepignore` propio, Semgrep saltea por defecto las carpetas `tests/`: las pruebas de la Lambda quedan afuera, igual que en el CI.
- **Actualización (2026-12-02):** se suma SonarQube Cloud (issue #20), en el job `calidad`, listo para activar, con su quality gate sobre el código nuevo de cada PR. Al 2026-12-04 no analiza: falta que el dueño active la cuenta y cargue `SONAR_TOKEN`. Ver [SonarQube Cloud](#sonarqube-cloud) y [cómo se complementa con Semgrep](#cómo-se-complementan-semgrep-y-sonarqube-cloud).

## Umbrales (quality gate)

| Severidad | Límite | Qué pasa si se supera |
|---|---|---|
| ERROR, CRITICAL o HIGH | 0 | El pipeline falla (gate de seguridad) |
| WARNING o MEDIUM | 1, la línea base medida | El pipeline falla (quality gate). El umbral solo baja |
| INFO o LOW | sin límite | Solo se informa |

El umbral funciona como un trinquete: cualquier hallazgo nuevo de nivel WARNING o MEDIUM hace fallar el pipeline, y cuando se corrige el que queda, el límite baja a 0. Cambiarlo requiere un PR. Y como los checks del CI son obligatorios en la protección de `main` (issue #16), un PR con el pipeline en rojo no se puede mergear.

### SonarQube Cloud

Desde el #20 (2026-12-02), el job `calidad` está listo para analizar con SonarQube Cloud el código de los seis servicios y de la Lambda de alertas (`sonar-project.properties`). Una vez activado, en un PR hacia `main` espera el quality gate y falla si no pasa. Hasta que el dueño active la cuenta ([README, "Activar SonarQube Cloud"](../../README.md#activar-sonarqube-cloud)), el job pasa sin analizar y no es check obligatorio: al 2026-12-04 todavía no analizó nada, y el análisis estático que corta el CI es Semgrep. Las decisiones están en el [ADR 0003](../adr/0003-ci-y-quality-gates.md#sonarqube-cloud).

El quality gate es **Sonar way**, el que trae SonarQube Cloud: el plan Free, el de los repos públicos, no permite quality gates propios. Mira solo el código nuevo, que en un PR son las líneas que cambia el PR:

| Condición, sobre el código nuevo | Umbral | Qué significa |
|---|---|---|
| Reliability rating | A | 0 bugs nuevos |
| Security rating | A | 0 vulnerabilidades nuevas |
| Maintainability rating | A | Deuda técnica de hasta 5 % de lo que cuesta escribir ese código. SonarQube Cloud estima 30 minutos por línea: 100 líneas nuevas admiten unos 150 minutos de arreglos |
| Security Hotspots reviewed | 100 % | Cada hotspot nuevo, revisado en SonarQube Cloud |
| Duplicated lines density | hasta 3 % | Bloques repetidos: al menos 100 tokens seguidos, en 10 líneas o más |
| Coverage | al menos 80 % | Hoy no se evalúa (ver abajo) |

- **Por qué estos umbrales.** Son los que pedía la recomendación 1 de este informe: 0 bugs y 0 vulnerabilidades nuevas, y duplicación de hasta 3 %. El tope de code smells pasa a ser un tope de deuda técnica, que pesa cada smell por lo que cuesta arreglarlo. Mirar solo el código nuevo es la misma idea que el trinquete de Semgrep: lo que ya está no frena, y lo nuevo no puede sumar problemas.
- **Cambios chicos.** Con menos de 20 líneas nuevas, SonarQube Cloud ignora la duplicación y la cobertura. Es el "fudge factor", que viene prendido.
- **Cobertura.** Sin reportes, SonarQube Cloud cuenta como no cubiertas todas las líneas ejecutables, y cualquier PR con 20 líneas nuevas o más fallaría con 0 %. Por eso `sonar.coverage.exclusions` saca de la cuenta cada parte hasta que tenga su reporte: así su cobertura no se calcula y la condición no se evalúa. Para que el gate exija cobertura en el código nuevo falta eso: que cada parte deje su reporte y salga de la lista (recomendación 2 del [informe de calidad](calidad.md#recomendaciones)). La primera candidata es la Lambda, que ya mide su cobertura con pytest-cov.
- **Excepciones.** Un falso positivo o un riesgo aceptado se marca en SonarQube Cloud y se explica en el PR. Nunca con un `NOSONAR` en el código ([ADR 0003](../adr/0003-ci-y-quality-gates.md#cómo-se-maneja-una-excepción)).

### Cómo se complementan Semgrep y SonarQube Cloud

| | Semgrep (job `sast`) | SonarQube Cloud (job `calidad`) |
|---|---|---|
| Qué busca | Patrones inseguros en el código, los Dockerfiles y `infra/`, y las reglas propias de `.semgrep/` | Bugs, vulnerabilidades, hotspots de seguridad, code smells y duplicación, en el código de los servicios y de la Lambda |
| Qué mira | Todo el repo, en cada corrida | El código nuevo de cada PR hacia `main` |
| Umbral | 0 ERROR, CRITICAL o HIGH, y hasta 1 WARNING o MEDIUM: un trinquete que solo baja, con un PR | Sonar way, fijo |
| Dónde corre | En el runner: el código no sale (`--metrics=off`) | En SonarQube Cloud: el scanner le manda el código |
| Excepciones | `nosemgrep: <regla>` en el código, a la vista en el PR | Se marcan en SonarQube Cloud y se explican en el PR |
| Sin cuenta ni token | Corre igual | Pasa sin analizar, con un aviso. Una vez activado, sin el token falla |

Semgrep sigue siendo el gate que mira todo el repo, `infra/` incluida, con reglas propias para lo que encontró la revisión manual. SonarQube Cloud suma lo que Semgrep no mide: la mantenibilidad del código nuevo. Si los dos marcan el mismo problema, se corrige una vez.

## Resultados

| Hallazgo | Severidad | Dónde | Resolución |
|---|---|---|---|
| `missing-integrity` (recurso sin atributo `integrity`) | WARNING | `src/ui/public/index.html` y `src/admin/public/index.html` | Falso positivo: el favicon es un `data:` URI, no carga nada externo. Se silenció en esa línea con `nosemgrep`, nombrando la regla |
| `yarn-missing-minimal-age-gate` | MEDIUM | `src/checkout/.yarnrc.yml` | Recomendación real, pendiente: configurar en Yarn una edad mínima para instalar versiones recién publicadas |

No hubo hallazgos ERROR. Semgrep además avisó que no pudo analizar del todo 4 Dockerfiles (ui, admin, carts y checkout): no interpreta bien los `RUN` con continuaciones de línea y comentarios intercalados, así que las reglas de Dockerfile cubren esos archivos solo en parte.

**Con la Lambda de alertas (#29, 2026-11-28).** Medido con la misma imagen y los mismos packs del CI, sobre el árbol con el cambio y sobre `main`:

| | `main` | Con la Lambda |
|---|---|---|
| ERROR, CRITICAL o HIGH | 0 | 0 |
| WARNING o MEDIUM | 1 (`yarn-missing-minimal-age-gate`) | 1, el mismo |
| INFO o LOW | 0 | 1: `aws-lambda-x-ray-tracing-not-active`, en `infra/alertas.tf` |

- `aws-lambda-x-ray-tracing-not-active` (INFO) queda como está: INFO no cuenta para el umbral, y las trazas de X-Ray no le suman nada a una función de uno o dos segundos que ya registra cada ejecución en sus logs.
- `aws-lambda-environment-unencrypted` (WARNING, en el bloque `environment` de la función) va con `nosemgrep`, como falso positivo: Lambda cifra las variables en reposo con su clave de AWS (`aws/lambda`), la regla pide una CMK, y las variables no llevan secretos, porque son ARN, nombres y URLs ([ADR 0006](../adr/0006-lambda-de-alertas.md)). Sin el `nosemgrep`, el WARNING pasa el umbral de 1 y el CI falla: se comprobó sacándolo.

## Riesgos aceptados

Hallazgos reales que responden a una decisión escrita en un ADR, silenciados con `nosemgrep` según el [ADR 0003](../adr/0003-ci-y-quality-gates.md#cómo-se-maneja-una-excepción). No cuentan para el umbral, así que cada uno queda listado acá con su fecha de revisión.

| Hallazgo | Severidad | Dónde | Por qué se acepta | Mejora prevista | Desde | Revisión |
|---|---|---|---|---|---|---|
| `bypass-tls-verification` (`rejectUnauthorized: false`) | WARNING | `src/admin/src/app.ts`, en `dbSsl` | `DB_SSLMODE=require` cifra la conexión a la base sin verificar el certificado, igual que `sslmode=require` en los otros tres servicios. Es el valor por defecto, para conectarse a RDS sin el bundle de su CA ([ADR 0004](../adr/0004-tls-y-credenciales-hacia-los-datos.md)). Revisado el 2026-11-29: se mantiene en el Learner Lab | `verify-full` con el bundle de CA de RDS (`NODE_EXTRA_CA_CERTS` en admin) | 2026-11-27 | 2026-12-31 |
| `insecure-load-balancer-tls-version` (listeners HTTP) | WARNING | `infra/alb.tf`: el 80 y el 8081 del ALB público | No hay dominio propio para emitir un certificado en ACM. admin queda cerrado salvo para `admin_allowed_cidrs` ([ADR 0005](../adr/0005-learner-lab-e-infraestructura.md#riesgos-aceptados)) | Dominio y certificado de ACM, con un redirect de 80 a 443 | 2026-11-28 | 2026-12-31 |
| `insecure-load-balancer-tls-version` (listeners HTTP) | WARNING | `infra/alb.tf`: los cuatro del ALB interno | El tráfico no sale de la VPC, y el ALB interno solo acepta conexiones de ui y checkout, los servicios que llaman a otros ([ADR 0005](../adr/0005-learner-lab-e-infraestructura.md#riesgos-aceptados)) | TLS también adentro, con una CA privada, si se usa una cuenta propia | 2026-11-28 | 2026-12-31 |
| `aws-elb-access-logs-not-enabled` | WARNING | `infra/alb.tf`: los dos ALB | Los access logs piden un bucket S3 con su política. Mientras, cada request queda en los logs JSON de los servicios y el ALB publica sus métricas en CloudWatch ([ADR 0005](../adr/0005-learner-lab-e-infraestructura.md#riesgos-aceptados)) | Bucket S3 de access logs con vencimiento | 2026-11-28 | 2026-12-31 |

Los `nosemgrep` de `infra/` que no están en esta tabla son falsos positivos (grupos de logs y secretos "sin cifrar", que ya cifran claves de AWS). Están explicados en el ADR 0005. Desde el #29 se suma uno del mismo tipo: las variables de entorno de la Lambda de alertas, explicado en el [ADR 0006](../adr/0006-lambda-de-alertas.md).

## Interpretación

Que haya tan pocos hallazgos no significa que el código no tenga problemas. Significa que no usa los patrones inseguros que buscan las reglas de la comunidad: inyección, `eval`, criptografía débil, deserialización insegura, entre otros. Semgrep tampoco mide mantenibilidad (duplicación, complejidad, "code smells") ni detecta fallas de diseño. Los problemas más significativos de Tero aparecieron en la revisión manual y al operar el stack, no en el escaneo:

- `sslmode=disable` fijo y la contraseña sin escapar al armar la conexión en catalog y orders;
- una sola conexión a PostgreSQL en carts (`src/cart/app/postgres_service.py`), que no se reconecta si la base se reinicia;
- pools de `pg` sin manejador de errores en admin (`src/admin/src/app.ts`): un error de una conexión ociosa tira el proceso;
- endpoints de diagnóstico sin autenticación (`/chaos/*` en catalog) y endpoints que devuelven la ubicación de la base y de Redis;
- un único usuario de base de datos con privilegios de superusuario para todos los servicios.

Por eso el gate actual sirve para evitar regresiones, pero no alcanza como medida de calidad del código. El PR del #18 corrigió los tres primeros y los endpoints de `/topology` (ver el [ADR 0004](../adr/0004-tls-y-credenciales-hacia-los-datos.md)). Quedan `/chaos/*` y el usuario único.

## Recomendaciones

1. **Medir mantenibilidad con SonarQube Cloud** (issue #20), con su propio quality gate: 0 bugs y vulnerabilidades nuevas, duplicación menor a 3 % y un tope de code smells. Es gratis para repos públicos. **Preparado en el #20 (2026-12-02), sin activar:** el job `calidad`, con Sonar way, que cubre esas condiciones y, en lugar del tope de code smells, limita la deuda técnica del código nuevo ([SonarQube Cloud](#sonarqube-cloud)). Empieza a analizar cuando el dueño active la cuenta, y la cobertura entra cuando haya reportes.
2. **Sumar linters por lenguaje al CI:** ESLint en ui, admin y checkout; `golangci-lint` en catalog y orders; `ruff` en carts. Detectan errores comunes que Semgrep no busca.
3. **Escribir reglas propias de Semgrep para lo que encontró la revisión manual**, por ejemplo un `sslmode=disable` literal o un `fmt.Sprintf` que arme un DSN con la contraseña. Así, si vuelven, el gate los frena. **Hecho en el PR del #18:** [`.semgrep/tero.yml`](../../.semgrep/tero.yml) tiene esas dos reglas, como ERROR. Sobre `main` antes del cambio encuentran los cuatro casos (catalog y orders), y sobre el código corregido, ninguno.
4. **Fijar la versión de las reglas.** Hoy los packs se bajan del registry en cada corrida, así que el resultado puede cambiar sin cambios en el código. Exportarlas a un archivo versionado hace el gate repetible.
5. **Reordenar los `RUN` de los Dockerfiles**, o sumar `hadolint`, para que el análisis de Dockerfiles sea completo.
6. **Configurar `npmMinimalAgeGate` en Yarn** después de confirmar que la versión vendorizada (4.11) lo soporta y que no frena las instalaciones con `--immutable`. Con eso se resuelve el último hallazgo y el umbral baja a 0.
