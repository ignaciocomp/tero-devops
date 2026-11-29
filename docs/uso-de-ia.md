# Declaración de uso de inteligencia artificial

> **Borrador.** Cada integrante completa y revisa su parte antes de la entrega. Lo que está entre corchetes falta confirmar.

La letra pide declarar las herramientas de IA que usamos y en qué contexto. Las usamos como asistentes: cada cambio pasó por un PR revisado por la otra persona y, desde el #41, con el CI en verde. La responsabilidad sobre el código y la documentación es nuestra.

## Herramientas

| Herramienta | Quién la usó | Para qué |
|---|---|---|
| Claude (Anthropic), con Claude Code en la app de escritorio | Franco | Código, documentación, análisis, corrección de errores y estilo (detalle abajo) |
| [Herramienta] | Nacho | [Contexto] |

## Contexto de uso, por integrante

### Franco: Claude Code

**Generación de código:**

- El job de Terraform del CI (`fmt`, `validate` y `terraform test`), PR #55.
- El CD (`.github/workflows/cd.yml` y `scripts/cd/`): el despliegue por fases, Newman como gate y el rollback.
- Cambios en `infra/` durante la revisión del #44 y del #46: el `depends_on` del secreto de Redis, la estrategia de rotación `ROTATE` y la alarma de 5xx que ve la tienda caída.
- [Confirmar si se usó, y en qué: el #3, el #42, y el #44 y el #46 completos.]

**Documentación:**

- Borradores de los README, los ADRs 0007, 0008 y 0009, los runbooks de infraestructura, los diagramas en Mermaid y las lecciones aprendidas.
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

### Nacho

[Completar: herramientas, en qué partes (código, documentación, análisis, corrección de errores y estilo) y cómo revisó lo que propusieron.]

## Verificación

**Contra el código y las pruebas, siempre.** `terraform test`, pytest, Newman y la prueba de humo, y en varios casos rompiendo a propósito lo que el gate mira. **Contra AWS, lo que está desplegado (Dev).** Lo que falta probar en el lab (el CD, las alarmas, el dashboard, la Lambda y los runbooks nuevos) está marcado como pendiente en cada ADR.

Algunos casos en los que la verificación frenó algo:

- **Las claves desparejadas** (revisión del #44): leyendo el código, antes del primer apply, apareció que un apply que escribe solo la base o solo el secreto los deja con claves distintas. Se documentó cómo detectarlo y arreglarlo.
- **La alarma de 5xx ciega** (revisión del #46): dividía por `RequestCount`, que no cuenta los 503 sin target. Con ui en 0 tareas, la tienda entera caída no la disparaba.
- **El falso negativo del CD** (revisión del #57): `state list | grep -q` con `pipefail` a veces daba "no existe" con el ambiente prendido, y Test o Prod podían quedar sin destruir con el job en verde. Las pruebas con herramientas simuladas no lo veían; lo reprodujo la revisión, y se cambió a leer la lista entera antes de buscar.

## Uso responsable

- **Las decisiones de diseño las tomó el equipo.** La herramienta proponía alternativas, pero qué se hacía se decidía entre los dos, en los issues, los ADRs y las revisiones.
- **Qué vio la herramienta:** el código del repo, los issues y los PRs, todos públicos, y la salida de los comandos que corría. No vio el `.env` ni ningún valor secreto: el `.env` no se comparte, y Gitleaks corre en cada PR.
- **Las credenciales nunca pasaron por el chat.** Las de AWS las cargó siempre una persona, en su terminal o en los secrets de GitHub.
- **Los commits y los PRs no la mencionan.** Este documento es el único lugar donde se declara: así, la historia del repo refleja quién revisó y aprobó cada cambio.
