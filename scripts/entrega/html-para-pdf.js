// Arma las páginas que armar-zip.sh imprime en PDF con Edge, una por documento Markdown.
// armar-zip.sh lo llama dos veces, antes y después de pasar cada documento por la API de
// Markdown de GitHub:
//
//   node html-para-pdf.js markdown <clon> <trabajo> <documento.md>...
//     Copia cada documento en <trabajo>/md/, con los bloques mermaid cambiados por su imagen de
//     docs/diagramas: la API no los dibuja.
//   node html-para-pdf.js html <clon> <trabajo> <documento.md>...
//     Toma lo que devolvió la API (<trabajo>/api/) y arma la página para imprimir
//     (<trabajo>/html/): A4, ids en los títulos, imágenes con su ruta en el clon, links a GitHub y
//     un anexo con las imágenes que el texto enlaza pero no muestra. Deja en <trabajo>/imagenes
//     las imágenes que entraron a cada página (una línea por imagen: documento, tab, ruta) y en
//     <trabajo>/avisos, los avisos, para que armar-zip.sh los repita al final.
//
// Lee también <trabajo>/archivos, los archivos versionados del clon (git ls-files -z),
// <trabajo>/commit, lo que va al pie de cada página, y <trabajo>/sha, el commit completo al que
// apuntan los links. Los criterios están en scripts/entrega/README.md.
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');

const GITHUB = 'https://github.com/ignaciocomp/tero-devops';
const DIAGRAMAS = 'docs/diagramas/';
const IMAGEN = /\.(png|jpe?g|gif|svg|webp)$/i;
// Un link con esquema (https:, mailto:) o que empieza con //: no es un archivo del repo.
const EXTERNO = /^([a-z][a-z0-9+.-]*:|\/\/)/i;

const [modo, clon, trabajo, ...documentos] = process.argv.slice(2);
let avisos = 0;
// El commit del clon, completo: los links a otros archivos del repo van a esa versión.
let sha = '';

function salir(mensaje) {
  process.stderr.write(`ERROR: ${mensaje}\n`);
  process.exit(1);
}

function avisar(mensaje) {
  avisos += 1;
  process.stderr.write(`AVISO: ${mensaje}\n`);
  fs.appendFileSync(`${trabajo}/avisos`, `${mensaje}\n`, 'utf8');
}

function leer(archivo) {
  return fs.readFileSync(archivo, 'utf8');
}

function escribir(archivo, contenido) {
  fs.mkdirSync(path.posix.dirname(archivo), { recursive: true });
  fs.writeFileSync(archivo, contenido, 'utf8');
}

function sinExtension(doc) {
  return doc.replace(/\.md$/i, '');
}

// Los archivos versionados del clon, y las carpetas que los contienen.
function versionados() {
  const archivos = new Set(leer(`${trabajo}/archivos`).split('\0').filter(Boolean));
  const carpetas = new Set();
  for (const archivo of archivos) {
    for (let c = path.posix.dirname(archivo); c !== '.' && !carpetas.has(c); c = path.posix.dirname(c)) {
      carpetas.add(c);
    }
  }
  return { archivos, carpetas };
}

// ---------------------------------------------------------------------------------------------
// Bloques mermaid
// ---------------------------------------------------------------------------------------------

// Sin comentarios de Mermaid (%%, que no cambian el dibujo: los .mmd empiezan con uno que dice de
// dónde salen), sin espacios al final de las líneas ni líneas vacías al principio y al final. Así
// se compara un bloque con su copia en docs/diagramas aunque una tenga CRLF y la otra LF. Las
// directivas (%%{init: ...}%%) sí cambian el dibujo, así que se comparan.
function normalizar(texto) {
  return texto
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .filter((linea) => !/^\s*%%(?!\{)/.test(linea))
    .map((linea) => linea.trimEnd())
    .join('\n')
    .replace(/^\n+|\n+$/g, '');
}

// Cada .mmd de docs/diagramas, por su contenido.
function fuentesMermaid(repo) {
  const fuentes = new Map();
  for (const archivo of repo.archivos) {
    if (archivo.startsWith(DIAGRAMAS) && archivo.endsWith('.mmd')) {
      fuentes.set(normalizar(leer(`${clon}/${archivo}`)), archivo.slice(0, -'.mmd'.length));
    }
  }
  return fuentes;
}

const APERTURA = /^( {0,3})(`{3,}|~{3,})[ \t]*([^\s`]*)/;

function cierraElBloque(linea, valla) {
  const resto = linea.replace(/^ {0,3}/, '').trimEnd();
  return resto.length >= valla.length && resto.split('').every((c) => c === valla[0]);
}

// Cambia cada bloque mermaid por la imagen exportada de su copia en docs/diagramas (el PNG, o el
// SVG si no hay PNG). Un bloque sin copia idéntica corta: la imagen podría ser de otra versión.
function cambiarMermaid(doc, md, fuentes, repo) {
  const lineas = md.split(/\r?\n/);
  const salida = [];
  const imagenes = [];
  let i = 0;
  while (i < lineas.length) {
    const apertura = APERTURA.exec(lineas[i]);
    if (!apertura) {
      salida.push(lineas[i]);
      i += 1;
      continue;
    }
    const [, sangria, valla, lenguaje] = apertura;
    let fin = i + 1;
    while (fin < lineas.length && !cierraElBloque(lineas[fin], valla)) fin += 1;
    if (lenguaje.toLowerCase() !== 'mermaid') {
      salida.push(...lineas.slice(i, fin + 1));
      i = fin + 1;
      continue;
    }
    const codigo = lineas
      .slice(i + 1, fin)
      .map((linea) => linea.slice(Math.min(sangria.length, linea.length - linea.trimStart().length)))
      .join('\n');
    const fuente = fuentes.get(normalizar(codigo));
    if (!fuente) {
      salir(
        `${doc}: el bloque mermaid de la línea ${i + 1} no es igual a ningún .mmd de ${DIAGRAMAS}, ` +
          'así que no hay una imagen exportada de esa versión. Actualizá la copia y regenerá la ' +
          'imagen, como dice docs/diagramas/README.md.',
      );
    }
    const imagen = [`${fuente}.png`, `${fuente}.svg`].find((archivo) => repo.archivos.has(archivo));
    if (!imagen) salir(`${doc}: el bloque mermaid de la línea ${i + 1} es ${fuente}.mmd, que no tiene PNG ni SVG.`);
    const relativa = path.posix.relative(path.posix.dirname(doc), imagen);
    salida.push(`${sangria}![${path.posix.basename(fuente)}](${relativa})`);
    imagenes.push(path.posix.basename(imagen));
    i = fin + 1;
  }
  return { md: salida.join('\n'), imagenes };
}

function prepararMarkdown() {
  const repo = versionados();
  const fuentes = fuentesMermaid(repo);
  for (const doc of documentos) {
    const { md, imagenes } = cambiarMermaid(doc, leer(`${clon}/${doc}`), fuentes, repo);
    escribir(`${trabajo}/md/${doc}`, md);
    if (imagenes.length > 0) {
      process.stdout.write(`  ${doc}: bloques mermaid cambiados por su imagen (${imagenes.join(', ')})\n`);
    }
  }
}

// ---------------------------------------------------------------------------------------------
// HTML
// ---------------------------------------------------------------------------------------------

const ENTIDADES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };

function decodificar(texto) {
  return texto.replace(/&(#x[0-9a-f]+|#[0-9]+|[a-z]+);/gi, (entidad, nombre) => {
    if (nombre[0] !== '#') return ENTIDADES[nombre.toLowerCase()] ?? entidad;
    const hexa = nombre[1] === 'x' || nombre[1] === 'X';
    return String.fromCodePoint(Number.parseInt(nombre.slice(hexa ? 2 : 1), hexa ? 16 : 10));
  });
}

function escapar(texto) {
  return texto.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

function decodificarUri(texto) {
  try {
    return decodeURIComponent(texto);
  } catch {
    return texto;
  }
}

function textoPlano(html) {
  return decodificar(html.replace(/<[^>]*>/g, '')).trim();
}

// El id que GitHub le da a un título: en minúsculas, sin signos y con guiones en vez de espacios.
function slug(texto) {
  return texto
    .toLowerCase()
    .replace(/[^\p{L}\p{M}\p{N}\p{Pc} -]/gu, '')
    .replace(/ /g, '-');
}

// La API no les pone id a los títulos: sin eso, los links internos (#capturas) no van a ningún
// lado. Los repetidos llevan -1, -2, como en GitHub.
function ponerIds(html) {
  const ocurrencias = new Map();
  const ids = new Set();
  const conIds = html
    .replace(/<a\b[^>]*\bclass="anchor"[^>]*>[\s\S]*?<\/a>/g, '')
    .replace(/<h([1-6])\b([^>]*)>([\s\S]*?)<\/h\1>/g, (titulo, nivel, atributos, contenido) => {
      const base = slug(textoPlano(contenido));
      let id = base;
      while (ocurrencias.has(id)) {
        const n = ocurrencias.get(base) + 1;
        ocurrencias.set(base, n);
        id = `${base}-${n}`;
      }
      ocurrencias.set(id, 0);
      ids.add(id);
      return `<h${nivel} id="${escapar(id)}"${atributos}>${contenido}</h${nivel}>`;
    });
  return { html: conIds, ids };
}

// La ruta en el repo de un link relativo al documento (o a la raíz, si empieza con /). null si
// se sale del repo.
function resolver(doc, destino) {
  const unida = path.posix.normalize(
    destino.startsWith('/') ? `./${destino.replace(/^\/+/, '')}` : `${path.posix.dirname(doc)}/${destino}`,
  );
  if (unida === '..' || unida.startsWith('../')) return null;
  return unida === '.' || unida === './' ? '' : unida.replace(/\/+$/, '');
}

function cortar(href) {
  const almohadilla = href.indexOf('#');
  const sinFragmento = almohadilla === -1 ? href : href.slice(0, almohadilla);
  const pregunta = sinFragmento.indexOf('?');
  return {
    ruta: pregunta === -1 ? sinFragmento : sinFragmento.slice(0, pregunta),
    fragmento: almohadilla === -1 ? '' : href.slice(almohadilla),
  };
}

// Un permalink de GitHub: el archivo (blob) o la carpeta (tree) en el commit del PDF, no en main.
// Así el link muestra la misma versión que el PDF, aunque main cambie después de la entrega.
function enGithub(ruta, fragmento, tipo) {
  if (ruta === '') return `${GITHUB}/tree/${sha}${fragmento}`;
  const codificada = ruta.split('/').map(encodeURIComponent).join('/');
  return `${GITHUB}/${tipo}/${sha}/${codificada}${fragmento}`;
}

function archivoDelClon(ruta) {
  return pathToFileURL(`${clon}/${ruta}`).href;
}

function idDeImagen(ruta) {
  return `imagen-${ruta.toLowerCase().replace(/[^a-z0-9]+/g, '-')}`;
}

// Hasta este largo, un código entra en cualquier columna de una tabla.
const CODIGO_CORTO = 16;

// Cómo se corta un código en una tabla (ver el CSS): el corto, nunca ("corto"); el largo, en los
// espacios y después de un _, una / o un guion; y el que tiene un tramo largo sin esos cortes,
// también en cualquier letra ("largo").
function claseDeCodigo(html) {
  const texto = textoPlano(html);
  if (texto.length <= CODIGO_CORTO) return 'corto';
  const tramo = Math.max(...texto.split(/(?<=[\s_/-])/).map((parte) => parte.trim().length));
  return tramo > CODIGO_CORTO ? 'largo' : '';
}

function conClase(apertura, clase) {
  return /\bclass="/.test(apertura)
    ? apertura.replace(/\bclass="/, `class="${clase} `)
    : apertura.replace(/^<code\b/, `<code class="${clase}"`);
}

// Los diagramas van en PNG, como dice docs/diagramas/README.md: el SVG es para verlos en el repo.
function paraImprimir(ruta, repo) {
  const png = ruta.replace(/\.svg$/i, '.png');
  return ruta.startsWith(DIAGRAMAS) && png !== ruta && repo.archivos.has(png) ? png : ruta;
}

function reescribir(doc, html, repo, idsDe) {
  const mostradas = new Set();
  const impresas = new Set(); // las que entran a la página: las del texto y las del anexo
  const anexo = [];
  const internos = [];

  // La API envuelve cada imagen en un link a sí misma: en el PDF no sirve.
  let cuerpo = html.replace(
    /<a\b[^>]*\bhref="([^"]*)"[^>]*>\s*(<img\b[^>]*\bsrc="([^"]*)"[^>]*>)\s*<\/a>/g,
    (link, href, img, src) => (href === src ? img : link),
  );

  // Imágenes: con la ruta completa en el clon, así Edge las mete en el PDF.
  cuerpo = cuerpo.replace(/<img\b([^>]*?)\bsrc="([^"]*)"/g, (img, antes, src) => {
    const destino = decodificar(src);
    if (EXTERNO.test(destino)) return img;
    const ruta = resolver(doc, decodificarUri(cortar(destino).ruta));
    if (ruta === null || !repo.archivos.has(ruta)) salir(`${doc}: la imagen ${destino} no está en el repo.`);
    const elegida = paraImprimir(ruta, repo);
    mostradas.add(ruta).add(elegida);
    impresas.add(elegida);
    return `<img${antes}src="${escapar(archivoDelClon(elegida))}"`;
  });

  // Links: los internos quedan en el PDF; los que van a otro archivo del repo, a GitHub; los que
  // van a una imagen que el documento no muestra, al anexo.
  const destinoDelLink = (href) => {
    if (href.startsWith('#')) {
      internos.push(href);
      return href;
    }
    if (EXTERNO.test(href)) return href;
    const { ruta: relativa, fragmento } = cortar(href);
    const ruta = resolver(doc, decodificarUri(relativa));
    if (ruta === null) {
      avisar(`${doc}: el link ${href} sale del repo; queda como está.`);
      return href;
    }
    if (ruta === doc) {
      if (fragmento) internos.push(fragmento);
      return fragmento || '#';
    }
    if (repo.archivos.has(ruta)) {
      if (IMAGEN.test(ruta) && !mostradas.has(ruta)) {
        if (!anexo.includes(ruta)) anexo.push(ruta);
        return `#${idDeImagen(ruta)}`;
      }
      const ids = idsDe.get(ruta);
      if (fragmento.length > 1 && ids && !ids.has(decodificarUri(fragmento.slice(1)))) {
        avisar(`${doc}: el link ${href} va a un título que no existe en ${ruta}.`);
      }
      return enGithub(ruta, fragmento, 'blob');
    }
    if (ruta === '' || repo.carpetas.has(ruta)) return enGithub(ruta, fragmento, 'tree');
    avisar(`${doc}: el link ${href} va a ${ruta}, que no está en el repo.`);
    return enGithub(ruta, fragmento, 'blob');
  };
  cuerpo = cuerpo.replace(
    /<a\b([^>]*?)\bhref="([^"]*)"/g,
    (link, antes, href) => `<a${antes}href="${escapar(destinoDelLink(decodificar(href)))}"`,
  );

  // En las tablas, un nombre largo en código (una variable, una ruta) se corta después de un _ o
  // una /, y no en cualquier letra. Cada código lleva la clase que dice cómo se corta. El corto va
  // sin <wbr>: Edge corta en un <wbr> aunque el código tenga nowrap.
  cuerpo = cuerpo.replace(/<(td|th)\b([^>]*)>([\s\S]*?)<\/\1>/g, (celda, etiqueta, atributos, contenido) => {
    const conCortes = contenido.replace(/(<code\b[^>]*>)([\s\S]*?)(<\/code>)/g, (codigo, apertura, texto, cierre) => {
      const clase = claseDeCodigo(texto);
      const cortes = clase === 'corto' ? texto : texto.replace(/[_/]/g, '$&<wbr>');
      return `${clase ? conClase(apertura, clase) : apertura}${cortes}${cierre}`;
    });
    return `<${etiqueta}${atributos}>${conCortes}</${etiqueta}>`;
  });

  for (const ruta of anexo) impresas.add(ruta);
  if (anexo.length > 0) {
    const figuras = anexo.map(
      (ruta) =>
        `<figure id="${idDeImagen(ruta)}">\n` +
        `<figcaption><a href="${escapar(enGithub(ruta, '', 'blob'))}"><code>${escapar(ruta)}</code></a></figcaption>\n` +
        `<img src="${escapar(archivoDelClon(ruta))}" alt="${escapar(ruta)}">\n` +
        '</figure>',
    );
    cuerpo +=
      '\n<section class="anexo">\n' +
      '<h2 id="anexo-del-pdf">Anexo del PDF: imágenes enlazadas</h2>\n' +
      '<p>No está en el documento del repo: el PDF suma acá las imágenes que el texto enlaza, en el ' +
      'orden en que aparecen, para que se vean sin abrir el repo.</p>\n' +
      `${figuras.join('\n')}\n</section>\n`;
  }

  return { cuerpo, anexo, internos, impresas };
}

// El pie de cada página: el documento y el commit a la izquierda, el número de página a la derecha.
function cssDePagina(pie) {
  const letra = 'font: 7.5pt "Segoe UI", Arial, sans-serif; color: #6e7781;';
  return `@page {
  size: A4;
  margin: 16mm 16mm 18mm;
  @bottom-left { content: ${JSON.stringify(pie)}; ${letra} }
  @bottom-right { content: counter(page) " / " counter(pages); ${letra} }
}`;
}

const CSS = `
html { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
body {
  margin: 0;
  background: #fff;
  color: #1f2328;
  font-family: "Segoe UI", "Helvetica Neue", Arial, sans-serif;
  font-size: 10pt;
  line-height: 1.45;
  overflow-wrap: break-word;
}
h1, h2, h3, h4, h5, h6 { margin: 1.1em 0 .45em; line-height: 1.25; font-weight: 600; break-after: avoid; }
h1 { margin-top: 0; padding-bottom: .2em; border-bottom: 1px solid #d0d7de; font-size: 19pt; }
h2 { padding-bottom: .15em; border-bottom: 1px solid #d8dee4; font-size: 14.5pt; }
h3 { font-size: 12pt; }
h4, h5, h6 { font-size: 10.5pt; }
p, ul, ol, dl, pre, blockquote, table, .highlight { margin: 0 0 .65em; }
ul, ol { padding-left: 1.6em; }
li + li, li > ul, li > ol { margin-top: .15em; }
a { color: #0969da; text-decoration: none; }
strong { font-weight: 600; }
code, pre { font-family: Consolas, "Cascadia Mono", "Courier New", monospace; }
code { padding: .1em .3em; border-radius: 4px; background: #eff1f3; font-size: 88%; }
pre {
  padding: 8px 10px;
  border: 1px solid #e3e6ea;
  border-radius: 5px;
  background: #f6f8fa;
  font-size: 8.3pt;
  line-height: 1.38;
  white-space: pre-wrap;
  overflow-wrap: anywhere;
}
pre code { padding: 0; border-radius: 0; background: none; font-size: inherit; }
.highlight pre { margin: 0; }
blockquote { margin-left: 0; padding: 0 .9em; border-left: .25em solid #d0d7de; color: #59636e; }
hr { height: 0; margin: 1.2em 0; border: 0; border-top: 1px solid #d0d7de; }
markdown-accessiblity-table { display: block; }
table { max-width: 100%; border-collapse: collapse; font-size: 8.5pt; line-height: 1.35; }
th, td { padding: 3px 6px; border: 1px solid #d0d7de; text-align: left; vertical-align: top; }
th { background: #f6f8fa; font-weight: 600; }
thead { display: table-header-group; }
tr { break-inside: avoid; }
/* En una tabla, el código corto no se corta. El que tiene un tramo largo sin cortes se puede
   cortar en cualquier letra si no entra: mejor eso que una tabla más ancha que la hoja, cortada en
   el borde. Solo ese: con anywhere, la columna se puede achicar hasta una letra, y el ancho
   automático parte también palabras cortas, como "valida/te". */
table code { font-size: 92%; }
table code.corto { white-space: nowrap; }
table code.largo { overflow-wrap: anywhere; }
img { max-width: 100%; max-height: 235mm; }
figure { margin: 0 0 1.2em; break-inside: avoid; }
figcaption { margin-bottom: .3em; font-size: 8.5pt; }
.anexo { break-before: page; }
.contains-task-list { padding-left: .4em; list-style: none; }
/* Resaltado de código, con los colores de GitHub */
.pl-c { color: #59636e; font-style: italic; }
.pl-c1, .pl-ent, .pl-mh { color: #0550ae; }
.pl-s, .pl-pds, .pl-sr { color: #0a3069; }
.pl-k { color: #cf222e; }
.pl-en, .pl-e { color: #6639ba; }
.pl-v, .pl-smw { color: #953800; }
.pl-smi, .pl-s1 { color: #1f2328; }
.pl-mi1 { color: #116329; }
.pl-md { color: #82071e; }
`;

function pagina(doc, titulo, cuerpo, commit) {
  return `<!doctype html>
<html lang="es">
<head>
<meta charset="utf-8">
<title>${escapar(titulo)}</title>
<style>
${cssDePagina(`tero-devops · ${doc} · ${commit}`)}
${CSS}</style>
</head>
<body>
${cuerpo}
</body>
</html>
`;
}

// La API, en modo gfm, convierte cada salto de línea dentro de un párrafo o de un ítem en un <br>,
// como en los comentarios de GitHub. En un archivo del repo, GitHub junta esas líneas. Los saltos
// que el documento marca a propósito son un <br>, o una línea que termina con dos espacios o con \.
const BR = /<br\s*\/?>/gi;

// Los saltos marcados, fuera de los bloques de código. Puede contar de más (dos espacios al final
// de un párrafo no son un <br>): el aviso puede no ver un salto sin marcar, pero no avisa de más.
function saltosMarcados(md) {
  let marcados = 0;
  let valla = null;
  for (const linea of md.split(/\r?\n/)) {
    if (valla) {
      if (cierraElBloque(linea, valla)) valla = null;
      continue;
    }
    const apertura = APERTURA.exec(linea);
    if (apertura) {
      valla = apertura[2];
      continue;
    }
    marcados += (linea.match(BR) ?? []).length;
    if (/( {2,}|\\)$/.test(linea)) marcados += 1;
  }
  return marcados;
}

function armarPaginas() {
  const repo = versionados();
  const commit = leer(`${trabajo}/commit`).trim();
  sha = leer(`${trabajo}/sha`).trim();
  if (!/^([0-9a-f]{40}|[0-9a-f]{64})$/.test(sha)) salir(`${trabajo}/sha no tiene un commit completo: "${sha}".`);
  // Primero los ids de todos los documentos, para revisar también los links entre ellos.
  const paginas = documentos.map((doc) => ({ doc, ...ponerIds(leer(`${trabajo}/api/${sinExtension(doc)}.html`)) }));
  const idsDe = new Map(paginas.map(({ doc, ids }) => [doc, ids]));
  const imagenes = [];

  for (const { doc, html, ids } of paginas) {
    const { cuerpo, anexo, internos, impresas } = reescribir(doc, html, repo, idsDe);
    for (const imagen of impresas) imagenes.push(`${doc}\t${imagen}\n`);
    for (const imagen of anexo) ids.add(idDeImagen(imagen));
    const sueltos = (html.match(BR) ?? []).length - saltosMarcados(leer(`${trabajo}/md/${doc}`));
    if (sueltos > 0) {
      avisar(
        `${doc}: tiene ${sueltos} saltos de línea dentro de un párrafo o de un ítem. En el PDF cortan ` +
          'la línea, y en el repo GitHub los junta: escribí cada párrafo en una sola línea.',
      );
    }
    for (const interno of new Set(internos)) {
      if (interno.length > 1 && !ids.has(decodificarUri(interno.slice(1)))) {
        avisar(`${doc}: el link ${interno} va a un título que no existe en el documento.`);
      }
    }
    if (cuerpo.includes('js-render-needs-enrichment') || cuerpo.includes('<math-renderer')) {
      avisar(`${doc}: tiene un bloque que GitHub dibuja en el navegador (un diagrama, un mapa o una fórmula); en el PDF queda como texto.`);
    }
    const h1 = /<h1\b[^>]*>([\s\S]*?)<\/h1>/.exec(cuerpo);
    const titulo = h1 ? textoPlano(h1[1]) : doc;
    const abierto = cuerpo.replace(/<details(?![^>]*\bopen\b)/g, '<details open');
    escribir(`${trabajo}/html/${sinExtension(doc)}.html`, pagina(doc, titulo, abierto, commit));
    if (anexo.length > 0) {
      process.stdout.write(`  ${doc}: suma al final ${anexo.length} imágenes enlazadas (${anexo.map((r) => path.posix.basename(r)).join(', ')})\n`);
    }
  }
  escribir(`${trabajo}/imagenes`, imagenes.join(''));
  if (avisos > 0) process.stderr.write(`${avisos} avisos: el PDF se arma igual, pero conviene corregir el documento.\n`);
}

if (!['markdown', 'html'].includes(modo) || !clon || !trabajo || documentos.length === 0) {
  salir('uso: node html-para-pdf.js markdown|html <clon> <trabajo> <documento.md>...');
}
if (modo === 'markdown') prepararMarkdown();
else armarPaginas();
