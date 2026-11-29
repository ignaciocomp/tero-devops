# Declaración de uso de inteligencia artificial

> **Borrador.** Cada integrante completa y revisa su parte antes de la entrega. Lo que está entre corchetes falta confirmar.

La letra pide declarar las herramientas de IA que usamos y en qué contexto. Las usamos como asistentes: cada cambio pasó por un PR revisado por la otra persona, con el CI en verde, y la responsabilidad sobre el código y la documentación es nuestra.

## Herramientas

| Herramienta | Quién la usó | Para qué |
|---|---|---|
| Claude (Anthropic), con Claude Code en la app de escritorio | Franco | Código, documentación, revisión de PRs y corrección de errores (detalle abajo) |
| [Herramienta] | Nacho | [Contexto] |

## Franco: Claude Code

**Código:**

- El job de Terraform del CI (`fmt`, `validate` y `terraform test`), PR #55.
- El CD (`.github/workflows/cd.yml` y `scripts/cd/`): el despliegue por fases, Newman como gate y el rollback.
- Cambios en `infra/` durante la revisión del #44 y del #46: el `depends_on` del secreto de Redis, la estrategia de rotación `ROTATE` y la alarma de 5xx que ve la tienda caída.

**Documentación:**

- Borradores de los README, los ADRs 0007, 0008 y 0009, los runbooks de infraestructura, los diagramas en Mermaid y las lecciones aprendidas.
- Las descripciones de los PRs y las respuestas en las revisiones.

**Revisión:**

- Leer los PRs de Nacho y proponer comentarios. Por ejemplo, en el #56: la falsa alarma de `alarmas-sin-entregar` en el borde de un período.

**Corrección de errores:**

- Diagnosticar fallas del CI y del Terraform, y probar los cambios. Por ejemplo, probar los scripts del CD con Terraform, AWS y Newman simulados, o forzar el formato y una regla de Prod para ver que el job de Terraform frena.

**Cómo lo usamos:**

- Le dábamos el contexto (los issues, los ADRs, el código) y revisábamos lo que proponía antes de commitear.
- Corríamos las pruebas en nuestra máquina o en el CI.
- Los comentarios y aprobaciones en GitHub se publicaron desde nuestra cuenta, después de leerlos.

**Qué no hizo:**

- No tuvo acceso a las credenciales de AWS del lab ni a los secrets del repo.
- No mergeó PRs.
- No aplicó nada contra AWS.

## Nacho

[Completar: herramientas, en qué partes y cómo se revisó lo que propusieron.]

## Qué verificamos siempre

- **Que el código hiciera lo que decía**, con pruebas: `terraform test`, pytest, Newman y la prueba de humo, y en varios casos rompiendo a propósito lo que el gate mira.
- **Que no hubiera secretos** en lo que la herramienta veía o escribía: el `.env` no se comparte, y Gitleaks corre en cada PR.
- **Que los documentos coincidieran con lo desplegado**, contra el código y contra AWS.
