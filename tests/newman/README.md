# Pruebas de integración con Newman

`tero.postman_collection.json` es una colección de Postman (formato v2.1) que hace una compra completa a través de la UI: catálogo, carrito, checkout y orden. La corre Newman, el ejecutor de colecciones de Postman por línea de comandos. Es la prueba de integración entre microservicios que pide la letra (issue #19): la prueba de humo mira que cada servicio responda, y esta, que los datos pasen bien de un servicio al otro.

## Qué prueba cada request

Los seis requests van en orden, y cada uno usa los datos del anterior, como la tienda (`src/ui/public/index.html`). Cada uno tiene dos tests: el código de respuesta y lo que tiene que venir en el cuerpo.

| # | Request | Tramo | Qué comprueba |
|---|---|---|---|
| 1 | `GET /api/catalog/products` | ui → catalog → base (`catalogdb`) | 200, y una lista no vacía, cuyo primer producto tiene `id`, `name` y `price`. Ese producto se guarda: es el que se compra. |
| 2 | `POST /api/carts/{cartId}/items` | ui → carts → base (`cartdb`), escritura | 201, y el ítem que devuelve es el que se mandó: el `itemId` del producto y `quantity` 2. carts devuelve lo mismo que recibió, así que esto prueba que lo aceptó; que lo guardó lo prueba el request 3. |
| 3 | `GET /api/carts/{cartId}` | ui → carts → base (`cartdb`), lectura | 200, y el carrito tiene ese producto, solo, con `quantity` 2 y el `unitPrice` del catálogo. El ítem que devuelve se guarda para el checkout. |
| 4 | `POST /api/checkout/{cartId}/update` | ui → checkout → Redis | 201, y el `subtotal` es el precio del catálogo por 2. El checkout se arma con el ítem que devolvió el carrito. |
| 5 | `POST /api/checkout/{cartId}/submit` | checkout → orders → base (`orders`) | 201, y un `orderId` con formato de UUID, que se guarda. |
| 6 | `GET /api/orders` | ui → orders → base (`orders`), lectura | 200, y la orden del submit está en la lista, con el mail de la dirección y el producto, la cantidad y el precio del catálogo. |

Por qué está armada así:

- **Datos reales, como la tienda.** El carrito usa el producto que devolvió catalog, con su id y su precio, y el checkout se arma con lo que devuelve el carrito: el mismo camino que hace la página cuando alguien compra. Si catalog cambia sus campos, falla el primer request y no uno del medio.
- **Cada tramo se comprueba con el siguiente.** El carrito lee lo que acaba de escribir. checkout responde al update recién cuando Redis guardó el checkout, y el submit lo vuelve a leer de Redis: si Redis no lo guardó, el submit da 500. El último request busca el id que checkout recibió de orders, y comprueba que el precio del catálogo llegó igual hasta la orden: si el carrito o el checkout lo cambian en el camino, falla.
- **El 200 no alcanza.** Si falla la consulta a la base, orders responde 200 con `null` (`listOrders` no mira el error). Por eso el último test busca la orden en el cuerpo y no se queda con el código.
- **Un carrito nuevo en cada corrida.** El pre-request de la colección genera `cartId` (`newman-<hora>-<número al azar>`) si todavía no hay uno, y el último request lo borra. Así la colección se puede repetir contra el mismo stack, o contra un ambiente que usa otra gente al mismo tiempo.
- **Sin datos de una corrida anterior.** Antes de leer el carrito se borra el ítem guardado del carrito anterior, y el submit borra `orderId` antes de correr: si un request falla, el siguiente no puede usar datos viejos y pasar por bueno.
- **`GET /api/orders` no pagina ni limita.** Devuelve todas las órdenes, con sus ítems, de la más nueva a la más vieja (`listOrders` en `src/orders/main.go`). La búsqueda es por id en la lista entera, y no por posición, porque otro cliente pudo comprar en el medio. Así no falla por la cantidad de órdenes. Lo que sí crece es la respuesta: en un ambiente con muchas órdenes el request tarda más, y `--timeout-request 10000` le deja 10 s. Si un día no alcanza, hay que paginar `/orders` y arreglar también el proxy de la UI, que hoy rompe la query string de `/api/orders`: `/api/orders?page=2` le llega a orders como `/orders/?page=2`, orders responde 301 a `/orders?page=2`, y esa dirección la atiende la UI, que da 404. Con la más nueva primero, la orden recién creada va a seguir estando en la primera página.
- **Nombres con comillas.** El nombre del producto se guarda escapado para JSON antes de ir al cuerpo del checkout, porque desde el panel de admin se puede cargar cualquier nombre.

Cada corrida deja un carrito y una orden a nombre de "Newman Prueba", con el mail `newman@example.com`. En el CI no importa, porque el stack se baja con `down -v`. Contra un ambiente de AWS se acumulan, porque orders no tiene cómo borrar órdenes: el mail sirve para reconocerlas.

## Cómo correrla en local, contra compose

Con el stack levantado (`docker compose up -d`, igual que para la prueba de humo), desde la raíz del repo, en Git Bash. Si lo acabás de levantar, corré antes `bash scripts/smoke-test.sh`, que espera a que responda cada servicio: los servicios no tienen healthcheck, y hasta que arrancan los backends el proxy de la UI responde 504.

```bash
MSYS_NO_PATHCONV=1 docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -e npm_config_before=2026-11-27T00:00:00Z -e npm_config_ignore_scripts=true \
  -e npm_config_update_notifier=false \
  --network tero_default \
  -v "$(pwd -W)/tests/newman:/etc/newman:ro" \
  -w /etc/newman node:24.22.3-alpine@sha256:116b800c3754b440ee0aa3ed2f20f5bf3d99a554bfd9adeea09ea8017f6e85f5 \
  npx --yes newman@6.2.3 run tero.postman_collection.json \
  --env-var baseUrl=http://ui:8080 --timeout-request 10000
```

- Es el comando del paso del CI, sin los reportes JUnit y JSON. La imagen, la versión de Newman y la fecha son las de `NEWMAN_IMAGE`, `NEWMAN_VERSION` y `NEWMAN_DEPS_BEFORE` en `.github/workflows/ci.yml`: si cambian ahí, hay que cambiarlas acá.
- `tero_default` es la red que arma compose para el proyecto: `<proyecto>_default`. Sin `-p`, el proyecto se llama como la carpeta del repo, en minúsculas: `tero` si la carpeta es `Tero`, y `tero-devops` si la clonaste con el nombre del repo (la red, entonces, es `tero-devops_default`). Con `docker compose -p tero up -d`, como el CI, siempre es `tero_default`. `docker network ls` las lista.
- `MSYS_NO_PATHCONV=1` y `$(pwd -W)` evitan que Git Bash reescriba las rutas del `-v`. En Linux o macOS van sin `MSYS_NO_PATHCONV=1` y con `$(pwd)`.
- Cada corrida baja Newman de npm, unos 15 s: con `--rm`, la caché de npm se borra junto con el contenedor. Los avisos `npm warn deprecated` y el `DEP0176` de Node son de las dependencias de Newman y no cambian el resultado.
- Sale con 0 si pasan todas las aserciones y con 1 si falla alguna (`echo $?`).
- `--timeout-request 10000` no es opcional: el proxy de la UI no tiene timeout hacia los backends, así que con uno colgado el request no termina nunca. Con el flag, falla a los 10 s.

Sin Docker también se puede, con Node instalado:

```bash
npx --yes --ignore-scripts --before=2026-11-27T00:00:00Z newman@6.2.3 run tests/newman/tero.postman_collection.json --timeout-request 10000
```

Instala las mismas versiones que el CI y sin scripts de instalación, pero corre con el Node de tu máquina (en PowerShell, `npx.cmd`). `baseUrl` ya apunta a `http://127.0.0.1:8080`. También se puede importar la colección en Postman, que sirve para editar los tests: ahí el timeout se fija en Settings > General > Request timeout, que por defecto es 0, sin límite.

## Cómo corre en el CI

- El paso "Pruebas de integración (Newman)" del job `imagenes` corre después de la prueba de humo, contra el mismo stack, levantado con las imágenes que se acaban de escanear. También corre si falló la prueba de humo, siempre que el stack haya levantado, así una corrida muestra las dos cosas.
- Si falla una aserción, Newman sale con 1: falla el paso, falla el job, "Diagnóstico si algo falló" muestra los logs de los contenedores y `publicar` no corre. Eso es lo que frena el pipeline.
- Si Newman no corre ninguna aserción, el paso falla igual. Con una colección que quedó sin tests, por un error al editarla, Newman sale con 0.
- "Subir el reporte de Newman" sube el reporte JUnit como artifact `newman`, por 30 días, también cuando Newman falló. Si Newman no llegó a correr, porque falló algo antes, no sube nada.
- El resumen de la corrida (pestaña Summary) dice cuántas aserciones pasaron y, si algo falló, muestra una tabla con el request, la prueba y el detalle de cada falla.
- Por qué Newman corre con `npx` sobre la imagen de Node, y no con la imagen oficial de Newman: [ADR 0003](../../docs/adr/0003-ci-y-quality-gates.md#pruebas-de-integración-newman).

## Cómo se ve una falla

Así se ve con checkout frenado (`docker compose stop checkout`). Los tests que pasan llevan `✓`, y los que fallan, un número:

```text
→ 3. Carrito: leer el carrito
  GET http://ui:8080/api/carts/newman-1795899184589-191154 [200 OK, 303B, 6ms]
  ✓  responde 200
  ✓  el carrito tiene el producto con la cantidad y el precio del catálogo

→ 4. Checkout: cargar el carrito y la dirección
  POST http://ui:8080/api/checkout/newman-1795899184589-191154/update [500 Internal Server Error, 262B, 8s]
  1. responde 201
  2. el subtotal es precio × cantidad

→ 5. Checkout: confirmar la compra
  POST http://ui:8080/api/checkout/newman-1795899184589-191154/submit [500 Internal Server Error, 262B, 8s]
  3. responde 201
  4. devuelve el id de la orden que creó orders

→ 6. Órdenes: la orden quedó guardada
  GET http://ui:8080/api/orders [200 OK, 24.01kB, 6ms]
  ✓  responde 200
  5. la orden del submit está en la lista, con el ítem y el mail del checkout
```

Al final, la tabla de fallas trae el detalle de cada número:

```text
  #  failure         detail

 1.  AssertionError  responde 201
                     expected response to have status code 201 but got 500
                     at assertion:0 in test-script
                     inside "4. Checkout: cargar el carrito y la dirección"

 2.  JSONError       el subtotal es precio × cantidad
                     Unexpected token 'E' at 1:1
                     Error occurred while trying to proxy: ui:8080/checkout/newman-1795899184589-191
 ...
 5.  AssertionError  la orden del submit está en la lista, con el ítem y el mail del checkout
                     el id que devolvió el submit: expected undefined to be a string
                     at assertion:1 in test-script
                     inside "6. Órdenes: la orden quedó guardada"
```

Hay que mirar primero la primera falla: las siguientes suelen ser consecuencia. Acá el problema es checkout (el proxy de la UI no lo encuentra y responde 500), y por eso no hay `orderId` y falla también el último test. `/api/orders` sí respondió con la lista de órdenes: orders y su base andan. En el CI, la misma lista aparece en el resumen de la corrida.

## Contra un ambiente de AWS

El mismo comando, con dos cambios: sin `--network`, porque el contenedor sale a internet por la red por defecto de Docker, y con `baseUrl` = la `ui_url` del ambiente. Es una salida de Terraform, que llega con el PR #44 (`infra/`): ya trae el `http://` adelante y no termina en `/`. Si la escribís a mano, va sin la barra del final: con la barra, las URLs quedan `//api/...` y todos los requests dan 404.

```bash
# Con infra/ (PR #44) inicializada para ese ambiente, como explica infra/README.md
UI_URL="$(terraform -chdir=infra output -raw ui_url)"

MSYS_NO_PATHCONV=1 docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -e npm_config_before=2026-11-27T00:00:00Z -e npm_config_ignore_scripts=true \
  -e npm_config_update_notifier=false \
  -v "$(pwd -W)/tests/newman:/etc/newman:ro" \
  -w /etc/newman node:24.22.3-alpine@sha256:116b800c3754b440ee0aa3ed2f20f5bf3d99a554bfd9adeea09ea8017f6e85f5 \
  npx --yes newman@6.2.3 run tero.postman_collection.json \
  --env-var "baseUrl=$UI_URL" --timeout-request 10000
```

- Cada corrida crea una orden de verdad en la base de ese ambiente (la de "Newman Prueba"). En Dev y Test no molesta. En Prod, decidilo antes de correrla.
- Si el ambiente tiene muchas órdenes y `/api/orders` tarda más de 10 s, subí `--timeout-request`.
- El CD puede correrla igual después de cada despliegue, como gate antes de pasar al ambiente siguiente.
