"""Entorno de las pruebas del handler, sin AWS: botocore Stubber contesta cada llamada a logs, ecs
y sns, y valida los parámetros y las respuestas contra el modelo de cada API."""

import json
import os
import pathlib
from types import SimpleNamespace

import pytest

# Antes de importar alertas, que crea los clientes al cargarse: región y credenciales falsas. Si
# faltara un stub, botocore no llega a ninguna cuenta real.
os.environ["AWS_DEFAULT_REGION"] = "us-east-1"
os.environ["AWS_ACCESS_KEY_ID"] = "testing"
os.environ["AWS_SECRET_ACCESS_KEY"] = "testing"
for variable in ("AWS_SESSION_TOKEN", "AWS_PROFILE"):
    os.environ.pop(variable, None)

from botocore.stub import Stubber  # noqa: E402

import alertas  # noqa: E402

EVENTOS = pathlib.Path(__file__).parent / "eventos"
CUENTA = "123456789012"
ALARMAS = f"arn:aws:sns:us-east-1:{CUENTA}:tero-dev-alarmas"
AVISOS = f"arn:aws:sns:us-east-1:{CUENTA}:tero-dev-avisos"
SERVICIOS = ["admin", "carts", "catalog", "checkout", "orders", "ui"]
GRUPOS = {s: f"/tero/dev/{s}" for s in SERVICIOS}
# Lo mismo que le pasa Terraform a la función (infra/alertas.tf), más lo que pone Lambda.
ENTORNO = {
    "ENVIRONMENT": "dev",
    "ALERTS_TOPIC_ARN": AVISOS,
    "CLUSTER_NAME": "tero-dev",
    "SERVICES": json.dumps(GRUPOS),
    "DASHBOARD_URL": "https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#dashboards/dashboard/tero-dev",
    "RUNBOOKS_URL": "https://github.com/ignaciocomp/tero-devops/blob/main/docs/runbooks",
    "AWS_REGION": "us-east-1",
    "AWS_LAMBDA_FUNCTION_NAME": "tero-dev-alertas",
}


@pytest.fixture(autouse=True)
def entorno(monkeypatch):
    for clave, valor in ENTORNO.items():
        monkeypatch.setenv(clave, valor)


def alarma(nombre, **cambios):
    """El mensaje de CloudWatch de tests/eventos/<nombre>.json, con los cambios que se pidan."""
    datos = json.loads((EVENTOS / f"{nombre}.json").read_text(encoding="utf-8"))
    datos.update(cambios)
    return datos


def registro_sns(mensaje, topico=ALARMAS):
    texto = mensaje if isinstance(mensaje, str) else json.dumps(mensaje)
    return {
        "EventSource": "aws:sns",
        "EventVersion": "1.0",
        "EventSubscriptionArn": f"{topico}:1f0c3d2e-0000-4000-8000-000000000001",
        "Sns": {
            "Type": "Notification",
            "MessageId": "95df01b4-ee98-5cb9-9903-4c221d41eb5e",
            "TopicArn": topico,
            "Subject": 'ALARM: "tero-dev-catalog-memoria" in US East (N. Virginia)',
            "Message": texto,
            "Timestamp": "2026-11-28T21:43:12.401Z",
            "SignatureVersion": "1",
            "MessageAttributes": {},
        },
    }


def evento_sns(*mensajes, topico=ALARMAS):
    """El evento con el que SNS invoca a la función: un registro por mensaje."""
    return {"Records": [registro_sns(m, topico) for m in mensajes]}


class Contexto:
    """El context de Lambda, con el tiempo restante que pida cada prueba."""

    aws_request_id = "6f1e2a7c-0000-4000-8000-000000000001"

    def __init__(self, restante=25000):
        self.restante = restante

    def get_remaining_time_in_millis(self):
        return self.restante


@pytest.fixture
def stubs():
    """Cada llamada tiene que tener su respuesta encolada, y al final no puede sobrar ninguna."""
    with Stubber(alertas.logs) as logs, Stubber(alertas.ecs) as ecs, Stubber(alertas.sns) as sns:
        yield SimpleNamespace(logs=logs, ecs=ecs, sns=sns)
        logs.assert_no_pending_responses()
        ecs.assert_no_pending_responses()
        sns.assert_no_pending_responses()


@pytest.fixture
def publicados():
    """Lo que el handler le pasa a sns.publish, para mirar el asunto y el cuerpo."""
    capturados = []

    def capturar(params, **_):
        capturados.append(dict(params))

    alertas.sns.meta.events.register("provide-client-params.sns.Publish", capturar)
    yield capturados
    alertas.sns.meta.events.unregister("provide-client-params.sns.Publish", capturar)
