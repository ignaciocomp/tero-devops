# Runbook: volver a una versión anterior

## Cuándo se usa

Un despliegue nuevo rompió algo y la versión anterior andaba. Por ejemplo:

- La [alarma de 5xx](alarma-5xx.md) o una de [memoria](alarma-memoria.md) se disparó justo después de un despliegue.
- Newman falla contra el ambiente con el SHA nuevo.
- Un servicio no arranca con la imagen nueva y el circuit breaker de ECS lo dejó en la versión anterior, pero el estado de Terraform dice otra cosa.

Si el problema no empezó con un despliegue, este runbook no lo arregla: volvé al runbook de la alarma.

**Tiempo:** unos 5 minutos, más lo que tarda ECS en cambiar las tareas (uno o dos minutos por servicio).

## Qué es "una versión" acá

Cada imagen se publica con el SHA completo del commit de `main` (ADR 0003), y los seis servicios de un ambiente corren el mismo SHA: la variable `image_tag` de Terraform. Volver atrás es **aplicar con el SHA anterior**. No se reconstruye nada ni se toca el estado de Terraform.

## Primeros minutos: qué SHA está y cuál estaba

Desde `infra/`, con las credenciales del lab y el `init` del ambiente (README de `infra/`, "Elegir el ambiente y planificar"):

```bash
terraform output -raw image_tag        # el SHA desplegado ahora
```

El anterior sale de alguna de estas tres:

1. **El aviso de la alarma**, si viene de la Lambda de alertas: trae el SHA de cada servicio y desde cuándo corre.
2. **El resumen de la corrida del CD**: dice "SHA anterior" y "SHA nuevo" de cada ambiente.
3. **El historial de `main`:** `git log --first-parent --oneline origin/main`. El anterior es el merge de antes del que se desplegó, siempre que su CI haya pasado (pestaña Actions, workflow CI, push a `main`).

Antes de volver, confirmá que el anterior **está en GHCR** (el CI lo publicó) y que **andaba**: si el problema ya estaba antes, volver no lo arregla.

```bash
docker manifest inspect ghcr.io/ignaciocomp/tero-ui:<SHA anterior> > /dev/null && echo publicada
```

## Qué hacer

### Con el CD

Si el gate de Newman falló durante una corrida del CD, el CD ya volvió al SHA anterior solo: el resumen de la corrida lo dice ("Rollback a ... hecho, y Newman pasa"). No hay nada más que hacer, salvo buscar la causa.

Para volver a mano con el CD: Actions > CD > Run workflow, con el SHA anterior y `hasta = dev` (o el ambiente que corresponda). Pasa por la misma verificación y el mismo gate que un despliegue nuevo.

### A mano, con Terraform

Sirve en cualquier ambiente, también si el CD no está disponible:

```bash
cd infra
terraform plan -var-file=envs/<ambiente>.tfvars -var="image_tag=<SHA anterior>" -out=rollback.tfplan
```

**Leé el plan antes de aplicar** (ver [cómo interpretar un terraform plan](interpretar-terraform-plan.md)). Para un rollback tiene que decir:

- `tero-<ambiente>` en los recursos: si no, el `init` es de otro ambiente.
- Las seis task definitions **reemplazadas** (`-/+`): cada una pasa a una revisión nueva con la imagen del SHA anterior.
- Los seis servicios **actualizados en el lugar** (`~`), con la task definition nueva.
- **Nada más.** Si aparece la base, Redis, un secreto o el ALB, no es un rollback: frená y averiguá por qué.

```bash
terraform apply rollback.tfplan
```

El apply espera a que los seis servicios terminen de desplegar (`wait_for_steady_state`). Si las tareas del SHA anterior tampoco arrancan, ECS corta y el apply falla: el problema no es la imagen.

## Verificar

1. `terraform output -raw image_tag` dice el SHA anterior.
2. Los servicios tienen las tareas que pide el `.tfvars`, corriendo:

   ```bash
   aws ecs describe-services --cluster tero-<ambiente> \
     --services ui catalog carts checkout orders admin \
     --query 'services[].[serviceName, runningCount, desiredCount, deployments[0].rolloutState]' --output table
   ```

3. Newman pasa contra la tienda (README de `tests/newman`, "Contra un ambiente de AWS").
4. La alarma que sonó vuelve a OK en unos minutos.

## Qué no hacer

- **No restaurar una versión vieja del estado** de Terraform desde el versionado del bucket. El estado describiría recursos que ya no son así, y el próximo apply podría dejar recursos huérfanos o borrar los nuevos.
- **No usar `:main` ni `latest` como `image_tag`.** Terraform no los acepta, y no dicen qué código corre.
- **No usar `-target`** para cambiar un solo servicio: los seis tienen que correr el mismo SHA.
- **No cambiar la imagen a mano** en la consola de ECS: el próximo apply la pisa, y el estado deja de decir la verdad.

## Después

- Abrir un issue con el SHA que falló, el síntoma y los logs, para corregirlo con un PR. El próximo despliegue de `main` lleva la corrección.
- Si se desplegó a mano, avisar al equipo: el próximo CD va a mostrar el SHA anterior como "SHA anterior".

## Cómo probarlo

En Dev, con dos SHAs publicados:

- **Con el CD:** correrlo con el SHA nuevo y `probar_rollback`. El gate falla a propósito y el CD vuelve solo al anterior (ADR 0007).
- **A mano:** desplegar el SHA nuevo, después seguir "A mano, con Terraform" con el anterior, y verificar.
