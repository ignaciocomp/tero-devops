# Informe de calidad

- **Fecha:** 2026-11-30
- **Código analizado:** `main` en `a9e93bb`, el merge del #62.
- **Corridas:** la del CI en el push de ese commit (46460721703, en verde) y tres del CD del mismo día: 46466863506, el despliegue en Dev; 46468389939, la prueba del rollback, y 46469940431, la primera corrida completa, de Dev a Prod. Los resultados salen de sus logs. Los conteos por grupo salen del código.
- **Relacionado con:** el issue #21 y los requisitos de testing y calidad de la entrega. Las decisiones sobre los gates están en los ADR [0003](../adr/0003-ci-y-quality-gates.md) y [0007](../adr/0007-cd.md), y los hallazgos, en los informes de [análisis estático](analisis-estatico.md) y de [seguridad](seguridad.md).
- **Actualización (2026-12-01):** la Lambda tiene 44 pruebas, y su job mide la cobertura de líneas y ramas con un mínimo de 93 %, que solo sube (recomendación 2). Se sacaron los dos `test` que no probaban nada (recomendación 4).
- **Actualización (2026-12-02):** `terraform test` tiene 21 bloques `run` por ambiente, y mira también lo que planifican los módulos, no solo las variables (#47 y #49). El resto sigue siendo la foto de `a9e93bb`.

## Interpretación

Las pruebas de Tero miran el sistema de punta a punta, y pasan. La prueba de humo pasa 53 de 53 en el CI. Newman pasa 12 de 12 en el CI y en Dev, Test y Prod. Cuando lo hicimos fallar a propósito, el gate del CD frenó un despliegue y volvió al SHA anterior. La infraestructura y la Lambda de alertas tienen sus propias pruebas: 21 de `terraform test` por ambiente y 44 de pytest, que cubren el 93 % de la Lambda. Lo que falta está un nivel más abajo: ninguno de los seis servicios tiene pruebas unitarias, así que su cobertura es 0 %, y ningún job la mide. Sabemos que el stack anda, pero no qué función falla cuando algo se rompe, y las ramas que no recorren ni la compra ni los casos de error de la prueba de humo no las mira nada. El análisis estático no encuentra nada bloqueante: 2 hallazgos, ninguno ERROR. Pero Semgrep busca patrones inseguros, no mide mantenibilidad, y los problemas más serios del código salieron de la revisión manual. Lo primero es sumar pruebas unitarias donde ya hubo fallas, con la cobertura medida y un mínimo que solo pueda subir, como el de la Lambda.

## Qué cubren las pruebas

| Prueba | Qué prueba | Dónde corre | Cuántas | Última corrida |
|---|---|---|---|---|
| Prueba de humo (`scripts/smoke-test.sh`) | El stack de compose: los seis servicios, TLS, contraseñas, la caída de la base, los logs y los puertos | CI (job `imagenes`), con las imágenes recién escaneadas, y en local | 53 pruebas | 53 de 53 |
| Integración (Newman, `tests/newman`) | Una compra completa a través de la UI, del catálogo a la orden | CI, después de la prueba de humo, y CD, después de cada despliegue | 6 requests, 12 aserciones | CI: 12 de 12. CD: 12 de 12 en Dev, Test y Prod (46469940431) |
| Infraestructura (`terraform test`, `infra/tests`) | El plan de cada ambiente con providers simulados, más `fmt -check` y `validate` | CI (job `infra`), con el `.tfvars` de Dev, Test y Prod | 21 bloques `run` por ambiente: 63 en cada corrida del CI | 20 de 20 en los tres en `a9e93bb`. El 2026-12-02, con la imagen del CI: 21 de 21 en los tres |
| Lambda de alertas (pytest, `serverless/alertas/tests`) | El handler, con las llamadas a AWS simuladas | CI (job `lambda`) | 44 pruebas, con la cobertura de líneas y ramas | 41 de 41 en `a9e93bb`. El 2026-12-01, con la imagen del CI: 44 de 44 y 93 % de cobertura |

### Prueba de humo: 53 pruebas

Corre contra el stack levantado con las mismas imágenes que escaneó Trivy y que después se publican. En el CI, la contraseña de la base lleva un espacio, comillas y signos, así se prueba el escape en los cuatro servicios con base.

| Grupo | Pruebas | Qué comprueba |
|---|---|---|
| La tienda, por la UI | 13 | Que respondan ui y los cuatro backends. Que el carrito escriba y lea en `cartdb`, que checkout escriba y lea en Redis y que el submit cree una orden. Que un id inválido dé 500 y un checkout inexistente, 404 |
| admin | 9 | El health check y el login con las credenciales del `.env`. El rechazo de las viejas (`admin`/`admin`), de un JSON roto y de una clave que no es texto. Las lecturas de `catalogdb` y `orders` con la cookie, y el 401 sin ella |
| TLS y contraseñas | 4 | Que la base rechace las conexiones sin TLS, que los cuatro servicios con base se conecten con TLS y que Redis pida contraseña |
| `/topology` | 2 | Que catalog y checkout no devuelvan el endpoint de la base ni la URL de Redis |
| La base se cae | 8 | Con `db` frenada, carts y admin responden 500 sin caerse. Cuando vuelve, los cuatro servicios con base responden al primer intento, y ninguno se reinició |
| Logs | 9 | Que los seis escriban una línea JSON por evento, con los campos comunes, sin los secretos del `.env` ni el body de los logins mal armados, y que carts registre cada 500 una sola vez |
| Red | 8 | Que solo ui y admin se publiquen en el host, y solo en `127.0.0.1` |

### Newman: 6 requests y 12 aserciones

La colección hace lo mismo que una persona en la tienda: lista el catálogo, agrega el primer producto al carrito, lo lee, carga el checkout, confirma la compra y busca la orden en orders. Cada request usa los datos del anterior y tiene dos aserciones: el código de respuesta y el cuerpo. El precio del catálogo se comprueba en el carrito, en el subtotal y en la orden. El detalle está en [`tests/newman/README.md`](../../tests/newman/README.md).

- **En el CI** corre después de la prueba de humo, contra el mismo stack. Si falla una aserción, o si no corre ninguna, falla el job y `publicar` no corre. En la última corrida: 12 de 12, en 252 ms.
- **En el CD es el gate entre ambientes.** Después de cada despliegue, en Dev, Test y Prod, corre la misma colección contra la tienda del ambiente. Si falla y el ambiente tenía otro SHA, el CD vuelve a ese SHA, lo prueba y no pasa al ambiente siguiente ([ADR 0007](../adr/0007-cd.md)).
- **Lo que mostró el CD el 2026-11-30:**
  - Corrida 46466863506: desplegó en Dev las imágenes de `6fce202`, y Newman pasó 12 de 12.
  - Corrida 46468389939, con `probar_rollback`: el gate corrió con `a9e93bb` contra una ruta que no existe, así que falló a propósito (0 de 12). El CD volvió a `6fce202`, Newman pasó 12 de 12 y el job terminó en rojo, como está previsto: el CD no sigue después de un despliegue que falló. Test y Prod no corrieron.
  - Corrida 46469940431, la primera completa, con `a9e93bb`: Newman pasó 12 de 12 en Dev, Test y Prod. Test y Prod se crearon de cero, Prod después de la aprobación, y se destruyeron al final. Dev quedó pausado.
- **En la nube cubre algo que compose no:** checkout se conecta a ElastiCache con TLS (`rediss://`, en `infra/services.tf`), y los requests 4 y 5 pasan por ahí.

### `terraform test`: 21 por ambiente

- Tres archivos en `infra/tests`: `plan.tftest.hcl` (10), `observability.tftest.hcl` (4) y `alertas.tftest.hcl` (7). Todos los `run` son `command = plan`, con providers simulados (`mock_provider`): sin credenciales y sin costo.
- `plan.tftest.hcl` mira también lo que planifican los módulos, con outputs que exponen para eso: Multi-AZ, el NAT, que los servicios esperen el despliegue y se puedan redesplegar, que la versión de cada clave llegue a RDS, a ElastiCache y a los servicios que la usan, y a quién aceptan la base y Redis. Se probó haciéndolo fallar: con cada una de las seis regresiones del #47, y con la base o Redis abiertos al security group app, la prueba falla en el ambiente que la sufre. Antes, las ocho pasaban.
- Cinco son negativos: esperan que una validación falle (`expect_failures`). Prueban que no se acepten un `image_tag` que no es un SHA, un admin abierto a internet, un mapa de servicios incompleto, un mail inválido ni un umbral de memoria fuera de rango.
- El CI los corre con el `.tfvars` de cada ambiente. Antes corren `init` con `-lockfile=readonly`, `fmt -check` y `validate`.
- Qué comprueba cada uno: [README de `infra/`](../../infra/README.md#6-pruebas-sin-aws).

### pytest de la Lambda: 44 pruebas

- botocore Stubber contesta cada llamada a AWS y la valida contra el modelo de boto3 1.43.127, la versión de la imagen `public.ecr.aws/lambda/python:3.13` al 2026-11-28. No hacen falta credenciales ni red.
- Cubren las alarmas de Tero (9), que el aviso salga aunque falte contexto (12, cuatro de ellas sobre la búsqueda sin `startFromHead`), los mensajes que no son una alarma y el loop (9), los logs de la función (3) y el formato del aviso (11).
- pytest-cov mide la cobertura de líneas y ramas de `src/`: 93 %, con 22 de 461 líneas y 22 de 168 ramas sin cubrir. El job falla si baja del mínimo de `serverless/alertas/.coveragerc`, que arrancó en ese número y solo sube.
- Corren en `python:3.13.18-slim-trixie`, el mismo Python de esa imagen, con las dependencias fijas y con hash. Detalle en el [README de la Lambda](../../serverless/alertas/README.md#las-pruebas).

## Qué no cubren

- **Cobertura de los servicios: 0 %.** Los seis servicios no tienen ninguna prueba unitaria: no hay un solo archivo de prueba en `src/`. Ningún job mide su cobertura: solo la de la Lambda, desde el 2026-12-01.
- **Todo es de caja negra.** La prueba de humo y Newman dicen que el stack anda, pero no qué función falla, y no ven las ramas del código que el flujo no recorre.
- **En la nube corre solo Newman,** porque la prueba de humo necesita compose. Después de cada despliegue, el apply espera a que los seis servicios queden estables (`wait_for_steady_state`), y Newman prueba el camino de una compra. Nada más. De admin solo se sabe que pasa el health check del ALB: su login y sus lecturas de la base no se prueban, porque Newman entra por la tienda y el 8081 está cerrado en los tres ambientes (`admin_allowed_cidrs = []`).
- **Newman prueba solo el camino feliz.** Las respuestas de error (un checkout inexistente, un id inválido) las mira la prueba de humo, y solo en compose.
- **La página no se prueba.** Newman llama a `/api/...` a través del proxy de la UI. El JavaScript de `src/ui/public/index.html` no corre en ninguna prueba.
- **Una prueba de humo es débil.** "La orden del submit quedó guardada" solo mira que la lista de órdenes no sea `[]`. Pasa con cualquier orden anterior, y también con `null`, que es lo que responde orders si falla la consulta a la base. La que de verdad lo comprueba es Newman, que busca la orden por id.
- **`terraform test` prueba el plan, no el apply.** Con providers simulados no ve los permisos del Learner Lab ni los límites de AWS. Eso recién lo prueba el apply, en el CD.
- **Las pruebas de la Lambda no ven IAM ni el SDK del runtime de AWS.** Stubber valida las llamadas contra el modelo de la API, no contra los permisos ni contra el botocore que corre en AWS: el 2026-11-30, en Dev, ese no conocía `startFromHead`, y el aviso salió sin los logs ([ADR 0006](../adr/0006-lambda-de-alertas.md)). Además, los eventos de `tests/eventos/` salen del esquema documentado, no de alarmas reales.
- **No hay pruebas de carga ni de rendimiento.** Newman informa el tiempo de respuesta (80 ms de promedio en Dev, en la corrida 46469940431), pero con un solo usuario: no sabemos cuánto aguanta un ambiente con tráfico.

## Gates de calidad del CI

Están en `.github/workflows/ci.yml`, con cada herramienta en un contenedor con versión y digest fijos. Las decisiones y las alternativas, en el [ADR 0003](../adr/0003-ci-y-quality-gates.md).

| Gate | Herramienta | Corta el build si | Excepciones | Última corrida en `main` |
|---|---|---|---|---|
| Secretos | Gitleaks 8.30.1, sobre todo el historial | Hay al menos un hallazgo | `.gitleaksignore`, por fingerprint: los 10 del commit inicial, ya rotados | 105 commits, 0 hallazgos |
| SAST | Semgrep 1.186.0: siete packs del registry y las 2 reglas propias de `.semgrep/` | Hay un hallazgo ERROR, CRITICAL o HIGH | `nosemgrep: <regla>`, con justificación | 0 |
| Calidad | Semgrep, el mismo escaneo | Hay más hallazgos WARNING o MEDIUM que `SEMGREP_MAX_WARNINGS`, hoy 1 | `nosemgrep`, como en SAST. El umbral no se sube: se baja con un PR | Pasó: 2 hallazgos en total (ver abajo) |
| Dependencias | Trivy 0.76.2 `fs` | Hay una vulnerabilidad CRITICAL o HIGH con parche | `.trivyignore`, con vencimiento. Hoy no tiene entradas: del 2026-12-04 al 2026-12-06 tuvo dos, de OpenSSL en las imágenes ([informe de seguridad](seguridad.md#excepciones-en-trivyignore)) | 0, en los 7 archivos de dependencias |
| Imágenes | Trivy 0.76.2 `image`, sobre el tar de cada imagen, antes de publicarla | Lo mismo, por imagen | `.trivyignore` | 0, en las 6 imágenes |
| Prueba de humo | `scripts/smoke-test.sh` | Falla una prueba | No hay | 53 de 53 |
| Integración | Newman 6.2.3 | Falla una aserción o un request, o no corre ninguna aserción | No hay | 12 de 12 |
| Terraform | Terraform 1.16.6 | Un archivo sin formato, un error de `validate` o una prueba que falla | No hay | 20 de 20 por ambiente en `a9e93bb`. El 2026-12-02: 21 de 21 |
| Lambda | pytest 9.2.0 y pytest-cov 7.1.0 | Falla una prueba, o la cobertura de líneas y ramas baja del mínimo de `.coveragerc` (93 %) | No hay: el mínimo no se baja | 41 de 41 en `a9e93bb`, sin cobertura. El 2026-12-01: 44 de 44 y 93 % |
| Mantenibilidad (desde el #20) | SonarQube Cloud, con el quality gate Sonar way | En un PR hacia `main`, el código nuevo trae un bug, una vulnerabilidad, un hotspot sin revisar, más deuda técnica que la nota A o más de 3 % de duplicación. La cobertura no se evalúa hasta que haya reportes | Se marcan en SonarQube Cloud y se explican en el PR | Todavía no corrió: analiza desde que se cargue `SONAR_TOKEN` |

- **Frenan el merge.** Seis jobs son checks obligatorios en la protección de `main`: secretos, SAST y calidad, dependencias, Terraform, la Lambda e imágenes, que incluye la prueba de humo y Newman. Con uno en rojo, o sin terminar, GitHub no deja mergear ([ADR 0002](../adr/0002-estrategia-de-ramas.md)). Consultado con la API el 2026-11-30: son esos seis. El de SonarQube Cloud se suma cuando analice de verdad (README, "Activar SonarQube Cloud").
- **Frenan la publicación.** `publicar` corre solo en un push a `main`, y solo si pasaron secretos, SAST, dependencias e imágenes. Sube los mismos tar que se escanearon y probaron.
- **Frenan la promoción.** El CD solo despliega un SHA de `main` con su corrida del CI en verde y las seis imágenes en GHCR. Entre un ambiente y el siguiente está el gate de Newman.

### Cómo leemos los umbrales que pide la letra

- **Cobertura mínima:** en la Lambda, 93 % de líneas y ramas desde el 2026-12-01: arrancó en lo medido y solo sube. Los seis servicios no tienen pruebas unitarias, así que no hay qué medir: es la recomendación 1, y cuando las tengan, cada uno suma su mínimo (recomendación 2).
- **Máximo de code smells:** lo más parecido es el conteo de WARNING y MEDIUM de Semgrep, con tope 1. Funciona como un trinquete: arrancó en la línea base medida y solo baja. Pero Semgrep no mide duplicación, complejidad ni code smells: eso lo suma SonarQube Cloud (#20) cuando se active la cuenta. Su gate, Sonar way, no pone un tope a la cantidad de code smells, sino a la deuda técnica del código nuevo (la nota A: hasta 5 % de lo que cuesta escribirlo), y a la duplicación, hasta 3 % ([informe de análisis estático](analisis-estatico.md#sonarqube-cloud)). Un tope propio de code smells nuevos, que el job lea de SonarQube Cloud después del análisis, se evaluó y por ahora no se suma: el motivo está en las alternativas del [ADR 0003](../adr/0003-ci-y-quality-gates.md#alternativas-consideradas).
- **Cobertura del código nuevo:** Sonar way pide 80 %, pero hoy no se evalúa: sin reportes, SonarQube Cloud contaría 0 % y frenaría cualquier PR con 20 líneas nuevas o más. Entra cuando cada parte tenga su reporte (recomendación 2).
- **CRITICAL o HIGH:** la letra pide bloquear el pipeline ante las CRITICAL o HIGH "sin parche disponible". Bloqueamos las que tienen parche: una sin parche no tiene versión a la cual subir y dejaría el pipeline en rojo sin nada que hacer. Las que no tienen parche se informan en cada corrida y se revisan con fecha, y cuando sale el parche, el gate falla solo en la corrida siguiente ([ADR 0003](../adr/0003-ci-y-quality-gates.md#cómo-interpretamos-bloquear-critical-o-high)).

## Estado de los hallazgos

- **Semgrep.** La última corrida aplicó 744 reglas sobre 182 archivos y encontró 2 hallazgos. El gate pasó, así que ninguno es ERROR, CRITICAL ni HIGH, y a lo sumo uno es WARNING o MEDIUM. El total coincide con los dos que lista el informe de análisis estático para `main` desde el #29: `yarn-missing-minimal-age-gate` (MEDIUM, pendiente: configurar `npmMinimalAgeGate` en Yarn) y `aws-lambda-x-ray-tracing-not-active` (INFO, queda como está). El detalle por severidad está en el resumen de la corrida y en el artifact `semgrep`.
- **Silenciados con `nosemgrep`:** 15 en el código. 6 son riesgos aceptados, con su ADR y revisión el 2026-12-31: el TLS sin verificar el certificado en admin, y los listeners HTTP y los access logs de los dos ALB. Los otros 9 son falsos positivos: el favicon `data:` de ui y admin, y grupos de logs, secretos y variables de la Lambda "sin cifrar", que ya cifran claves de AWS. No cuentan para el umbral: por eso los riesgos aceptados están en la [tabla del informe de análisis estático](analisis-estatico.md#riesgos-aceptados), con fecha.
- **Gitleaks.** 105 commits, sin hallazgos nuevos. Los 10 del commit inicial `56fd8cb`, ya rotados, siguen como excepción por fingerprint.
- **Trivy.** Ninguna vulnerabilidad CRITICAL o HIGH con parche en los 7 archivos de dependencias ni en las 6 imágenes, y `.trivyignore` sin entradas. Las que no tienen parche no frenan: el resumen de cada corrida las lista, y el [informe de seguridad](seguridad.md#vulnerabilidades-sin-parche) las registra con revisión el 2026-12-31. Hasta esa fecha están aceptadas también las 25 de las dependencias de Newman y las 6 del npm de su imagen.
- **De la revisión manual siguen abiertos** el `/chaos/*` de catalog sin autenticación y el único usuario de la base, que es superusuario (informe de análisis estático), y los mensajes del driver que catalog y orders devuelven en los errores (informe de seguridad).

## Recomendaciones

En orden de prioridad:

1. **Pruebas unitarias donde ya hubo fallas.** Empezar por lo chico y con historia: `postgresDSN` y `checkSSLMode` de catalog (`src/catalog/repository/dsn.go`), `buildDSN` de orders (`src/orders/main.go`), la reconexión de carts (`src/cart/app/postgres_service.py`), el login de admin (`/auth/login`, en `src/admin/src/app.ts`) y el subtotal y el total de checkout (`src/checkout/src/checkout/checkout.service.ts`). Hoy esos casos se prueban solo de punta a punta: el DSN, el `sslmode`, la reconexión de carts y el login de admin, con la prueba de humo, en compose; el subtotal, con Newman (request 4), y el total, con ninguna prueba. Cada job nuevo del CI tiene que entrar en los checks obligatorios.
2. **Medir la cobertura y hacerla gate, con trinquete.** Como `SEMGREP_MAX_WARNINGS`, pero al revés: un mínimo que arranca en lo medido y solo sube, con un PR. **Hecho en la Lambda el 2026-12-01:** `pytest-cov` en `serverless/alertas/tests/requirements.txt`, con su hash, y el mínimo de 93 % en `.coveragerc`. Falta cada servicio, con su herramienta: la cobertura de `go test` en catalog y orders, `pytest-cov` en carts y un runner como Jest en checkout, que ya tiene `@nestjs/testing` entre sus dependencias de desarrollo.
3. **SonarQube Cloud (#20).** Con los reportes de cobertura del punto 2, su quality gate puede exigir cobertura en el código nuevo. Además mide duplicación y code smells, que Semgrep no mide. **Preparado el 2026-12-02, sin activar:** el job `calidad` ya está en el CI, pero pasa sin analizar hasta que el dueño active la cuenta y cargue `SONAR_TOKEN` ([README, "Activar SonarQube Cloud"](../../README.md#activar-sonarqube-cloud)). Desde ahí, va a analizar cada PR hacia `main` con Sonar way y a frenar el que no pase. Falta la cobertura: cada parte que deje su reporte sale de `sonar.coverage.exclusions` (en `sonar-project.properties`) y suma la ruta del reporte en el mismo PR.
4. **Sacar los `test` que no prueban nada.** **Hecho el 2026-12-01:** se borraron el script `test` de checkout, que era `exit 0` y pasaba siempre, y el target `test` de carts, que corría `pytest app/` sin pruebas en `app/`. Un `test` en verde no tiene que poder leerse como cobertura. Cuando haya pruebas del punto 1, vuelven con un comando que las corra.
5. **Que la prueba de humo busque la orden por id**, como Newman, o dejarle esa comprobación a Newman y sacarla.
6. **Casos de error en Newman.** Sumar a la colección respuestas de error que ya mira la prueba de humo, como el 404 de un checkout inexistente, así el gate del CD también las ve en la nube.
7. **Una prueba de carga corta contra Dev**, con k6 o similar, para conocer la latencia y el throughput normales antes de ajustar los umbrales de las alarmas (5 % de 5xx y 85 % de memoria, por defecto).
8. **Lo pendiente del [informe de análisis estático](analisis-estatico.md#recomendaciones):** `npmMinimalAgeGate` en Yarn (con eso, el umbral de Semgrep baja a 0), linters por lenguaje, fijar la versión de las reglas y el análisis completo de los Dockerfiles.

## Cómo repetirlo

- **Los resultados**, de los logs de las corridas:

  ```bash
  gh run view 46460721703 --repo ignaciocomp/tero-devops --log   # CI de main en a9e93bb
  gh run view 46466863506 --repo ignaciocomp/tero-devops --log   # CD: despliegue en Dev
  gh run view 46468389939 --repo ignaciocomp/tero-devops --log   # CD: prueba del rollback
  gh run view 46469940431 --repo ignaciocomp/tero-devops --log   # CD: corrida completa, de Dev a Prod
  ```

  Los conteos de Semgrep por severidad y las vulnerabilidades sin parche no salen en el log: están en el resumen de cada corrida, en la pestaña Summary.

- **Las pruebas, en local:** la prueba de humo con `bash scripts/smoke-test.sh` y el stack levantado ([README](../../README.md#comandos-útiles)), Newman con el comando de [`tests/newman/README.md`](../../tests/newman/README.md#cómo-correrla-en-local-contra-compose), `terraform test` desde `infra/`, como dice su [README](../../infra/README.md#6-pruebas-sin-aws), y pytest con el comando del [README de la Lambda](../../serverless/alertas/README.md#las-pruebas).
