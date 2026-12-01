"""Pruebas del handler de la Lambda de alertas. Cada llamada a AWS tiene su respuesta encolada en
Stubber, en el orden en que la hace el handler: si el handler llama a algo que la prueba no
espera, o con otros parámetros, la prueba falla."""

import json
import logging
from datetime import datetime, timedelta, timezone
from urllib.parse import unquote

import pytest
from botocore.exceptions import ClientError, ParamValidationError
from botocore.stub import ANY

import alertas
from conftest import AVISOS, CUENTA, ENTORNO, GRUPOS, SERVICIOS, Contexto, alarma, evento_sns, registro_sns

CAMBIO = datetime(2026, 11, 28, 21, 43, 12, 345000, tzinfo=timezone.utc)
DESDE = alertas._epoch_ms(CAMBIO - timedelta(minutes=15))
HASTA = alertas._epoch_ms(CAMBIO + timedelta(minutes=1))
SHA = "1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b"
OTRO_SHA = "9f8e7d6c5b4a39281706f5e4d3c2b1a098765432"
DESPLIEGUE = datetime(2026, 11, 28, 21, 5, tzinfo=timezone.utc)


def ms(hh, mm, ss):
    return alertas._epoch_ms(datetime(2026, 11, 28, hh, mm, ss, tzinfo=timezone.utc))


def linea(servicio, cuando, **campos):
    """Un evento de FilterLogEvents con una línea de log JSON, como las escriben los servicios."""
    mensaje = {"time": "x", "level": "error", "service": servicio, "msg": "request", **campos}
    return {"timestamp": cuando, "message": json.dumps(mensaje), "logStreamName": "s", "eventId": str(cuando)}


def definicion(servicio, revision=7):
    return f"arn:aws:ecs:us-east-1:{CUENTA}:task-definition/tero-dev-{servicio}:{revision}"


def esperar_servicios(stubs, servicios, corriendo=None, revisiones=None):
    corriendo = corriendo or {}
    revisiones = revisiones or {}
    stubs.ecs.add_response(
        "describe_services",
        {
            "services": [
                {
                    "serviceName": s,
                    "runningCount": corriendo.get(s, 1),
                    "desiredCount": 1,
                    "pendingCount": 0,
                    "deployments": [
                        {
                            "status": "PRIMARY",
                            "taskDefinition": definicion(s, revisiones.get(s, 7)),
                            "rolloutState": "COMPLETED",
                            "createdAt": DESPLIEGUE,
                        }
                    ],
                    "events": [
                        {
                            "id": "e1",
                            "createdAt": CAMBIO,
                            "message": f"(service {s}) has started 1 tasks: (task 0123456789abcdef).",
                        }
                    ],
                }
                for s in servicios
            ]
        },
        {"cluster": "tero-dev", "services": servicios},
    )


def esperar_imagenes(stubs, servicios, shas=None, revisiones=None):
    """Una DescribeTaskDefinition por servicio, en orden alfabético, como las hace el handler."""
    shas = shas or {}
    revisiones = revisiones or {}
    for s in sorted(servicios):
        revision = revisiones.get(s, 7)
        stubs.ecs.add_response(
            "describe_task_definition",
            {
                "taskDefinition": {
                    "family": f"tero-dev-{s}",
                    "revision": revision,
                    "containerDefinitions": [{"name": s, "image": f"ghcr.io/ignaciocomp/tero-{s}:{shas.get(s, SHA)}"}],
                }
            },
            {"taskDefinition": definicion(s, revision)},
        )


def esperar_detenidas(stubs, servicio, tareas, siguiente=None):
    arns = [t["taskArn"] for t in tareas]
    respuesta = {"taskArns": arns}
    if siguiente:
        respuesta["nextToken"] = siguiente
    stubs.ecs.add_response(
        "list_tasks",
        respuesta,
        {"cluster": "tero-dev", "serviceName": servicio, "desiredStatus": "STOPPED"},
    )
    if arns:
        stubs.ecs.add_response("describe_tasks", {"tasks": tareas}, {"cluster": "tero-dev", "tasks": arns})


def tarea_detenida(id_, cuando, motivo, salida, stop_code="EssentialContainerExited"):
    contenedor = {"name": "catalog", "exitCode": salida}
    if motivo:
        contenedor["reason"] = motivo
    return {
        "taskArn": f"arn:aws:ecs:us-east-1:{CUENTA}:task/tero-dev/{id_}",
        "stoppedAt": cuando,
        "stopCode": stop_code,
        "stoppedReason": "Essential container in task exited",
        "containers": [contenedor],
    }


def esperar_logs(stubs, grupo, eventos, token=None, siguiente=None):
    pedido = {
        "logGroupName": grupo,
        "startTime": DESDE,
        "endTime": HASTA,
        "filterPattern": '{ $.level = "error" }',
        "startFromHead": False,
        "limit": 5,
    }
    if token:
        pedido["nextToken"] = token
    respuesta = {"events": eventos}
    if siguiente:
        respuesta["nextToken"] = siguiente
    stubs.logs.add_response("filter_log_events", respuesta, pedido)


def esperar_publicacion(stubs, asunto=ANY):
    stubs.sns.add_response(
        "publish",
        {"MessageId": "5c0e9d2a-1111-4222-8333-444455556666"},
        {"TopicArn": AVISOS, "Subject": asunto, "Message": ANY},
    )


def esperar_memoria_completa(stubs, eventos_de_log=()):
    """Todo lo que lee el handler en una alarma de memoria de catalog: ECS, tareas y logs."""
    esperar_servicios(stubs, ["catalog"])
    esperar_imagenes(stubs, ["catalog"])
    esperar_detenidas(stubs, "catalog", [])
    esperar_logs(stubs, "/tero/dev/catalog", list(eventos_de_log))


def cfg():
    return {
        "environment": "dev",
        "topic": AVISOS,
        "cluster": "tero-dev",
        "services": GRUPOS,
        "dashboard_url": ENTORNO["DASHBOARD_URL"],
        "runbooks_url": ENTORNO["RUNBOOKS_URL"],
        "region": "us-east-1",
        "function": "tero-dev-alertas",
    }


def sin_tiempo():
    return 0


def jsurl(texto):
    """Lee jsurl como la consola: ~(clave~valor~...) es un objeto, ~(~valor~...) una lista y ~'
    abre un texto, que sigue hasta un ~ o un ), con *xx y **xxxx para los caracteres y ! para el $.
    Un carácter de la sintaxis que quedó sin codificar en un texto rompe la lectura."""
    i = 0

    def comer(caracter):
        nonlocal i
        assert texto[i] == caracter, f"se esperaba {caracter!r} en {texto[i:i + 20]!r}"
        i += 1

    def leer_texto():
        nonlocal i
        unidades = []
        while i < len(texto) and texto[i] not in "~)":
            if texto[i] == "*":
                ancho = 4 if texto[i + 1] == "*" else 2
                inicio = i + (2 if ancho == 4 else 1)
                unidades.append(int(texto[inicio : inicio + ancho], 16))
                i = inicio + ancho
            elif texto[i] == "!":
                unidades.append(ord("$"))
                i += 1
            else:
                unidades.append(ord(texto[i]))
                i += 1
        return b"".join(u.to_bytes(2, "big") for u in unidades).decode("utf-16-be", "surrogatepass")

    def leer_valor():
        nonlocal i
        comer("~")
        if texto[i] == "'":
            i += 1
            return leer_texto()
        comer("(")
        if texto[i] == "~":
            lista = []
            while texto[i] == "~":
                lista.append(leer_valor())
            comer(")")
            return lista
        objeto = {}
        while texto[i] != ")":
            clave = leer_texto()
            objeto[clave] = leer_valor()
            if texto[i] == "~":
                i += 1
        comer(")")
        return objeto

    valor = leer_valor()
    assert i == len(texto), f"sobra {texto[i:]!r}"
    return valor


def leer_insights(url):
    """El queryDetail de un link de Logs Insights: $ en lugar de %, encodeURIComponent, escape()
    y jsurl, deshechos en ese orden."""
    fragmento = url.split("#logsV2:logs-insights", 1)[1]
    detalle = unquote(fragmento.replace("$", "%"))
    assert detalle.startswith("?queryDetail=")
    return jsurl(unquote(detalle[len("?queryDetail=") :]))


# ── Las alarmas de Tero ──


def test_alarma_de_memoria_trae_valor_ecs_y_errores_del_servicio(stubs, publicados):
    esperar_memoria_completa(
        stubs,
        [
            linea("catalog", ms(21, 41, 7), method="GET", path="/catalog/products", status=500, error="pq: sorry, too many clients already"),
            linea("catalog", ms(21, 39, 55), method="GET", path="/catalog/size", status=500),
        ],
    )
    esperar_publicacion(stubs, "[ALARM] tero-dev catalog: memoria al 91,3 % (umbral 85 %)")

    alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "La alarma tero-dev-catalog-memoria pasó de OK a ALARM el 28/11 a las 21:43 UTC (18:43 en Uruguay)." in cuerpo
    assert "Servicio: catalog" in cuerpo
    assert "Métrica:  AWS/ECS MemoryUtilization (máximo, cada 60 s)" in cuerpo
    assert "Valor:    91,3 %, con umbral de 85 %" in cuerpo
    assert "- SHA desplegado: 1a2b3c4 (tero-dev-catalog:7)" in cuerpo
    assert "- catalog: 1 de 1 tareas corriendo. Último despliegue: 28/11 21:05 UTC (hace 38 min)" in cuerpo
    assert "- Ninguna tarea detenida entre las 21:28 y las 21:44 UTC." in cuerpo
    assert "Últimos errores en los logs (de 21:28 a 21:44 UTC)" in cuerpo
    assert "- 21:41:07 catalog GET /catalog/products -> 500: pq: sorry, too many clients already" in cuerpo
    assert cuerpo.index("21:41:07") < cuerpo.index("21:39:55")
    assert "Runbook:       https://github.com/ignaciocomp/tero-devops/blob/main/docs/runbooks/alarma-memoria.md" in cuerpo
    assert "#alarmsV2:alarm/tero-dev-catalog-memoria" in cuerpo
    assert cuerpo.endswith("Aviso armado por la Lambda tero-dev-alertas. Sus logs: /aws/lambda/tero-dev-alertas")
    assert "Faltó contexto" not in cuerpo


def test_alarma_de_5xx_mira_los_seis_servicios_y_se_queda_con_los_errores_mas_nuevos(stubs, publicados):
    esperar_servicios(stubs, SERVICIOS, corriendo={"orders": 0})
    esperar_imagenes(stubs, SERVICIOS)
    for i, s in enumerate(SERVICIOS):
        eventos = [linea(s, ms(21, 30 + i, 0), path=f"/{s}", status=503)] if s in ("ui", "orders", "admin") else []
        esperar_logs(stubs, GRUPOS[s], eventos)
    esperar_publicacion(stubs, "[ALARM] tero-dev tienda: 100 % de requests con 5xx (umbral 5 %)")

    alertas.handler(evento_sns(alarma("alarma-5xx-alarm")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "Servicio: todos (ALB público: la tienda y admin)" in cuerpo
    assert "Métrica:  Requests con 5xx (%)" in cuerpo
    assert "- SHA desplegado: 1a2b3c4, el mismo en los 6 servicios" in cuerpo
    assert "- orders: 0 de 1 tareas corriendo. Último despliegue: 28/11 21:05 UTC (hace 38 min). Último evento: (service orders)" in cuerpo
    assert "tarea detenida" not in cuerpo.lower()
    errores = [l for l in cuerpo.splitlines() if l.startswith("- 21:3")]
    assert errores == ["- 21:35:00 ui /ui -> 503", "- 21:34:00 orders /orders -> 503", "- 21:30:00 admin /admin -> 503"]
    insights = next(l for l in cuerpo.splitlines() if l.startswith("Logs Insights:")).split(":", 1)[1].strip()
    assert leer_insights(insights)["source"] == [GRUPOS[s] for s in SERVICIOS]


def test_si_un_servicio_corre_otro_sha_lo_muestra_en_su_linea(stubs, publicados):
    # Por ejemplo, el circuit breaker volvió atrás el despliegue de orders, y orders quedó con la
    # imagen anterior.
    esperar_servicios(stubs, SERVICIOS, revisiones={"orders": 6})
    esperar_imagenes(stubs, SERVICIOS, shas={"orders": OTRO_SHA}, revisiones={"orders": 6})
    for s in SERVICIOS:
        esperar_logs(stubs, GRUPOS[s], [])
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(alarma("alarma-5xx-alarm")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "- SHA desplegado: no es el mismo en todos los servicios (va en cada línea)" in cuerpo
    assert "- orders: 1 de 1 tareas corriendo, SHA 9f8e7d6 (tero-dev-orders:6)." in cuerpo
    assert "- ui: 1 de 1 tareas corriendo, SHA 1a2b3c4 (tero-dev-ui:7)." in cuerpo


def test_el_ok_de_memoria_muestra_la_tarea_que_ecs_mato_por_memoria(stubs, publicados):
    # Sin tarea no hay dato de memoria, y sin dato la alarma vuelve a OK: el OK llega justo cuando
    # ECS mató la tarea.
    esperar_servicios(stubs, ["catalog"], corriendo={"catalog": 0})
    esperar_imagenes(stubs, ["catalog"])
    esperar_detenidas(
        stubs,
        "catalog",
        [
            tarea_detenida("t-oom", datetime(2026, 11, 28, 21, 42, 5, tzinfo=timezone.utc), "OutOfMemoryError: Container killed due to memory usage", 137),
            tarea_detenida("t-vieja", datetime(2026, 11, 28, 20, 50, tzinfo=timezone.utc), None, 0, "ServiceSchedulerInitiated"),
        ],
    )
    esperar_publicacion(stubs, "[OK] tero-dev catalog: memoria (sin valor, ver el motivo)")

    alertas.handler(evento_sns(alarma("alarma-memoria-ok-sin-datos")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "- Tarea detenida a las 21:42:05: OutOfMemoryError: Container killed due to memory usage (exit 137)" in cuerpo
    assert "20:50" not in cuerpo  # fuera de la ventana
    assert "Últimos errores" not in cuerpo


def test_el_ok_de_memoria_con_valor_no_lee_los_logs(stubs, publicados):
    esperar_servicios(stubs, ["catalog"])
    esperar_imagenes(stubs, ["catalog"])
    esperar_detenidas(stubs, "catalog", [])  # en la ventana del OK: de 21:32 a 21:48
    esperar_publicacion(stubs, "[OK] tero-dev catalog: memoria al 42 % (umbral 85 %)")

    alertas.handler(evento_sns(alarma("alarma-memoria-ok")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "pasó de ALARM a OK el 28/11 a las 21:47 UTC" in cuerpo
    assert "- Ninguna tarea detenida entre las 21:32 y las 21:48 UTC." in cuerpo
    assert "Últimos errores" not in cuerpo


def test_el_ok_de_5xx_no_busca_contexto(stubs, publicados):
    esperar_publicacion(stubs, "[OK] tero-dev tienda: 0 % de requests con 5xx (umbral 5 %)")
    ok = alarma(
        "alarma-5xx-alarm",
        NewStateValue="OK",
        OldStateValue="ALARM",
        NewStateReason="Threshold Crossed: 3 out of the last 5 datapoints [0.0 (28/11/26 21:47:00), 0.0 (28/11/26 21:46:00), 0.0 (28/11/26 21:45:00)] were not greater than the threshold (5.0) (minimum 3 datapoints for ALARM -> OK transition).",
    )

    alertas.handler(evento_sns(ok), Contexto())  # sin respuestas de ECS ni de logs encoladas

    assert "\nECS\n" not in publicados[0]["Message"]


def test_el_ok_al_crear_la_alarma_trae_ecs_y_las_tareas_detenidas(stubs, publicados):
    # Cada alarma nueva pasa de INSUFFICIENT_DATA a OK en su primera evaluación: es lo primero que
    # recibe la Lambda después de un apply que crea alarmas.
    esperar_servicios(stubs, ["catalog"])
    esperar_imagenes(stubs, ["catalog"])
    esperar_detenidas(stubs, "catalog", [])
    esperar_publicacion(stubs, "[OK] tero-dev catalog: memoria al 12,5 % (umbral 85 %)")

    alertas.handler(evento_sns(alarma("alarma-memoria-ok-al-crear")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "La alarma tero-dev-catalog-memoria pasó de INSUFFICIENT_DATA a OK el 28/11 a las 21:47 UTC" in cuerpo
    assert "- Ninguna tarea detenida entre las 21:32 y las 21:48 UTC." in cuerpo
    assert "Últimos errores" not in cuerpo


def test_un_aviso_de_insufficient_data_no_busca_contexto(stubs, publicados):
    # Hoy ninguna alarma avisa en INSUFFICIENT_DATA (no tienen insufficient_data_actions). Si alguna
    # vez avisa, el aviso sale sin leer ECS ni los logs.
    esperar_publicacion(stubs, "[INSUFFICIENT_DATA] tero-dev catalog: memoria (sin valor, ver el motivo)")
    sin_datos = alarma(
        "alarma-memoria-ok",
        NewStateValue="INSUFFICIENT_DATA",
        OldStateValue="OK",
        NewStateReason="Insufficient Data: 3 datapoints were unknown.",
    )

    alertas.handler(evento_sns(sin_datos), Contexto())  # sin respuestas de ECS ni de logs encoladas

    assert "\nECS\n" not in publicados[0]["Message"]


def test_alarma_forzada_con_set_alarm_state_sale_sin_valor(stubs, publicados):
    esperar_memoria_completa(stubs)
    esperar_publicacion(stubs, "[ALARM] tero-dev catalog: memoria (sin valor, ver el motivo)")

    alertas.handler(evento_sns(alarma("alarma-memoria-forzada")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "Valor:    sin dato" in cuerpo
    assert "Motivo:   Prueba de la Lambda de alertas (#29)" in cuerpo
    assert "- Ninguna línea con level error en esa ventana." in cuerpo


# ── Si falta el contexto, el aviso sale igual ──


def test_sin_permisos_para_leer_ecs_ni_logs_el_aviso_sale_igual(stubs, publicados):
    stubs.ecs.add_client_error("describe_services", service_error_code="AccessDeniedException", http_status_code=400)
    stubs.ecs.add_client_error("list_tasks", service_error_code="AccessDeniedException", http_status_code=400)
    stubs.logs.add_client_error("filter_log_events", service_error_code="AccessDeniedException", http_status_code=400)
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "Faltó contexto:\n- no pude leer el estado de ECS: AccessDeniedException\n- no pude leer las tareas detenidas: AccessDeniedException\n- no pude leer /tero/dev/catalog: AccessDeniedException" in cuerpo
    # "en esa ventana" sería falso: no se pudo mirar.
    assert "- Ninguna línea con level error en lo que se pudo leer." in cuerpo


def test_si_no_puede_publicar_termina_con_error(stubs):
    esperar_memoria_completa(stubs)
    stubs.sns.add_client_error("publish", service_error_code="AuthorizationError", http_status_code=403)

    # Lambda reintenta y, si vuelve a fallar, manda el evento a on_failure.
    with pytest.raises(ClientError):
        alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto())


def test_sin_tiempo_saltea_el_contexto_y_publica(stubs, publicados):
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto(restante=5000))

    cuerpo = publicados[0]["Message"]
    assert "- no quedó tiempo para leer el estado de ECS" in cuerpo
    assert "- no quedó tiempo para leer las tareas detenidas" in cuerpo
    assert "- no quedó tiempo para leer /tero/dev/catalog" in cuerpo


class AwsLento:
    """logs y ecs falsos, en los que cada llamada le descuenta al tiempo restante lo que tarda, y un
    sns falso que anota cuánto quedaba al publicar."""

    def __init__(self, monkeypatch):
        servicio = {
            "serviceName": "catalog",
            "runningCount": 1,
            "desiredCount": 1,
            "deployments": [{"status": "PRIMARY", "taskDefinition": definicion("catalog"), "createdAt": DESPLIEGUE}],
        }
        imagen = {"family": "tero-dev-catalog", "revision": 7, "containerDefinitions": [{"image": f"ghcr.io/ignaciocomp/tero-catalog:{SHA}"}]}
        respuestas = {
            (alertas.ecs, "describe_services"): {"services": [servicio], "failures": []},
            (alertas.ecs, "describe_task_definition"): {"taskDefinition": imagen},
            (alertas.ecs, "list_tasks"): {"taskArns": [f"arn:aws:ecs:us-east-1:{CUENTA}:task/tero-dev/t1"]},
            (alertas.ecs, "describe_tasks"): {"tasks": []},
            # Siempre hay otra página, así la búsqueda usa las tres de cada grupo.
            (alertas.logs, "filter_log_events"): {"events": [], "nextToken": "otra"},
        }
        for (cliente, operacion), respuesta in respuestas.items():
            monkeypatch.setattr(cliente, operacion, self._lenta(respuesta))
        monkeypatch.setattr(alertas.sns, "publish", self._publicar)

    def empezar(self, restante, demora):
        self.contexto, self.demora, self.publicados = Contexto(restante), demora, []

    def _lenta(self, respuesta):
        def llamada(**_):
            self.contexto.restante -= self.demora
            return respuesta

        return llamada

    def _publicar(self, **parametros):
        self.publicados.append((self.contexto.restante, parametros["Message"]))
        return {"MessageId": "5c0e9d2a-1111-4222-8333-444455556666"}


def test_publicar_siempre_tiene_su_tiempo_aunque_aws_responda_lento(stubs, monkeypatch):
    # Cada llamada de contexto tarda lo máximo que permiten los timeouts y el reintento, o menos.
    # Arranque con el tiempo que arranque, si la función leyó contexto, al publicar le queda al menos
    # el peor caso de publicar, con su margen.
    aws = AwsLento(monkeypatch)
    eventos = [evento_sns(alarma(n)) for n in ("alarma-memoria-alarm", "alarma-5xx-alarm")]
    for demora in (alertas.CALL_MAX_MS, 5_500, 4_000, 300):
        for restante in range(30_000, 0, -250):
            for evento in eventos:
                aws.empezar(restante, demora)
                alertas.handler(evento, aws.contexto)
                assert len(aws.publicados) == 1
                al_publicar, _ = aws.publicados[0]
                assert al_publicar >= min(restante, alertas.CALL_MAX_MS + 1_000), (demora, restante)

    # Con AWS normal, los 30 s alcanzan para todo el contexto, también en la de 5xx: 20 llamadas.
    aws.empezar(30_000, 300)
    alertas.handler(eventos[1], aws.contexto)
    assert "no quedó tiempo" not in aws.publicados[0][1]


def test_la_busqueda_de_logs_sigue_las_paginas_y_avisa_si_se_corta(stubs, publicados):
    esperar_servicios(stubs, ["catalog"])
    esperar_imagenes(stubs, ["catalog"])
    esperar_detenidas(stubs, "catalog", [])
    esperar_logs(stubs, "/tero/dev/catalog", [], siguiente="t1")
    esperar_logs(stubs, "/tero/dev/catalog", [linea("catalog", ms(21, 40, 0), path="/catalog/tags", status=500)], token="t1", siguiente="t2")
    esperar_logs(stubs, "/tero/dev/catalog", [], token="t2", siguiente="t3")
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "- 21:40:00 catalog /catalog/tags -> 500" in cuerpo
    assert "- la búsqueda en /tero/dev/catalog se cortó a las 3 páginas" in cuerpo
    # Con startFromHead, lo que se leyó son los más nuevos: el corte no los pone en duda.
    assert "pueden no ser los últimos" not in cuerpo


def _paginas_sin_startfromhead(pedidos, eventos_por_pagina):
    """Un FilterLogEvents que rechaza startFromHead, como el botocore del runtime en Dev, y que
    después devuelve siempre otra página, con nextToken."""

    def filtrar(**kwargs):
        pedidos.append(kwargs)
        if "startFromHead" in kwargs:
            raise ParamValidationError(report='Unknown parameter in input: "startFromHead"')
        pagina = sum("startFromHead" not in p for p in pedidos)
        eventos = [linea("catalog", ms(21, 30 + pagina, 0), path=f"/pagina/{pagina}", status=500)]
        return {"events": eventos[:eventos_por_pagina], "nextToken": f"t{pagina}"}

    return filtrar


def test_sin_startfromhead_si_se_corta_dice_que_los_errores_pueden_no_ser_los_ultimos(stubs, publicados, monkeypatch):
    # Sin startFromHead, la búsqueda va de los más viejos a los más nuevos. Si se corta a las 3
    # páginas, los errores que trae son los del principio de la ventana, y el aviso lo tiene que decir.
    pedidos = []
    monkeypatch.setattr(alertas.logs, "filter_log_events", _paginas_sin_startfromhead(pedidos, 1))
    esperar_servicios(stubs, ["catalog"])
    esperar_imagenes(stubs, ["catalog"])
    esperar_detenidas(stubs, "catalog", [])
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert len(pedidos) == 1 + alertas.MAX_PAGES
    assert "- 21:33:00 catalog /pagina/3 -> 500" in cuerpo
    assert "- la búsqueda en /tero/dev/catalog se cortó a las 3 páginas: los errores pueden no ser los últimos" in cuerpo


def test_sin_startfromhead_si_se_corta_sin_errores_no_los_pone_en_duda(stubs, publicados, monkeypatch):
    # Si las páginas leídas no traen errores, no hay errores viejos que mostrar: el corte se dice igual.
    pedidos = []
    monkeypatch.setattr(alertas.logs, "filter_log_events", _paginas_sin_startfromhead(pedidos, 0))
    esperar_servicios(stubs, ["catalog"])
    esperar_imagenes(stubs, ["catalog"])
    esperar_detenidas(stubs, "catalog", [])
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "- la búsqueda en /tero/dev/catalog se cortó a las 3 páginas" in cuerpo
    assert "pueden no ser los últimos" not in cuerpo


def test_con_mas_de_100_tareas_detenidas_avisa_que_falto_mirar(stubs, publicados):
    # ListTasks devuelve hasta 100 por página, y la función no pagina: si hay más, "Ninguna tarea
    # detenida" podría ser falso.
    cuando = datetime(2026, 11, 28, 20, 50, tzinfo=timezone.utc)  # fuera de la ventana
    viejas = [tarea_detenida(f"t{i}", cuando, None, 0, "ServiceSchedulerInitiated") for i in range(100)]
    esperar_servicios(stubs, ["catalog"])
    esperar_imagenes(stubs, ["catalog"])
    esperar_detenidas(stubs, "catalog", viejas, siguiente="otra")
    esperar_logs(stubs, "/tero/dev/catalog", [])
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "Ninguna tarea detenida" not in cuerpo
    assert "Faltó contexto:\n- ECS tiene más de 100 tareas detenidas: se miraron las primeras 100" in cuerpo


def test_una_linea_de_log_con_json_demasiado_anidado_no_frena_el_aviso(stubs, publicados):
    # Con un JSON así, json.loads tira RecursionError: la línea va como texto, y el aviso sale.
    anidada = {"timestamp": ms(21, 41, 0), "message": "[" * 100_000 + "]" * 100_000, "logStreamName": "s", "eventId": "1"}
    esperar_memoria_completa(stubs, [anidada])
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto())

    assert "- 21:41:00 catalog [[[[" in publicados[0]["Message"]


def test_un_parametro_que_el_sdk_no_conoce_es_una_falla_de_contexto(stubs, publicados, monkeypatch):
    # Si el SDK rechaza también la búsqueda sin startFromHead, es una falla de contexto. Un
    # botocore anterior a junio de 2026 rechaza solo la primera: es la prueba siguiente.
    def falla(**_):
        raise ParamValidationError(report='Unknown parameter in input: "startFromHead"')

    monkeypatch.setattr(alertas.logs, "filter_log_events", falla)
    esperar_servicios(stubs, ["catalog"])
    esperar_imagenes(stubs, ["catalog"])
    esperar_detenidas(stubs, "catalog", [])
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto())

    assert "- no pude leer /tero/dev/catalog: ParamValidationError" in publicados[0]["Message"]


def test_sin_startfromhead_lee_de_los_mas_viejos_y_se_queda_con_los_mas_nuevos(stubs, publicados, monkeypatch):
    # El runtime de Lambda puede traer un botocore anterior a junio de 2026, que no conoce
    # startFromHead: pasó en Dev el 2026-11-30. La función repite sin él, lee las páginas de las
    # más viejas a las más nuevas y se queda con las últimas.
    letras = "abcd"
    paginas = {
        None: {
            "events": [linea("catalog", ms(21, 30 + i, 0), path=f"/viejo/{c}", status=500) for i, c in enumerate(letras)],
            "nextToken": "t1",
        },
        "t1": {"events": [linea("catalog", ms(21, 40 + i, 0), path=f"/nuevo/{c}", status=500) for i, c in enumerate(letras)]},
    }
    pedidos = []

    def filtrar(**kwargs):
        pedidos.append(kwargs)
        if "startFromHead" in kwargs:
            raise ParamValidationError(report='Unknown parameter in input: "startFromHead"')
        return paginas[kwargs.get("nextToken")]

    monkeypatch.setattr(alertas.logs, "filter_log_events", filtrar)
    esperar_servicios(stubs, ["catalog"])
    esperar_imagenes(stubs, ["catalog"])
    esperar_detenidas(stubs, "catalog", [])
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(alarma("alarma-memoria-alarm")), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "startFromHead" in pedidos[0]
    assert all("startFromHead" not in p for p in pedidos[1:])
    assert "- 21:43:00 catalog /nuevo/d -> 500" in cuerpo
    assert "- 21:33:00 catalog /viejo/d -> 500" in cuerpo
    for viejo in ("/viejo/a", "/viejo/b", "/viejo/c"):
        assert viejo not in cuerpo
    assert "no pude leer" not in cuerpo


def test_un_servicio_que_ecs_no_conoce(stubs, publicados):
    pagos = alarma("alarma-memoria-alarm", AlarmName="tero-dev-pagos-memoria")
    pagos["Trigger"]["Dimensions"] = [{"value": "pagos", "name": "ServiceName"}, {"value": "tero-dev", "name": "ClusterName"}]
    stubs.ecs.add_response(
        "describe_services",
        {"services": [], "failures": [{"arn": f"arn:aws:ecs:us-east-1:{CUENTA}:service/tero-dev/pagos", "reason": "MISSING"}]},
        {"cluster": "tero-dev", "services": ["pagos"]},
    )
    stubs.ecs.add_client_error("list_tasks", service_error_code="ServiceNotFoundException", http_status_code=400)
    esperar_publicacion(stubs, "[ALARM] tero-dev pagos: memoria al 91,3 % (umbral 85 %)")

    alertas.handler(evento_sns(pagos), Contexto())

    cuerpo = publicados[0]["Message"]
    assert "- ECS no encontró arn:aws:ecs:us-east-1:123456789012:service/tero-dev/pagos: MISSING" in cuerpo
    assert "Últimos errores" not in cuerpo and "Logs Insights" not in cuerpo  # no hay grupo conocido


# ── Mensajes que no son una alarma, y el loop ──


def test_un_mensaje_que_no_es_alarma_se_reenvia_tal_cual(stubs, publicados):
    esperar_publicacion(stubs, "[?] tero-dev: aviso sin formato conocido")

    alertas.handler(evento_sns("hola"), Contexto())

    assert publicados[0]["Message"].endswith("\n\nhola")


def test_un_mensaje_enorme_se_recorta_antes_de_reenviarlo(stubs, publicados):
    # SNS acepta hasta 256 KiB: sin recortarlo, fallarían el aviso y también el on_failure.
    esperar_publicacion(stubs)

    alertas.handler(evento_sns("ñ" * 150_000), Contexto())

    cuerpo = publicados[0]["Message"]
    assert len(cuerpo.encode()) < 256 * 1024
    assert cuerpo.endswith("[recortado: el mensaje pasaba los 200.000 bytes]")


def test_un_mensaje_con_json_demasiado_anidado_se_reenvia_tal_cual(stubs, publicados):
    # Como en las líneas de log: sin atrapar el RecursionError de json.loads, la función fallaba.
    anidado = "[" * 100_000 + "]" * 100_000
    esperar_publicacion(stubs, "[?] tero-dev: aviso sin formato conocido")

    alertas.handler(evento_sns(anidado), Contexto())

    assert publicados[0]["Message"].endswith("\n\n" + anidado)


def test_un_nombre_de_alarma_enorme_se_recorta_como_en_cloudwatch(stubs, publicados):
    # CloudWatch limita el nombre a 255 caracteres, pero otro publicador puede mandar cualquier
    # cosa: sin recortarlo, el cuerpo pasaba los 256 KiB de SNS y Publish fallaba.
    enorme = alarma("alarma-5xx-alarm", AlarmName="ñ" * 50_000, OldStateValue="ü" * 50_000, NewStateValue="OK")
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(enorme), Contexto())  # un OK que no es de memoria: sin contexto

    asunto, cuerpo = publicados[0]["Subject"], publicados[0]["Message"]
    assert len(cuerpo.encode()) < 256 * 1024
    assert len(asunto) <= 99 and len(asunto.encode()) <= 99
    assert asunto.startswith("[OK] tero-dev ñññ") and asunto.endswith("...")
    assert f"La alarma {'ñ' * 252}... pasó de {'ü' * 252}... a OK el " in cuerpo
    # El estado nuevo, igual.
    _, cuerpo, _ = alertas.build_notice(alarma("alarma-memoria-ok", NewStateValue="é" * 50_000), cfg(), sin_tiempo)
    assert f"pasó de ALARM a {'é' * 252}... el " in cuerpo


def test_un_aviso_enorme_se_recorta_antes_de_publicarlo(stubs, publicados):
    # Lo que no se recorta campo por campo, como la etiqueta de la métrica, se recorta al final.
    enorme = alarma("alarma-5xx-alarm", NewStateValue="OK", OldStateValue="ALARM")
    enorme["Trigger"]["Metrics"][0]["Label"] = "ñ" * 150_000
    esperar_publicacion(stubs)

    alertas.handler(evento_sns(enorme), Contexto())  # el OK de 5xx no busca contexto

    cuerpo = publicados[0]["Message"]
    assert len(cuerpo.encode()) < 256 * 1024
    assert cuerpo.startswith("La alarma tero-dev-alb-5xx pasó de ALARM a OK")
    assert cuerpo.endswith("[recortado: el aviso pasaba los 200.000 bytes]")


def test_un_evento_con_dos_registros_publica_dos_avisos(stubs, publicados):
    esperar_publicacion(stubs, "[?] tero-dev: aviso sin formato conocido")
    esperar_publicacion(stubs, "[?] tero-dev: aviso sin formato conocido")

    alertas.handler(evento_sns("uno", "dos"), Contexto())

    assert [p["Message"][-3:] for p in publicados] == ["uno", "dos"]


def test_un_evento_que_no_es_de_sns_es_un_error():
    # Así cuenta como error: Lambda reintenta, va a on_failure y suena la alarma de errores.
    with pytest.raises(ValueError):
        alertas.handler({"source": "aws.ecs"}, Contexto())


def test_un_registro_sin_mensaje_de_sns_es_un_error(stubs, publicados):
    # Antes publicaba "Va tal cual:" sin nada abajo y terminaba bien: sin reintento ni on_failure, y
    # sin la alarma de errores.
    sin_sns = registro_sns("hola")
    del sin_sns["Sns"]
    sin_mensaje = registro_sns("hola")
    del sin_mensaje["Sns"]["Message"]
    casos = [sin_sns, {**sin_sns, "Sns": "hola"}, sin_mensaje, "hola"]
    for vacio in (None, ""):
        registro = registro_sns("hola")
        registro["Sns"]["Message"] = vacio
        casos.append(registro)

    for registro in casos:
        with pytest.raises(ValueError, match="no trae el mensaje de SNS"):
            alertas.handler({"Records": [registro]}, Contexto())
    # El control del loop va antes: un registro del tópico de avisos no publica ni falla, aunque no
    # traiga mensaje.
    alertas.handler({"Records": [{"Sns": {"TopicArn": AVISOS}}]}, Contexto())

    assert publicados == []
    # Un mensaje que no es texto (un evento armado a mano) sigue yendo como JSON.
    esperar_publicacion(stubs, "[?] tero-dev: aviso sin formato conocido")
    registro = registro_sns("hola")
    registro["Sns"]["Message"] = {"hola": "mundo"}
    alertas.handler({"Records": [registro]}, Contexto())
    assert publicados[0]["Message"].endswith('\n\n{"hola": "mundo"}')


def test_un_evento_del_topico_de_avisos_no_se_publica_y_corta_el_loop(stubs, caplog):
    evento = evento_sns("lo que publicó la propia Lambda", topico=AVISOS)

    with caplog.at_level(logging.INFO):
        alertas.handler(evento, Contexto())  # sin respuestas de publish encoladas: no publicó

    assert any(r.levelno == logging.ERROR and "no se publica" in r.getMessage() for r in caplog.records)


# ── Los logs de la función ──


def test_la_alarma_recibida_se_registra_sin_el_link_de_baja(stubs, caplog):
    esperar_memoria_completa(stubs)
    esperar_publicacion(stubs)
    evento = evento_sns(alarma("alarma-memoria-alarm"))
    evento["Records"][0]["Sns"]["UnsubscribeUrl"] = "https://sns.us-east-1.amazonaws.com/?Action=Unsubscribe&SubscriptionArn=x"
    evento["Records"][0]["Sns"]["Signature"] = "firma"

    with caplog.at_level(logging.INFO):
        alertas.handler(evento, Contexto())

    lineas = [alertas.JsonFormatter().format(r) for r in caplog.records]
    recibida = json.loads(next(l for l in lineas if '"msg":"alarma recibida"' in l))
    assert recibida["alarma"] == "tero-dev-catalog-memoria" and recibida["estado"] == "ALARM"
    assert json.loads(recibida["mensaje"])["AlarmName"] == "tero-dev-catalog-memoria"
    assert all("Unsubscribe" not in l and "firma" not in l for l in lineas)


def test_los_logs_de_la_lambda_son_json_como_los_de_los_servicios(stubs, publicados, caplog):
    esperar_publicacion(stubs)

    with caplog.at_level(logging.INFO):
        alertas.handler(evento_sns("hola"), Contexto())

    lineas = [json.loads(alertas.JsonFormatter().format(r)) for r in caplog.records]
    assert [l["msg"] for l in lineas] == ["mensaje sin formato de alarma", "aviso enviado"]
    for l in lineas:
        assert {"time", "level", "service", "msg", "request_id"} <= l.keys()
        assert l["service"] == "alertas" and l["level"] in ("info", "warn")
        assert l["request_id"] == Contexto.aws_request_id
    assert lineas[-1]["message_id"] == "5c0e9d2a-1111-4222-8333-444455556666"


def test_cada_linea_de_log_termina_en_un_salto_y_sin_los_campos_del_runtime():
    # El runtime de Lambda les suma aws_request_id y tenant_id a todos los registros, y sus formatos
    # terminan en un salto de línea: sin él, en el emulador (RIE) las líneas salen pegadas.
    registro = logging.LogRecord("alertas", logging.INFO, __file__, 1, "arranque", (), None)
    registro.aws_request_id, registro.tenant_id = Contexto.aws_request_id, None

    linea = alertas.JsonFormatter().format(registro)

    assert linea.endswith("}\n") and linea.count("\n") == 1
    assert "tenant_id" not in linea and "aws_request_id" not in linea
    # Sin el "Found credentials in environment variables." de botocore en cada arranque en frío.
    assert logging.getLogger("botocore").level == logging.WARNING


# ── El formato del aviso ──


def test_el_asunto_entra_en_el_limite_de_sns():
    largo = alertas._subject("[ALARM] tero-prod " + "servicio-con-nombre-muy-largo-" * 5 + "ñandú\n")
    acentos = alertas._subject("[ALARM] tero-prod " + "á" * 120)

    for asunto in (largo, acentos):
        assert len(asunto) <= 99 and len(asunto.encode()) <= 99
        assert "\n" not in asunto and asunto.endswith("...")

    # SNS no acepta caracteres de control en el asunto, y los separadores de línea de Unicode son
    # saltos de línea: un control C1 (NEL y CSI), U+2028 y U+2029.
    for raro in ("\x85", "\x9b", "\u2028", "\u2029"):
        assert alertas._subject(f"[ALARM] tero-dev cat{raro}alog: memoria") == "[ALARM] tero-dev cat alog: memoria"


def test_el_valor_no_se_ve_igual_al_umbral():
    # Con un decimal, 85,04 % se vería "memoria al 85 % (umbral 85 %)", y no se leería que pasó el
    # umbral: lleva los decimales que hagan falta.
    borde = alarma(
        "alarma-memoria-alarm",
        NewStateReason="Threshold Crossed: 3 datapoints [85.0390625 (28/11/26 21:42:00), 86.5 (28/11/26 21:41:00), 85.5 (28/11/26 21:40:00)] were greater than the threshold (85.0).",
    )

    asunto, cuerpo, _ = alertas.build_notice(borde, cfg(), sin_tiempo)

    assert asunto == "[ALARM] tero-dev catalog: memoria al 85,04 % (umbral 85 %)"
    assert "Valor:    85,04 %, con umbral de 85 %" in cuerpo
    # Y redondea como se lee, no al par: 91,25 es 91,3.
    assert [alertas._number(v) for v in (91.25, 91.3, 42.0, 100.0, 5.04, 0.0)] == ["91,3", "91,3", "42", "100", "5", "0"]


def test_el_link_de_logs_insights_lleva_la_consulta_los_grupos_y_el_rango():
    url = alertas.insights_url("us-east-1", ["/tero/dev/catalog"], CAMBIO - timedelta(minutes=15), CAMBIO)

    assert url.startswith(
        "https://us-east-1.console.aws.amazon.com/cloudwatch/home?region=us-east-1#logsV2:logs-insights$3FqueryDetail$3D$257E$2528end$257E"
    )
    assert leer_insights(url) == {
        "end": "2026-11-28T21:43:12.000Z",
        "start": "2026-11-28T21:28:12.000Z",
        "timeType": "ABSOLUTE",
        "tz": "UTC",
        "editorString": alertas.INSIGHTS_QUERY,
        "source": ["/tero/dev/catalog"],
    }


def test_el_link_de_logs_insights_aguanta_cualquier_consulta():
    # ~ ( ) ! * y ' son sintaxis de jsurl, y lo que no es ASCII va por unidad UTF-16.
    consulta = "stats count(*) by service\n| filter status != 200 and msg like /~'$ñ€\U0001f600/"

    url = alertas.insights_url("us-east-1", list(GRUPOS.values()), CAMBIO, CAMBIO, consulta)

    detalle = leer_insights(url)
    assert detalle["editorString"] == consulta
    assert detalle["source"] == list(GRUPOS.values())


def test_los_paths_del_aviso_no_llevan_ids_de_clientes():
    # ui le da a cada cliente un id como user-k3j9x2ab (src/ui/public/index.html).
    casos = {
        "/carts/user-k3j9x2ab/items/cc789f85-1476-452a-8100-9e74502198e0?debug=1": "/carts/:cliente/items/:id",
        "/api/checkout/user-k3j9x2ab/submit": "/api/checkout/:cliente/submit",
        "/catalog/products/87e89b11-d319-446d-b9be-50adcca5224a": "/catalog/products/:id",
        "/orders/1234567": "/orders/:id",
        "/catalog/products": "/catalog/products",
    }
    for path, esperado in casos.items():
        _, texto = alertas._log_line({"timestamp": ms(21, 0, 0), "message": json.dumps({"msg": "request", "method": "GET", "path": path, "status": 500})}, "ui")
        assert texto == f"21:00:00 ui GET {esperado} -> 500"

    _, texto = alertas._log_line({"timestamp": ms(21, 0, 0), "message": json.dumps({"msg": "proxy error", "error": "GET /carts/user-k3j9x2ab: ECONNREFUSED"})}, "ui")
    assert "user-k3j9x2ab" not in texto and "/carts/:cliente" in texto


def test_de_una_traza_de_python_muestra_la_excepcion():
    # carts registra la excepción con la traza entera: en 200 caracteres, el principio no dice nada.
    traza = (
        "Traceback (most recent call last):\n"
        '  File "/app/app/main.py", line 26, in log_requests\n'
        "    response = await call_next(request)\n"
        "               ^^^^^^^^^^^^^^^^^^^^^^^^\n"
        '  File "/app/app/postgres_service.py", line 41, in get_cart\n'
        "    cur.execute(query, (customer_id,))\n"
        "psycopg2.OperationalError: connection to server failed: Connection refused\n"
        "\tIs the server running on that host and accepting TCP/IP connections?\n"
    )
    linea = {"service": "carts", "msg": "request", "method": "GET", "path": "/carts/user-k3j9x2ab", "status": 500, "error": traza}

    _, texto = alertas._log_line({"timestamp": ms(21, 0, 0), "message": json.dumps(linea)}, "carts")

    assert texto == (
        "21:00:00 carts GET /carts/:cliente -> 500: psycopg2.OperationalError: connection to server failed: "
        "Connection refused Is the server running on that host and accepting TCP/IP connections?"
    )


def test_una_linea_que_no_es_json_se_muestra_recortada():
    _, texto = alertas._log_line({"timestamp": ms(21, 0, 0), "message": "panic: " + "x" * 500 + "\n\tgoroutine 1"}, "orders")

    assert texto.startswith("21:00:00 orders panic: xxx") and texto.endswith("...")
    assert len(texto) <= len("21:00:00 orders ") + 200


def test_lee_la_hora_del_cambio_en_los_formatos_de_cloudwatch():
    for texto in ("2026-11-28T21:43:12.345+0000", "2026-11-28T21:43:12.345Z", "2026-11-28T21:43:12+00:00"):
        assert alertas._parse_time(texto).replace(microsecond=0) == CAMBIO.replace(microsecond=0)
    # Si el de la alarma no se puede leer, el del evento de SNS.
    assert alertas._parse_time("ayer", "2026-11-28T21:43:12.401Z") == CAMBIO.replace(microsecond=401000)


def test_una_alarma_sin_umbral_no_rompe_el_aviso():
    ok = alarma("alarma-memoria-ok")
    del ok["Trigger"]["Threshold"]

    asunto, cuerpo, _ = alertas.build_notice(ok, cfg(), sin_tiempo)

    assert asunto == "[OK] tero-dev catalog: memoria al 42 % (sin umbral)"
    assert "Valor:    42 %, sin umbral" in cuerpo


def test_las_dimensiones_se_leen_con_mayuscula_o_minuscula():
    mayuscula = alarma("alarma-memoria-alarm")
    mayuscula["Trigger"]["Dimensions"] = [{"Name": "ServiceName", "Value": "catalog"}, {"Name": "ClusterName", "Value": "tero-dev"}]

    asunto, cuerpo, _ = alertas.build_notice(mayuscula, cfg(), sin_tiempo)

    assert asunto.startswith("[ALARM] tero-dev catalog: ")
    assert "Servicio: catalog" in cuerpo


def test_un_cambio_de_madrugada_muestra_el_dia_de_uruguay():
    tarde = alarma("alarma-memoria-alarm", StateChangeTime="2026-11-29T01:30:00.000+0000")

    _, cuerpo, _ = alertas.build_notice(tarde, cfg(), sin_tiempo)

    assert "el 29/11 a las 01:30 UTC (28/11 22:30 en Uruguay)." in cuerpo
