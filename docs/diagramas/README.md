# Diagramas

Cada diagrama tiene su fuente editable en Mermaid (`.mmd`) y su imagen exportada en SVG (para el repo) y en PNG (para el PDF de la entrega). El de ramas está en [ramas.md](ramas.md).

## Arquitectura en AWS

![Arquitectura de un ambiente en AWS](arquitectura-aws.svg)

Fuente: [`arquitectura-aws.mmd`](arquitectura-aws.mmd). Es un ambiente (Dev, Test o Prod) como lo crea `infra/`:

- **Entrada:** el ALB público atiende la tienda (ui, puerto 80) y admin (8081, solo para `admin_allowed_cidrs`).
- **Servicios:** los seis corren en ECS Fargate, con la imagen de GHCR que indica el SHA. Se llaman entre ellos por el ALB interno, con un listener por servicio, porque en el Learner Lab Cloud Map está denegado (ADR 0005).
- **Datos:** RDS PostgreSQL (con `orders`, `catalogdb` y `cartdb`) y ElastiCache Redis, en subredes privadas, los dos con TLS. Las claves salen de Secrets Manager al arrancar cada tarea (ADR 0004).
- **Observabilidad:** los logs JSON van a CloudWatch Logs. Las alarmas publican en un tópico de SNS, la Lambda de alertas arma el aviso con contexto y lo publica en otro tópico, al que están suscriptos los mails del equipo (ADR 0006).
- **Diferencias entre ambientes:** en Dev y Test las tareas van en subredes públicas con IP pública. En Prod van en subredes privadas detrás de un NAT, con dos tareas por servicio y la base Multi-AZ (README de `infra/`, "Diferencias entre ambientes").

## Pipeline de CI/CD

![Pipeline de CI/CD](pipeline.svg)

Fuente: [`pipeline.mmd`](pipeline.mmd).

- **CI** (`.github/workflows/ci.yml`, ADR 0003): corre en cada PR y en cada push a `main`.
  - Los gates de seguridad y calidad: Gitleaks sobre todo el historial, Semgrep, Trivy sobre las dependencias, `terraform test` y las pruebas de la Lambda.
  - Si pasan los tres primeros, construye las seis imágenes, las escanea con Trivy y las prueba con la prueba de humo y Newman.
  - En `main`, publica en GHCR exactamente lo que probó, con el SHA como tag.
- **Protección de `main`** (ADR 0002): ningún PR entra sin los checks obligatorios en verde y la aprobación de la otra persona.
- **CD** (`.github/workflows/cd.yml`, ADR 0007): se dispara a mano con un SHA.
  - Verifica que ese SHA haya pasado el CI.
  - Lo despliega en Dev, Test y Prod, con Newman como gate después de cada uno y rollback al SHA anterior si falla.
  - Prod pide aprobación.

## Cómo se regeneran las imágenes

Con [mermaid-cli](https://github.com/mermaid-js/mermaid-cli) en Docker, desde esta carpeta, en Git Bash:

```bash
for d in arquitectura-aws pipeline; do
  MSYS_NO_PATHCONV=1 docker run --rm -u "$(id -u):$(id -g)" -v "$(pwd -W):/data" minlag/mermaid-cli:11.4.2 \
    -i "/data/$d.mmd" -o "/data/$d.svg" -c /data/mermaid-config.json -b white
  MSYS_NO_PATHCONV=1 docker run --rm -u "$(id -u):$(id -g)" -v "$(pwd -W):/data" minlag/mermaid-cli:11.4.2 \
    -i "/data/$d.mmd" -o "/data/$d.png" -c /data/mermaid-config.json -b white -s 2
done
```

En Linux o macOS, sin `MSYS_NO_PATHCONV=1` y con `$(pwd)`. Si cambia la infraestructura o un workflow, se actualiza el `.mmd` y se regeneran las dos imágenes en el mismo PR.
