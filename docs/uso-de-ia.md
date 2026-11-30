# Declaración de uso de inteligencia artificial

> **Borrador.** Cada integrante completa y revisa su parte antes de la entrega. Lo que está entre corchetes falta confirmar.

La letra pide declarar las herramientas de IA que usamos y en qué contexto. Las usamos como asistentes: cada cambio pasó por un PR revisado por la otra persona y, desde el #41, con el CI en verde. La responsabilidad sobre el código y la documentación es nuestra.

## Herramientas

| Herramienta | Quién la usó | Para qué |
|---|---|---|
| Claude (Anthropic), con Claude Code en la app de escritorio | Franco | Código, documentación, análisis, corrección de errores y estilo (detalle abajo) |
| Claude (Anthropic), con Claude Code en la app de escritorio | Nacho | Código, documentación, análisis, corrección de errores y estilo, y operación de git, GitHub y AWS con mi permiso (detalle abajo) |

## Contexto de uso, por integrante

### Franco: Claude Code

**Generación de código:**

- El job de Terraform del CI (`fmt`, `validate` y `terraform test`), PR #55.
- El CD (`.github/workflows/cd.yml` y `scripts/cd/`): el despliegue por fases, Newman como gate y el rollback.
- Cambios en `infra/` durante la revisión del #44 y del #46: el `depends_on` del secreto de Redis, la estrategia de rotación `ROTATE` y la alarma de 5xx que ve la tienda caída.
- [Confirmar si se usó, y en qué: el #3 (78ce8f4; los otros tres commits del #3 son de Nacho), el #42, y el #44 y el #46 completos.]

**Documentación:**

- Borradores de las secciones del README que entran con mis PRs (por ejemplo, la del CD), los ADRs 0007, 0008 y 0009, los runbooks de infraestructura, los diagramas de arquitectura y del pipeline, la exportación de los de ramas y las lecciones aprendidas.
- Las descripciones de los PRs y las respuestas en las revisiones.
- [Confirmar si se usó, y en qué: el ADR 0005, la actualización del 0004, el README de `infra/` y los runbooks de las alarmas.]

**Análisis:**

- Leer los PRs de Nacho y proponer comentarios. Por ejemplo, en el #56: la falsa alarma de `alarmas-sin-entregar` en el borde de un período.
- Contrastar la documentación con el código, por ejemplo los campos de los logs de un ADR contra el README.

**Corrección de errores:**

- Diagnosticar fallas del CI y del Terraform, y probar los cambios. Por ejemplo, probar los scripts del CD con Terraform, AWS y Newman simulados, o forzar el formato y una regla de Prod para ver que el job de Terraform frena.

**Estilo:**

- La redacción de la documentación, los mensajes de commit en Conventional Commits y el formato de los Markdown.

**Cómo la usé:**

- Le daba el contexto (los issues, los ADRs, el código) y revisaba lo que proponía antes de commitear.
- Corría las pruebas en mi máquina o en el CI.
- Los comentarios y las aprobaciones en GitHub se publicaron desde mi cuenta, después de leerlos.

**Qué no hizo:**

- No tuvo acceso a las credenciales de AWS del lab ni a los secrets del repo.
- No mergeó PRs.
- No aplicó nada contra AWS.

### Nacho: Claude Code

**Generación de código:**

- Sacar las credenciales del repo (#1) y las imágenes multi-stage sin root (#2).
- Los arreglos de la revisión del #3 (4315144, debe715 y 55875d4).
- El CI: los gates de seguridad y calidad, el escaneo de las imágenes y la publicación en GHCR (#41), y los checks obligatorios en la protección de `main` (#54).
- Las correcciones de los logs en JSON por la revisión del #42 (#43), y TLS hacia la base y Redis con contraseña (#45).
- Las pruebas de integración con Newman (#51), y la Lambda de alertas con sus pruebas en pytest (#56).
- Los arreglos de la segunda revisión de los PRs #57 a #60, el 29/11.

**Documentación:**

- Los ADRs 0001 a 0004 y 0006, la revisión del riesgo de `require` en el 0004 (29/11), y los informes de seguridad y de análisis estático.
- La estrategia de ramas con sus diagramas, `CONTRIBUTING.md` y la plantilla de PR (#4), y el tablero con sus reglas (#53).
- Los README de `tests/newman` y de `serverless/alertas`, y el runbook de la Lambda.
- Las descripciones de mis PRs y los comentarios de las revisiones.

**Análisis:**

- Las revisiones de los PRs de Franco: #3, #42, #44, #46, #55 y del #57 al #61. Desde el #42, con varios agentes en paralelo, cada uno desde un ángulo (operación, seguridad, coherencia entre documentos), y otros que después trataban de refutar cada hallazgo. Ningún hallazgo se publicó sin comprobarlo contra el código, una prueba o la documentación.
- Para la revisión del riesgo de `require`: la simulación de IAM y pruebas locales de los cuatro servicios contra un servidor de otra CA.

**Corrección de errores:**

- Diagnosticar fallas del CI, de las pruebas (prueba de humo, Newman y pytest) y de Terraform, y los problemas de Git Bash en Windows.
- Un error de la herramienta: el 28/11, al mergear el #44, borrar su rama, que era la base del #46, cerró el #46 en lugar de pasarlo a `main`. Se arregló restaurando la rama, reabriendo el #46 y cambiándole la base.

**Estilo:**

- La redacción de la documentación y de los mensajes de commit (Conventional Commits en español).

**Cómo la usé:**

- Le daba el contexto (la letra, los issues, los ADRs y el código) y leía lo que proponía antes de publicarlo o aplicarlo.
- Con reglas fijas: ningún commit, push ni PR sin mi permiso, que daba para una tarea o para un día; un OK aparte para todo lo que crea recursos en AWS; nunca leer el `.env`, y ninguna mención a la herramienta en los commits ni en los PRs.
- Además de proponer, operó con mi permiso:
  - **git y GitHub:** ramas, commits, push, PRs, revisiones, aprobaciones, merges e issues del tablero, y los checks obligatorios en la protección de `main`. Los merges, siempre con la aprobación que pide la protección. El 29/11 hizo los últimos arreglos de los PRs #57 a #61, que aprobé yo.
  - **AWS:** el simulador de IAM (27 y 28/11, solo lectura), el apply de Dev del 28/11 con un OK aparte, y la prueba de humo y Newman contra Dev. Con las credenciales de la sesión del lab que cargué yo en mi máquina: nunca pasaron por el chat y no las imprimió.

**Qué no hizo:**

- No mergeó nada sin la aprobación que pide la protección de `main`.
- No vio las credenciales del lab ni los secrets del repo, ni leyó el `.env`.
- No creó recursos en AWS sin un OK mío para ese paso.

## Verificación

**Contra el código y las pruebas, siempre.** `terraform test`, pytest, Newman y la prueba de humo, y en varios casos rompiendo a propósito lo que el gate mira. **Contra AWS, lo que está desplegado (Dev).** Lo que falta probar en el lab (el CD, las alarmas, el dashboard, la Lambda y los runbooks nuevos) está marcado como pendiente en los ADRs 0006, 0007 y 0009, y en el "Cómo probarlo" de cada runbook nuevo.

Algunos casos en los que la verificación frenó algo. El del #46 y el del #57 salieron de revisiones de Nacho hechas con la herramienta (ver su parte), y el error del CD estaba en scripts generados con ella:

- **Las claves desparejadas** (revisión del #44): leyendo el código, antes del primer apply, apareció que un apply que escribe solo la base o solo el secreto los deja con claves distintas. Se documentó cómo detectarlo y arreglarlo.
- **La alarma de 5xx ciega** (revisión del #46): dividía por `RequestCount`, que no cuenta los 503 sin target. Con ui en 0 tareas, la tienda entera caída no la disparaba.
- **El falso negativo del CD** (revisión del #57): `state list | grep -q` con `pipefail` a veces daba "no existe" con el ambiente prendido, y Test o Prod podían quedar sin destruir con el job en verde. Las pruebas con herramientas simuladas no lo veían; lo reprodujo la revisión, y se cambió a leer la lista entera antes de buscar.

## Uso responsable

- **Las decisiones de diseño las tomó el equipo.** La herramienta proponía alternativas, pero qué se hacía se decidía entre los dos, en los issues, los ADRs y las revisiones.
- **Qué vio la herramienta:** el código del repo, los issues y los PRs, que son públicos, la letra, y la salida de los comandos que corría, incluidos los de AWS en el caso de Nacho. No vio el `.env`, las credenciales de AWS ni los secrets del repo. Las claves que venían escritas en el repo original ya eran públicas, y se reemplazaron en el #1. Desde el #41, Gitleaks corre en cada PR.
- **Errores y contenido falso.** Lo que afirmaba sobre AWS, Terraform o GitHub se comprobó en la documentación oficial o con una prueba antes de usarlo. Por ejemplo, que `upload-artifact` deja afuera las carpetas ocultas, o que el waiter de RDS no corta con la base en `stopping` (revisión del #57).
- **Sesgos.** La herramienta tiende a dar por bueno lo que se le plantea y a exagerar lo que se probó. Por eso las revisiones trataban de refutar cada hallazgo antes de publicarlo, y "Verificación" separa lo probado en AWS de lo que no.
- **Propiedad intelectual.** La aplicación de base es la que dio la cátedra (el commit inicial). Lo que generó la herramienta entró por PR, revisado por la otra persona, y se declara acá.
- **Las credenciales nunca pasaron por el chat.** Las de AWS las cargó siempre una persona, en su terminal o en los secrets de GitHub.
- **Los commits y los PRs no la mencionan.** Este documento es el único lugar donde se declara: así, la historia del repo refleja quién revisó y aprobó cada cambio.
