# Lecciones aprendidas

Lo que aprendimos armando Tero, con lo que pasó y lo que cambiamos. Cada punto remite al PR, issue o documento donde está el detalle.

## Infraestructura y nube

**Probar los permisos antes del primer apply.** El Learner Lab deniega cosas que en una cuenta propia se dan por sentadas: crear roles, Cloud Map (y con él Service Connect) y `servicequotas`. Lo supimos corriendo el simulador de IAM sobre el rol del lab antes de aplicar, no a mitad de un apply. Por eso los servicios se llaman por un ALB interno y ECS usa `LabRole` (ADR 0005). En un proyecto nuevo, el spike de permisos va primero.

**Que algo ande en compose no prueba el primer apply en la nube.** En compose, `init-db.sql` crea las bases de catalog y carts. RDS crea solo `orders`, y catalog y carts no arrancan sin las suyas: con `wait_for_steady_state`, el primer apply iba a fallar. Lo encontró la revisión del #44 leyendo el código, antes del primer apply. Dev se levantó en tres fases a mano, sin errores, y el CD lo automatiza (README de `infra/`, ADR 0007).

**Las sesiones que vencen pueden romper un apply largo.** No nos pasó: salió de la revisión del #44. Con credenciales de 4 horas, un apply cortado deja el lock tomado y el estado en `errored.tfstate`. Documentamos la salida paso a paso antes de necesitarla (README de `infra/`, "Si la sesión vence en medio de un apply"), y el CD guarda ese archivo cifrado si pasa en una corrida (ADR 0007).

**Sacar las claves del estado tiene su costo.** Las claves write-only no quedan en el estado, pero si un apply escribe solo la base o solo el secreto, quedan desparejadas. Lo encontramos revisando el #44, antes de que pasara, y quedó documentado cómo detectarlo y arreglarlo. Una decisión de seguridad también hay que pensarla en el caso de falla.

**El crédito es un requisito, no un detalle.** Estimamos el costo por día al elegir la nube (ADR 0005), pero no lo pusimos contra el crédito total: con USD 40, ni Dev solo llegaba a la defensa. Dev pasó a pausarse (ADR 0007), y ni así llega a la última semana de defensas. Así lo hicimos, como plantea el ADR 0005: el 2/12 recreamos Dev de cero para las pruebas del lab ([informe de observabilidad](informes/observabilidad.md)) y lo destruimos al terminar. Para la defensa se vuelve a crear con el CD o con `scripts/cd/desplegar.sh` (README, "Desplegar Dev desde cero").

## Observabilidad

**Una métrica puede no ver justo la falla que importa.** La primera versión de la alarma de 5xx dividía por `RequestCount`, que no cuenta los 503 que el ALB devuelve cuando ui no tiene ninguna tarea: con la tienda entera caída, la alarma no sonaba. Lo encontró la revisión del #46, y el total ahora suma `HTTPCode_ELB_503_Count`. Desde ahí, cada alarma se prueba también en el caso extremo: el servicio en 0 tareas.

**Los logs en un formato común valen más que muchos logs.** Con seis servicios en tres lenguajes, buscar un error pedía una expresión por servicio. Con el mismo JSON en los seis (#42), una consulta de Logs Insights los cubre a todos.

**Un runbook se prueba corriéndolo, no leyéndolo.** El 2/12 corrimos en Dev, de punta a punta, los runbooks de las alarmas, de la rotación de la clave y del rollback. Anduvieron todos, pero varios decían algo que no pasó así. Las alarmas de memoria tardaron menos de dos minutos y no tres o cuatro, porque CloudWatch evalúa con el umbral nuevo los minutos que ya tiene, y la de 5xx tardó seis, no tres o cuatro. El plan de bajar el umbral de memoria cambia también el dashboard, y el de la rotación trae una lectura en `<=` que la tabla no mostraba. Nada era grave, pero un plan que no coincide con el runbook es justo cuando el runbook dice que frenes. Ahora cada runbook cuenta qué pasó cuando se probó ([informe de observabilidad](informes/observabilidad.md)).

## CI/CD y GitHub

**El nombre de un job es parte de la protección de la rama.** Cuando un PR cambió el nombre del job de imágenes (para sumar Newman), los PRs abiertos quedaron esperando un check que ya no existía con ese nombre. Volver a correr el CI no alcanzaba: hacía falta un push o mergear `main` en cada uno. Ahora, antes de renombrar un check obligatorio, se avisa y se ordena el merge (ADR 0002, checks obligatorios).

**Un filtro por ruta y un check obligatorio no se llevan.** El job de Terraform corre en cada PR, toque o no `infra/`: con un filtro por ruta, los PRs que no lo tocan nunca reportarían el check, y si es obligatorio, se quedarían esperando para siempre (ADR 0003).

**Borrar la rama base de un PR apilado lo cierra.** El #46 estaba apilado sobre el #44; al mergear el #44 y borrar su rama por la API, GitHub cerró el #46 en lugar de pasarlo a `main`. Hubo que restaurar la rama, reabrirlo y cambiarle la base. La próxima vez, primero se cambia la base del PR apilado y después se borra la rama.

**Un gate se prueba haciéndolo fallar.** Varias veces probamos que un gate funcionaba rompiendo a propósito lo que mira: una aserción de Newman (#52), una regla de Prod en `terraform test`, el formato de un `.tf`, cambios en el handler de la Lambda. Un gate que nunca vimos fallar puede estar pasando por la razón equivocada. Y verlo fallar una vez no alcanza: a `terraform test` lo habíamos visto fallar con una regla de Prod, pero en la revisión del #44 seis regresiones siguieron en verde. Cinco estaban dentro de los módulos (Prod sin Multi-AZ ni NAT, servicios que no esperan el despliegue o que no se redespliegan, una clave que no llega a RDS) y una en los triggers que arma `services.tf` (admin fuera de `redeploy_triggers`). Las pruebas miraban las variables y no lo que planificaban los módulos. Desde el #47, cada una hace fallar la prueba del ambiente que la sufre.

**Un gate puede frenar el pipeline por algo que ningún cambio trajo.** El ADR 0003 lo prevé, y pasó el 1/12. Dos PRs pasaron el gate a las 00:07, con una base de Trivy que todavía no tenía una vulnerabilidad crítica de `cross-spawn`, que checkout trae por `rimraf`. Cuando se mergearon, a las 22:05, el CI de `main` ya la vio: el gate falló y sus imágenes no se publicaron, que es lo que tenía que pasar. También quedó frenado un PR de documentación, y el arreglo fueron tres líneas del `yarn.lock`. Lo que faltó fue enterarse antes: el advisory estaba en la base de GitHub desde el 30/11 a las 23:58, pero nosotros solo mirábamos la de Trivy, y solo cuando corre el CI (informe de seguridad).

**Volver a correr no siempre es inocuo.** El 2/12, un incidente de GitHub cortó la publicación del merge del #70 con un `EOF` de `docker push`. El runbook decía "volver a correr", pero para entonces el merge siguiente ya estaba publicado, y volver a correr el primero habría dejado `:main` en un commit anterior. No lo volvimos a correr: desplegamos el posterior, y el runbook [diagnosticar un pipeline](runbooks/diagnosticar-un-pipeline.md) ahora lo dice. Lo encontramos al ensayar el runbook con una falla real, no al escribirlo.

**Las imágenes oficiales también se abandonan.** La imagen `postman/newman` quedó sobre Node 16, sin soporte, con decenas de vulnerabilidades. Newman corre con `npx` sobre la imagen de Node, con la versión y la fecha de las dependencias fijas (ADR 0003). Fijar por digest no alcanza si lo que se fija está muerto.

**Las reglas por defecto no ven todo.** Gitleaks no detecta las credenciales de baja entropía del commit inicial (`retailpassword`, `admin`): hicieron falta reglas propias en `.gitleaks.toml` (ADR 0003).

## Trabajo en equipo

**El tablero solo sirve si se mueve.** Entre el 22 y el 28/11 nadie movió una tarjeta, aunque se mergearon y cerraron varios issues: el tablero quedó seis días atrasado. Le pusimos un responsable a cada movimiento y no alcanzó: entre el 29 y el 30/11 volvió a quedar quieto más de un día y medio. Antes de cada captura, un script compara el tablero con el estado real de los issues (`docs/gestion/README.md`).

**La revisión encuentra lo que las pruebas no.** Los problemas más serios (las claves desparejadas, la alarma ciega con la tienda caída, el orden del merge de los checks) salieron en revisiones, no en el CI. Revisar con tiempo, y con el código corriendo, rinde más que revisar el diff (las revisiones del #44, del #46 y del #54).

**Windows suma trampas propias.** El CLI de AWS termina la salida con CRLF en Git Bash, PowerShell 5.1 corta los argumentos que llevan un punto, Git Bash reescribe las rutas que empiezan con `/`, y un `.sh` con CRLF no corre. Cada una quedó anotada donde aparece (README de `infra/`, `.gitattributes`).

## Qué haríamos distinto

- Empezar por el spike de la nube y su costo, antes de escribir Terraform.
- Armar el CD temprano, aunque fuera solo hasta Dev: varias cosas (el zip de la Lambda, el falso negativo de `state list | grep -q`) aparecieron recién al automatizar.
- Prender el workflow del Project que pasa a Hecho un issue al cerrarse, desde el primer día.
- Definir desde el principio qué checks son obligatorios y cómo se llaman, para no tener que renombrarlos con PRs abiertos.
- Sumar Dependabot desde el primer día, como recomienda el informe de seguridad: avisa cuando una vulnerabilidad entra a la base de advisories de GitHub, sin esperar a un push.
