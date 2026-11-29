# Lecciones aprendidas

Lo que aprendimos armando Tero, con lo que pasó y lo que cambiamos. Cada punto remite al PR, issue o documento donde está el detalle.

## Infraestructura y nube

**Probar los permisos antes del primer apply.** El Learner Lab deniega cosas que en una cuenta propia se dan por sentadas: crear roles, Cloud Map (y con él Service Connect) y `servicequotas`. Lo supimos corriendo el simulador de IAM sobre el rol del lab antes de aplicar, no a mitad de un apply. Por eso los servicios se llaman por un ALB interno y ECS usa `LabRole` (ADR 0005). En un proyecto nuevo, el spike de permisos va primero.

**Un ambiente nuevo no siempre se crea en un solo apply.** RDS crea solo la base `orders`, y catalog y carts no arrancan sin las suyas: con `wait_for_steady_state`, el primer apply fallaba. Lo resolvimos en tres fases, primero a mano y después en el CD (README de `infra/`, ADR 0007). La lección: probar el primer apply de cero, no solo los cambios sobre un ambiente que ya existe.

**Las sesiones que vencen rompen los apply largos.** Con credenciales de 4 horas, un apply cortado deja el lock tomado y el estado en `errored.tfstate`. Documentamos la salida paso a paso (README de `infra/`) y conviene reiniciar el reloj del lab antes de un apply largo.

**Sacar las claves del estado tiene su costo.** Las claves write-only no quedan en el estado, pero si un apply escribe solo la base o solo el secreto, quedan desparejadas. Lo encontramos revisando el #44, antes de que pasara, y quedó documentado cómo detectarlo y arreglarlo. Una decisión de seguridad también hay que pensarla en el caso de falla.

**El crédito es un requisito, no un detalle.** Dev prendido se comía USD 4,8 por día de un crédito de 40. Test y Prod pasaron a crearse en cada corrida del CD y a destruirse después, y Dev se pausa. Hubiera convenido estimar el costo por día al elegir la nube, no al tener Dev levantado.

## Observabilidad

**Una métrica puede no ver justo la falla que importa.** La primera versión de la alarma de 5xx dividía por `RequestCount`, que no cuenta los 503 que el ALB devuelve cuando ui no tiene ninguna tarea: con la tienda entera caída, la alarma no sonaba. Lo encontró la revisión del #46, y el total ahora suma `HTTPCode_ELB_503_Count`. Desde ahí, cada alarma se prueba también en el caso extremo: el servicio en 0 tareas.

**Los logs en un formato común valen más que muchos logs.** Con seis servicios en cuatro lenguajes, buscar un error pedía una expresión por servicio. Con el mismo JSON en los seis (#42), una consulta de Logs Insights los cubre a todos.

## CI/CD y GitHub

**El nombre de un job es parte de la protección de la rama.** Cuando un PR cambió el nombre del job de imágenes (para sumar Newman), los PRs abiertos quedaron esperando un check que ya no existía con ese nombre. Volver a correr el CI no alcanzaba: hacía falta un push o mergear `main` en cada uno. Ahora, antes de renombrar un check obligatorio, se avisa y se ordena el merge.

**Un filtro por ruta y un check obligatorio no se llevan.** El job de Terraform corre en cada PR, toque o no `infra/`: con un filtro por ruta, los PRs que no lo tocan nunca reportarían el check, y si es obligatorio, se quedarían esperando para siempre (ADR 0003).

**Borrar la rama base de un PR apilado lo cierra.** El #46 estaba apilado sobre el #44; al mergear el #44 y borrar su rama por la API, GitHub cerró el #46 en lugar de pasarlo a `main`. Hubo que restaurar la rama, reabrirlo y cambiarle la base. La próxima vez, primero se cambia la base del PR apilado y después se borra la rama.

**Un gate se prueba haciéndolo fallar.** Varias veces probamos que un gate funcionaba rompiendo a propósito lo que mira: una aserción de Newman (#52), una regla de Prod en `terraform test`, el formato de un `.tf`, cambios en el handler de la Lambda. Un gate que nunca vimos fallar puede estar pasando por la razón equivocada.

**Las imágenes oficiales también se abandonan.** La imagen `postman/newman` quedó sobre Node 16, sin soporte, con decenas de vulnerabilidades. Newman corre con `npx` sobre la imagen de Node, con la versión y la fecha de las dependencias fijas (ADR 0003). Fijar por digest no alcanza si lo que se fija está muerto.

**Las reglas por defecto no ven todo.** Gitleaks no detecta las credenciales de baja entropía del commit inicial (`retailpassword`, `admin`): hicieron falta reglas propias en `.gitleaks.toml` (ADR 0003).

## Trabajo en equipo

**El tablero solo sirve si se mueve.** Entre el 22 y el 28/11 nadie movió una tarjeta, aunque se mergearon y cerraron varios issues: el tablero quedó seis días atrasado. Ahora cada movimiento tiene un responsable y, antes de cada captura, un script compara el tablero con el estado real de los issues (`docs/gestion/README.md`).

**La revisión encuentra lo que las pruebas no.** Los problemas más serios (las claves desparejadas, la alarma ciega con la tienda caída, el orden del merge de los checks) salieron en revisiones, no en el CI. Revisar con tiempo, y con el código corriendo, rinde más que revisar el diff.

**Windows suma trampas propias.** El CLI de AWS termina la salida con CRLF en Git Bash, PowerShell 5.1 corta los argumentos que llevan un punto, Git Bash reescribe las rutas que empiezan con `/`, y un `.sh` con CRLF no corre. Cada una quedó anotada donde aparece (README de `infra/`, `.gitattributes`).

## Qué haríamos distinto

- Empezar por el spike de la nube y su costo, antes de escribir Terraform.
- Armar el CD temprano, aunque fuera solo hasta Dev: varias cosas (el primer apply, el zip de la Lambda) aparecieron recién al automatizar.
- Prender el workflow del Project que pasa a Hecho un issue al cerrarse, desde el primer día.
- Definir desde el principio qué checks son obligatorios y cómo se llaman, para no tener que renombrarlos con PRs abiertos.
