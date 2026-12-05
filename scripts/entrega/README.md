# Zip de la entrega

[`armar-zip.sh`](armar-zip.sh) arma el zip que se sube a Gestión ([#39](https://github.com/ignaciocomp/tero-devops/issues/39)): el repositorio con todo su historial, la documentación en PDF y las capturas del tablero. Clona GitHub, así que entra lo que está en `main` y en las otras ramas, no lo que hay en tu copia: el zip final se arma después de mergear el PR de cierre, que marca el congelamiento (ver [Plan e hitos](../../docs/gestion/README.md#plan-e-hitos)), con la captura de cierre ([#38](https://github.com/ignaciocomp/tero-devops/issues/38)) ya en `main`.

```bash
bash scripts/entrega/armar-zip.sh                  # deja el zip en ~/tero-entrega
bash scripts/entrega/armar-zip.sh /c/otra/carpeta  # o en otra carpeta, fuera del repo
```

- Corre en Git Bash, en Windows. Necesita git, `gh` logueado, node, Microsoft Edge, Docker levantado y el `tar.exe` de Windows. Tarda unos 2 minutos.
- Si algo falla, corta con un error y dice dónde quedó la carpeta de trabajo. El zip llega a la carpeta de salida solo si pasa todas las verificaciones: si ya había uno, recién ahí lo reemplaza. El resumen del final dice su SHA-256 (en PowerShell, `Get-FileHash`), para saber que el que subís es el de esa corrida.
- Antes de subirlo, abrí `documentacion/docs/gestion/README.pdf` y fijate que el anexo, al final, tenga la captura de cierre.

## Qué contiene

`tero-devops-entrega.zip`, de 40 MB como máximo:

| Carpeta | Qué tiene |
|---|---|
| `tero-devops/` | El clon, con `.git`: `main`, las otras ramas de GitHub (también como ramas locales) y los tags. Los archivos van con LF, como los guarda git |
| `documentacion/` | Un PDF por documento, con la ruta del repo: `documentacion/docs/adr/0001-imagenes-de-contenedor.pdf` |
| `capturas-del-tablero/` | Las capturas de `docs/gestion/` |

Pasan a PDF el README, `CONTRIBUTING.md`, todo `docs/` y los README de `infra/`, `serverless/`, `tests/` y `scripts/`. No pasan la plantilla de PR de `.github/`, que es el formulario de cada PR, ni nada de `src/`: es el código de la app, y nunca tuvo un README.

El `tar.exe` de Windows guarda los permisos como 666 en los archivos y 777 en las carpetas, y `unzip`, en Linux, los respeta: todo queda con escritura para cualquier usuario. Si lo extraés ahí, corré después `chmod -R go-w` sobre lo extraído. En Windows no cambia nada.

## Cómo se arma cada PDF

[`html-para-pdf.js`](html-para-pdf.js) arma una página por documento, y Edge la imprime en A4, con el documento, el commit y el número de página al pie.

- **HTML de GitHub.** Sale de la API de Markdown (`gh api markdown`, modo `gfm`): las tablas, el código resaltado y los títulos quedan como en GitHub, y los #N son links. El modo `gfm` es el de los comentarios: un salto de línea dentro de un párrafo o de un ítem corta la línea, y en un archivo del repo, no. Por eso cada párrafo va en una sola línea, y si un documento tiene un salto así, avisa.
- **Mermaid.** La API no dibuja los bloques mermaid: cada uno va como la imagen de su copia en `docs/diagramas/`. Si un bloque no es igual a ningún `.mmd` de ahí, corta, porque la imagen sería de otra versión.
- **Imágenes.** Los diagramas van en PNG, como dice [docs/diagramas](../../docs/diagramas/README.md); el resto, como están. Las que el texto enlaza pero no muestra, como las capturas de [docs/gestion](../../docs/gestion/README.md#capturas), se suman al final, en un anexo, y el link lleva ahí.
- **Links.** Los que van a otro archivo del repo apuntan a GitHub, al commit del PDF (`blob/<commit>/<ruta>`, con el ancla): funcionan desde cualquier lado y muestran la misma versión que el PDF, aunque `main` cambie después de la entrega. Los internos (`#...`) quedan dentro del PDF. Un link roto o un ancla que no existe se avisa, pero el PDF se arma igual. Los avisos se repiten al final de la salida.
- **Tablas.** El código de hasta 16 letras va entero. El más largo se corta en los espacios y después de `_`, `/` y `-`, y solo el que tiene un tramo de más de 16 letras sin cortes se puede partir en cualquier letra, para que la tabla no quede más ancha que la hoja.

## Qué verifica

- El zip pesa 40.000.000 bytes o menos: no sabemos cómo cuenta Gestión los 40 MB, y así entra de cualquier forma.
- Se extrae con PowerShell, y lo extraído es igual, archivo por archivo, a lo que entró.
- En lo extraído: `git status` limpio, con `core.autocrlf` en `false` y en `true`, y sin archivos ignorados; `git fsck` sin errores; `main` en el commit clonado y la misma cantidad de commits; un PDF por documento.
- Ni `.env` ni nada que ignore `.gitignore` (el estado de Terraform, `alarmas.auto.tfvars`, `node_modules`), aunque esté versionado con `git add -f`; el remoto sin credenciales y sin reflogs, que guardan el mail de quien clonó.
- Gitleaks, con la imagen y la configuración del CI, sin hallazgos en todo el historial, y que haya revisado cada commit que cambia texto: si git no puede leer el repo, Gitleaks no revisa nada y sale igual sin error.
- Cada captura de `docs/gestion/` también en el PDF de ese documento, como pide el [#38](https://github.com/ignaciocomp/tero-devops/issues/38): si el documento no la enlaza, no llega al anexo, y corta.
- Capturas de al menos tres momentos, como pide la letra, contadas por la fecha del nombre (`tablero-AAAA-MM-DD.png`). Si son menos, avisa y arma el zip igual.
