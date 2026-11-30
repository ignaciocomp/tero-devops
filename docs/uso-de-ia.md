# Declaración de uso de inteligencia artificial

La letra pide declarar las herramientas de IA que usamos y en qué contexto. La responsabilidad sobre el código y la documentación es nuestra.

## Herramienta

| Herramienta | Quién la usó |
|---|---|
| Claude (Anthropic), con Claude Code en la app de escritorio | Franco y Nacho |

## Contexto de uso

Los dos la usamos como asistente, para:

- **Analizar y decidir:** comparar alternativas antes de las decisiones de diseño. Las decisiones las tomamos nosotros y quedaron en los ADRs.
- **Código y configuración:** generar y revisar el código, los pipelines de CI y CD, el Terraform y las pruebas.
- **Documentación:** redactar y corregir la documentación, los ADRs, los runbooks y los textos de los PRs: las descripciones, los comentarios de revisión y las respuestas.
- **Revisión y corrección de errores:** revisar los PRs del otro integrante, y diagnosticar fallas del CI, de las pruebas y de la infraestructura.
- **Estilo:** la redacción y el formato de la documentación y de los mensajes de commit.
- **Operación:** correr en nuestro nombre comandos de git, de GitHub, de Terraform y de AWS, incluso para publicar revisiones, aprobar y mergear PRs y cambiar la infraestructura. Siempre con el permiso de quien la estaba usando, que lo daba para una tarea o para un día.

## Verificación

Lo que propuso pasó por estos controles antes de entrar:

- Cada cambio entró a `main` por un PR, aprobado por quien no lo había abierto y, una vez que hubo CI, con el CI en verde. Algunos arreglos de una revisión los hizo el revisor con la herramienta y los aprobó él mismo.
- Lo que afirmaba sobre AWS, Terraform o GitHub se comprobó en la documentación oficial o con una prueba antes de usarlo.
- Lo que todavía no se pudo probar en el lab quedó marcado como pendiente en los ADRs y en los runbooks.

## Uso responsable

- **Las decisiones fueron nuestras.** La herramienta proponía alternativas, y qué se hacía lo decidió el equipo.
- **Privacidad:** vio el código, los issues y los PRs, que son públicos, la letra y la salida de los comandos que corría, incluidos los de AWS. No vio el `.env`, las credenciales de AWS ni los secrets del repo, que nunca pasaron por el chat. Las claves que venían escritas en el repo original sí las vio, pero ya eran públicas y se cambiaron.
- **Alucinaciones, sesgos y contenido falso:** la herramienta puede inventar, darle la razón a quien la usa o exagerar lo que se probó. Por eso, lo que afirmaba se comprobaba antes de usarlo, y lo que no se probó quedó marcado como pendiente.
- **Propiedad intelectual:** la aplicación de base es la que dio la cátedra. Lo que generó la herramienta entró por PR y se declara acá.
- **Los commits y los PRs no la mencionan:** este documento es el único lugar donde se declara.
