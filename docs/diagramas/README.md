# Diagramas

Cada diagrama tiene su fuente editable en Mermaid (`.mmd`) y su imagen exportada en SVG (para el repo) y en PNG (para el PDF de la entrega). Son angostos a propósito, para que se lean en una hoja A4 vertical: en el PDF van al ancho de la página, sin achicarlos más.

## Arquitectura en AWS

Un ambiente (Dev, Test o Prod) como lo crea [`infra/`](../../infra/README.md), en dos partes.

### Red, servicios y datos

![Red, servicios y datos de un ambiente en AWS](arquitectura-red.svg)

Fuente: [`arquitectura-red.mmd`](arquitectura-red.mmd).

- **VPC y subredes:** dos zonas. En las públicas van el ALB público y el NAT Gateway (solo en Prod). En las privadas, el ALB interno, RDS y Redis.
- **Entrada:** el ALB público atiende la tienda (ui, puerto 80) y admin (8081). Admin acepta solo los rangos de `admin_allowed_cidrs`, que hoy está vacío en los tres ambientes, así que no entra nadie hasta que se agregue uno.
- **Servicios:** los seis corren en ECS Fargate, con la imagen de GHCR que indica el SHA. Se llaman entre ellos por el ALB interno, con un listener por servicio (catalog, carts, orders y checkout), porque en el Learner Lab Cloud Map está denegado (ADR 0005). El ALB interno acepta solo a ui y checkout, los únicos que llaman a otros servicios: admin, catalog, carts y orders no llegan. En Dev y Test las tareas van en subredes públicas con IP pública; en Prod, en las privadas, y salen a internet por el NAT.
- **Datos:** RDS PostgreSQL (con `orders`, `catalogdb` y `cartdb`) y ElastiCache Redis, los dos con TLS. Las claves salen de Secrets Manager al arrancar cada tarea (ADR 0004).
- **Diferencias entre ambientes:** en Prod hay dos tareas por servicio (admin, una) y la base es Multi-AZ (README de `infra/`, "Diferencias entre ambientes").

### Observabilidad y avisos

![Observabilidad y avisos de un ambiente en AWS](arquitectura-observabilidad.svg)

Fuente: [`arquitectura-observabilidad.mmd`](arquitectura-observabilidad.mmd). El detalle está en el ADR 0006 y en el README de `infra/`, "Observabilidad".

- **Métricas y logs:** el ALB y ECS publican métricas en CloudWatch (`AWS/ApplicationELB` y `AWS/ECS`), y los servicios escriben logs JSON, un grupo por servicio. El dashboard muestra el ALB, los servicios, la base, Redis y la Lambda.
- **Alarmas de la aplicación:** 5xx del ALB y memoria por servicio. Publican en el tópico `alarmas`, y la Lambda de alertas arma el aviso con contexto (lee ECS y los logs) y lo publica en `avisos`.
- **Respaldo:** si la Lambda falla, `on_failure` manda el evento crudo a `avisos`. Además, dos alarmas publican directo en `avisos`, sin pasar por ella: `alertas-errores` (errores de la Lambda) y `alarmas-sin-entregar` (un cambio de estado que no le llegó).
- **Mails:** reciben los de la variable `alarm_emails` (`alarmas.auto.tfvars` desde una máquina, el secret `ALARM_EMAILS` en el CD), y solo si confirmaron la suscripción. En Test y Prod hay que confirmarla de nuevo cada vez que se recrean.

## Pipeline de CI/CD

### CI

![CI](ci.svg)

Fuente: [`ci.mmd`](ci.mmd). Las etapas de seguridad van en rojo, y SonarQube Cloud va en gris y punteado, porque está inactivo ([#20](https://github.com/ignaciocomp/tero-devops/issues/20)). Detalle en `.github/workflows/ci.yml` y el ADR 0003.

- Corre en cada PR y de nuevo en el push a `main`, al mergear.
- **Gitleaks, Semgrep y Trivy sobre las dependencias** frenan las imágenes: si alguno falla, no se construyen.
- Después: build de las seis imágenes, **Trivy sobre cada imagen**, y la prueba de humo y Newman con el stack de compose.
- **En `main`**, publica en GHCR exactamente lo que probó, con el SHA como tag.
- Terraform, las pruebas de la Lambda y SonarQube Cloud corren en paralelo y no frenan la publicación. Los dos primeros son checks obligatorios, y SonarQube Cloud lo va a ser cuando el dueño lo active (README, "Activar SonarQube Cloud").
- **Protección de `main`** (ADR 0002): ningún PR entra sin los checks obligatorios en verde y la aprobación de la otra persona.

### CD

![CD](cd.svg)

Fuente: [`cd.mmd`](cd.mmd). Detalle en `.github/workflows/cd.yml` y el ADR 0007.

- Se dispara a mano con un SHA de `main`. Primero verifica que ese SHA haya pasado el CI y que las seis imágenes estén en GHCR.
- Lo despliega en Dev, Test y Prod, con Newman como gate después de cada uno. Prod pide aprobación.
- Si el apply o Newman fallan y el ambiente ya tenía otro SHA, vuelve a ese SHA, lo prueba y no sigue. Si el ambiente se creó en esta corrida, el job falla, y el ambiente se destruye (Test y Prod, salvo con `mantener_test` o `mantener_prod`) o se pausa (Dev, salvo con `pausar_dev` desmarcado). En una corrida normal, solo Dev tiene un SHA anterior.
- Dev arranca la base si estaba parada, despliega y al terminar se pausa (salvo con `pausar_dev` desmarcado). Test y Prod se destruyen al final (salvo con `mantener_test` o `mantener_prod`).
- Lo que hace falta para correrlo está en el README, en "Entrega continua (CD)".

## Ramas

Los diagramas de [ramas.md](ramas.md), exportados para el PDF: [`ramas-historia.png`](ramas-historia.png) (los tres primeros PRs de `main`, como quedaron en la historia) y [`ramas-ciclo.png`](ramas-ciclo.png) (el ciclo de vida de una rama). Sus fuentes (`ramas-historia.mmd` y `ramas-ciclo.mmd`) son copias de los bloques de `ramas.md`: si cambia uno, cambia el otro.

## Cómo se regeneran las imágenes

Con [mermaid-cli](https://github.com/mermaid-js/mermaid-cli) en Docker, fijado por digest como el resto de las herramientas, desde esta carpeta, en Git Bash:

```bash
M=minlag/mermaid-cli:11.4.2@sha256:99c983b3ab4e14033f2880bc1b9de17e5090b4515dabd63fe9cf8c0ae6130956
for d in arquitectura-red arquitectura-observabilidad ci cd ramas-historia ramas-ciclo; do
  MSYS_NO_PATHCONV=1 docker run --rm -u "$(id -u):$(id -g)" -v "$(pwd -W):/data" "$M" \
    -i "/data/$d.mmd" -o "/data/$d.svg" -c /data/mermaid-config.json -b white
  MSYS_NO_PATHCONV=1 docker run --rm -u "$(id -u):$(id -g)" -v "$(pwd -W):/data" "$M" \
    -i "/data/$d.mmd" -o "/data/$d.png" -c /data/mermaid-config.json -b white -s 2
done
```

En Linux o macOS, sin `MSYS_NO_PATHCONV=1` y con `$(pwd)`. `useMaxWidth: false` en `mermaid-config.json` hace que el PNG salga en su tamaño real y no achicado. Antes de commitear, mirá el PNG al tamaño que va a tener en el PDF: si la letra no se lee, el diagrama está muy ancho y hay que partirlo o acortar etiquetas.

Si cambia la infraestructura o un workflow, se actualiza el `.mmd` y se regeneran las imágenes en el mismo PR.
